import test, { type TestContext } from 'node:test'
import assert from 'node:assert/strict'
import {
    mkdtemp,
    mkdir,
    readFile,
    writeFile,
    rename,
    unlink,
    rm,
    stat,
    symlink,
    readdir,
    realpath,
} from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { createHash } from 'node:crypto'
import { fixture, kv, str, u32, u64 } from './gguf-fixture.js'
import { inspectGGUF } from '../src/models/gguf.js'
import { Models } from '../src/platform/desktop/models.js'
import { capabilities, probeRuntime } from '../src/platform/desktop/runtime.js'

const parse = (bytes: Buffer) =>
    inspectGGUF(bytes.length, async (pos, n) => bytes.subarray(pos, pos + n), new AbortController().signal)
test('Read GGUF v2/v3, skip tokenizer arrays, sum quantized blocks and preserve shapes', async () => {
    for (const version of [2, 3]) {
        const info = await parse(
            fixture({
                version,
                extra: [Buffer.concat([str('tokenizer.ggml.scores'), u32(9), u32(6), u64(3), Buffer.alloc(12)])],
            }),
        )
        assert.equal(info.version, version)
        assert.deepEqual(info.types, { F32: 1, Q4_K: 1 })
        assert.equal(info.context, 4096)
        assert.equal(info.parameters, 2304)
        assert.equal(info.weightBytes, 2176)
        assert.deepEqual(info.tensors[1].dimensions, [256, 8])
        assert.equal(info.tensors[1].bytes, 1152)
        assert.equal(info.kvHeads, 2)
        assert.equal(info.revision, '1.0')
    }
    assert.equal((await parse(fixture({ repeat: 2000 }))).tensors.length, 2001)
})
test('Per-layer metadata does not imply a single attention head count', async () => {
    const bytes = fixture({
        extra: [Buffer.concat([str('llama.attention.head_count'), u32(9), u32(4), u64(1), u32(8)])],
    })
    bytes.write('other.attention.head_count', bytes.indexOf('llama.attention.head_count'))
    const model = await parse(bytes)
    assert.equal(model.heads, undefined)
    assert.equal(model.kvHeads, 2)
})
test('Truncation, unsafe counts, shards, overlap, alignment and unsupported tensor widths fail closed', async () => {
    const raw = fixture()
    const overflow = Buffer.from(raw)
    overflow.writeBigUInt64LE(2n ** 63n, 8)
    for (const bytes of [
        Buffer.alloc(24),
        raw.subarray(0, 8),
        raw.subarray(0, -1),
        overflow,
        fixture({ extra: [kv('split.count', 2)] }),
        fixture({ extra: [kv('general.alignment', 0)] }),
        fixture({ extra: [kv('general.architecture', 'x')] }),
        fixture({ quant: 9999 }),
        fixture({ version: 1 }),
        fixture({ rank: 0 }),
        fixture({ dim: 1 }),
        fixture({ offset: 0 }),
        fixture({ offset: 1025 }),
        fixture({ extra: [Buffer.concat([str('x'), u32(9), u32(8), u64(1000000000)])] }),
    ]) {
        await assert.rejects(parse(bytes))
    }
})
test('Inspection of a multi-gigabyte extent does not scan its payload', async () => {
    const raw = fixture()
    const offsets: number[] = []
    const info = await inspectGGUF(
        8 * 1024 ** 3,
        async (pos, n) => {
            offsets.push(pos)
            const bytes = Buffer.alloc(n)
            raw.copy(bytes, 0, pos, pos + n)
            return bytes
        },
        new AbortController().signal,
    )
    assert.equal(info.parameters, 2304)
    assert.deepEqual(offsets, [0])
})
async function setup(t: TestContext) {
    const root = await realpath(await mkdtemp(join(tmpdir(), 'parande-models-')))
    t.after(() => rm(root, { recursive: true, force: true }))
    const app = join(root, 'private')
    await mkdir(app)
    const a = join(root, 'model.gguf'),
        b = join(root, 'b', 'model.gguf')
    await mkdir(join(root, 'b'))
    await writeFile(a, fixture())
    await writeFile(b, fixture({ name: 'Different' }))
    let selected = a
    const hooks = { choose: async () => selected, approve: async () => false, progress: () => {} }
    const service = new Models(app, hooks)
    return {
        root,
        app,
        a,
        b,
        hooks,
        service,
        select: (path: string) => {
            selected = path
        },
    }
}
test('Registry isolates duplicate names, survives restart, detects replacement and removal, and forgets safely', async (t) => {
    const { app, a, b, hooks, service, select } = await setup(t)
    const before = await stat(a)
    const first = await service.run('add')
    assert.equal(first.catalog.models[0].digest, createHash('sha256').update(fixture()).digest('hex'))
    assert.equal((await stat(a)).mtimeMs, before.mtimeMs)
    assert.equal(JSON.stringify(first).includes(tmpdir()), false)
    await assert.rejects(service.run('add'), /already registered/)
    select(b)
    const second = await service.run('add')
    assert.notEqual(first.id, second.id)
    assert.equal(second.catalog.models.length, 2)
    if (process.platform !== 'win32') assert.equal((await stat(join(app, 'models.json'))).mode & 0o777, 0o600)
    await writeFile(a, fixture({ name: 'Replacement model' }))
    await unlink(b)
    const restart = new Models(app, hooks)
    const report = (await restart.run('list')).catalog
    assert.deepEqual(
        report.models.map((m) => m.state),
        ['changed', 'missing'],
    )
    await assert.rejects(restart.run('inspect', first.id), /changed/)
    assert.equal((await restart.run('rescan', first.id)).info?.name, 'Replacement model')
    await restart.run('forget', first.id)
    await restart.run('clear')
    assert.equal((await service.run('list')).catalog.models.length, 0)
    assert.deepEqual(await readFile(a), fixture({ name: 'Replacement model' }))
})
test('Locate verifies the original digest. Wrong paths, symlinks, private files and corrupt state are rejected', async (t) => {
    const { app, a, b, service, select } = await setup(t)
    const { id } = await service.run('add')
    const moved = a + '.gguf'
    await rename(a, moved)
    select(b)
    await assert.rejects(service.run('locate', id), /differ/)
    select(moved)
    assert.equal((await service.run('locate', id)).id, id)
    await assert.rejects(service.run('inspect', b), /Invalid/)
    if (process.platform !== 'win32') {
        await symlink(moved, a)
        select(a)
        await assert.rejects(service.run('add'), /link/)
    }
    const secret = join(app, 'hidden.gguf')
    await writeFile(secret, fixture())
    select(secret)
    await assert.rejects(service.run('add'), /private/)
    const saved = join(app, 'models.json')
    await writeFile(saved, '{bad')
    await assert.rejects(service.run('clear'), /untouched/)
    assert.equal(await readFile(saved, 'utf8'), '{bad')
})
test('Cancel background hashing and reject concurrent operations without committing a partial entry', async (t) => {
    const { app, a, hooks } = await setup(t)
    await writeFile(a, fixture({ repeat: 1800 }))
    const service = new Models(app, {
        ...hooks,
        progress(p) {
            if (p.stage === 'Hashing model') service.cancel()
        },
    })
    const pending = service.run('add')
    await assert.rejects(service.run('clear'), /already running/)
    await assert.rejects(pending, /Cancelled/)
    assert.deepEqual(await readdir(app), [])
})
test('Changing a file during fingerprinting invalidates the entire read', async (t) => {
    const { app, a, hooks } = await setup(t)
    const { writeFileSync } = await import('node:fs')
    const service = new Models(app, {
        ...hooks,
        progress(p) {
            if (p.stage === 'Hashing model') writeFileSync(a, fixture({ name: 'another revision' }))
        },
    })
    await assert.rejects(service.run('add'), /changed/)
    assert.deepEqual(await readdir(app), [])
})
test('Runtime requires approval before any probe and replacement invalidates the recorded check', async (t) => {
    const { root, app, hooks, select } = await setup(t)
    const file = join(root, process.platform === 'win32' ? 'llama-server.exe' : 'llama-server')
    await writeFile(file, 'test', { mode: 0o700 })
    let called = 0
    const fake = async () => {
        called++
        return capabilities(
            'version: 1234 (abcdef12)\nsecret',
            '--model F --ctx-size N --host IP --port N --parallel N --gpu-layers N',
            'Metal0: secret',
        )
    }
    const service = new Models(app, hooks, fake)
    await service.run('add')
    select(file)
    assert.equal((await service.run('runtime')).catalog.runtime, undefined)
    assert.equal(called, 0)
    const swap = new Models(
        app,
        {
            ...hooks,
            approve: async () => {
                await writeFile(file, 'changed')
                return true
            },
        },
        fake,
    )
    await assert.rejects(swap.run('runtime'), /changed/)
    assert.equal(called, 0)
    const allow = new Models(app, { ...hooks, approve: async () => true }, fake)
    const result = (await allow.run('runtime')).catalog.runtime!
    assert.ok(result.info.context && result.info.parallel && result.info.offload)
    assert.deepEqual(result.info.devices, ['Metal0'])
    assert.doesNotMatch(JSON.stringify(result), /secret/)
    await writeFile(file, 'different')
    assert.equal((await service.run('list')).catalog.runtime?.state, 'changed')
    assert.equal(called, 1)
})
test(
    'Approved fixed probes have a clean environment and controlled directory',
    { skip: process.platform === 'win32' },
    async (t) => {
        const { root } = await setup(t)
        const fake = join(root, 'llama-server')
        await writeFile(
            fake,
            `#!/bin/sh
[ -z "$PARANDE_FIXTURE_SECRET" ] && [ "$PWD" = "$HOME" ] && [ "$#" = 1 ] || exit 3
case "$1" in
--version) echo "version: 567 (face001)" >&2 ;;
--help) echo "--model F --host IP --port N --list-devices" ;;
--list-devices) echo "Metal0: test device" ;;
*) exit 1 ;;
esac
`,
            { mode: 0o700 },
        )
        process.env.PARANDE_FIXTURE_SECRET = 'private'
        t.after(() => {
            delete process.env.PARANDE_FIXTURE_SECRET
        })
        const info = await probeRuntime(fake, new AbortController().signal, async () => {})
        assert.equal(info.version, '567 · face001')
        assert.deepEqual(info.devices, ['Metal0'])
        assert.equal(info.context, false)
    },
)

test('Legacy single runtime survives adding, selecting and forgetting a second trusted executable', async (t) => {
    const { root, app, hooks, select } = await setup(t)
    const file = process.platform === 'win32' ? 'llama-server.exe' : 'llama-server'
    const open = () =>
        new Models(app, { ...hooks, approve: async () => true }, async () =>
            capabilities('version: 1', '', 'Metal device 0: private details'),
        )
    const first = open(),
        model = (await first.run('add')).id!
    for (const d of [root, join(root, 'b')]) await writeFile(join(d, file), 'file' + d, { mode: 0o700 })
    select(join(root, file))
    const a = (await first.run('runtime')).catalog.runtime!
    assert.deepEqual(a.info.devices, ['Metal'])
    const path = join(app, 'models.json')
    const old = JSON.parse(await readFile(path, 'utf8'))
    delete old.others
    await writeFile(path, JSON.stringify(old))
    select(join(root, 'b', file))
    const b = (await open().run('runtime')).catalog.runtime!
    const both = (await open().run('useRuntime', a.id)).catalog
    assert.equal(both.runtimes?.length, 2)
    assert.equal(both.runtime?.id, a.id)
    assert.ok(!JSON.stringify(both).includes(root))
    assert.equal((await open().launchFiles(model, new AbortController().signal, b.id)).runtime.digest, b.digest)
    assert.equal((await open().run('removeRuntime')).catalog.runtime?.id, b.id)
    await assert.rejects(open().launchFiles(model, new AbortController().signal, a.id))
})
