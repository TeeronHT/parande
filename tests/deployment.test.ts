import test, { type TestContext } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { mkdtemp, mkdir, writeFile, rm, stat, readFile } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { Models } from '../src/platform/desktop/models.js'
import { Deployment, ready } from '../src/platform/desktop/deployment.js'
import { plan } from '../src/core/deployment.js'
import { inspectGGUF } from '../src/models/gguf.js'
import { fixture } from './gguf-fixture.js'
const settings = { threads: 1, context: 1024, batch: 128, layers: 0, slots: 2, idle: 1 }
const unix = { skip: process.platform === 'win32' }
const help =
    '--model --host UNIX socket --port --api-key-file --offline --alias --no-slots --no-webui --ctx-size --parallel --threads --batch-size --cache-type-k --cache-type-v --gpu-layers --no-mmproj'
test('Launch plan checks total context, FP16 cache, risk and settings boundaries', async () => {
    const buf = fixture(),
        m = await inspectGGUF(buf.length, async (p, n) => buf.subarray(p, p + n), new AbortController().signal)
    const make = (input: unknown) => plan(input, m, 4, 8 * 1024 ** 3)
    const p = make(settings)
    assert.equal(p.total, 2048)
    assert.equal(p.kv, 524288)
    assert.ok(Object.isFrozen(p))
    assert.equal(plan(settings, { ...m, kvHeads: undefined }, 4, 8 * 1024 ** 3).risk, true)
    for (const change of [
        { context: 5000 },
        { batch: 0 },
        { slots: 1.5 },
        { threads: 5 },
        { layers: 2 },
        { idle: NaN },
        { host: 'remote' },
        { threads: '1' },
    ])
        assert.throws(() => make({ ...settings, ...change }))
})
test('Readiness requires identity, access denial and verified token usage', async () => {
    const check = (id: string, status: number, count: number) =>
        ready('socket', 'key', 'local', new AbortController().signal, async (_, key, __, payload) =>
            !payload
                ? { status: 200, body: { data: [{ id }] } }
                : {
                      status: key ? 200 : status,
                      body: { choices: [{ text: 'hi' }], usage: { completion_tokens: count } },
                  },
        )
    assert.equal(await check('local', 401, 1), true)
    await assert.rejects(check('different', 401, 1), /Unexpected/)
    await assert.rejects(check('local', 200, 1), /authentication/)
    await assert.rejects(check('local', 401, 0), /token/)
})
async function temp(t: TestContext) {
    const dir = await mkdtemp('/tmp/parande-test-')
    t.after(() => rm(dir, { recursive: true, force: true }))
    return dir
}
test('Private socket authenticates a real HTTP exchange', unix, async (t) => {
    const socket = join(await temp(t), 'test.sock')
    const server = createServer((req, res) => {
        req.resume()
        if (req.headers.authorization !== 'Bearer key') {
            res.writeHead(401)
            res.end()
            return
        }
        res.end(
            JSON.stringify(
                req.method === 'GET'
                    ? { data: [{ id: 'local' }] }
                    : { choices: [{ text: 'ok' }], usage: { completion_tokens: 1 } },
            ),
        )
    })
    try {
        await new Promise<void>((ok, fail) => {
            server.once('error', fail)
            server.listen(socket, ok)
        })
    } catch (e) {
        if ((e as NodeJS.ErrnoException).code === 'EPERM') return t.skip('Host blocks Unix sockets')
        throw e
    }
    t.after(() => {
        server.close()
    })
    assert.equal(await ready(socket, 'key', 'local', AbortSignal.timeout(3000)), true)
})
async function setup(t: TestContext, cmd = 'exec /bin/sleep 30', flags = help) {
    const root = await temp(t),
        profile = join(root, 'private'),
        model = join(root, 'sample.gguf'),
        runtime = join(root, 'llama-server')
    await mkdir(profile)
    await writeFile(model, fixture())
    await writeFile(
        runtime,
        `#!/bin/sh
case "$1" in
--version) echo 'version: 123' ;;
--help) echo '${flags}' ;;
--model) ${cmd} ;;
*) exit 1 ;;
esac
`,
        { mode: 0o700 },
    )
    const models = new Models(profile, {
        choose: async (r) => (r ? runtime : model),
        approve: async () => true,
        progress: () => {},
    })
    const id = (await models.run('add')).id!
    await models.run('runtime')
    return { models, id, runtime, model }
}
async function until(d: Deployment, phase: string) {
    for (let i = 0; i < 300 && d.state.phase !== phase; i++) await delay(10)
    assert.equal(d.state.phase, phase, d.state.detail)
}
test('Owned child, unique launches, independent approval, key permissions and cleanup', unix, async (t) => {
    const { models, id, runtime } = await setup(t)
    let dir = '',
        allow = false
    const d = new Deployment(
        models,
        async () => allow,
        () => {},
        async (socket, key) => {
            dir = dirname(socket)
            assert.equal((await stat(dir)).mode & 511, 448)
            assert.equal((await stat(join(dir, 'key'))).mode & 511, 384)
            assert.equal(await readFile(join(dir, 'key'), 'utf8'), key + '\n')
        },
    )
    t.after(() => d.stop())
    d.start(id, settings)
    await until(d, 'Stopped')
    assert.match(d.state.detail, /declined/)
    allow = true
    d.start(id, settings)
    await until(d, 'Ready')
    const prev = d.state.id
    d.start(id, settings)
    assert.equal(d.state.id, prev)
    await d.stop()
    assert.equal(d.active, false)
    await assert.rejects(stat(dir))
    await writeFile(runtime, 'replacement')
    d.start(id, settings)
    await until(d, 'Failed')
    assert.notEqual(prev, d.state.id)
    assert.match(d.state.detail, /changed/)
})
test('Absent files, unsupported options and unavailable accelerators block launch', unix, async (t) => {
    for (const kind of ['missing', 'options', 'device']) {
        const { models, id, model } = await setup(
            t,
            undefined,
            kind === 'options' ? '--model --host --port' : help,
        )
        if (kind === 'missing') await rm(model)
        const d = new Deployment(
            models,
            async () => true,
            () => {},
            async () => {},
        )
        t.after(() => d.stop())
        d.start(id, { ...settings, layers: kind === 'device' ? 1 : 0 })
        await until(d, 'Failed')
        assert.match(
            d.state.detail,
            kind === 'device' ? /accelerator/ : kind === 'options' ? /options/ : /failed|missing/,
        )
    }
})
test('Crash, loading timeout and cancellation release the owned runtime', unix, async (t) => {
    for (const mode of ['timeout', 'cancel', 'crash']) {
        const { models, id } = await setup(t, mode === 'crash' ? 'exit 1' : undefined)
        const d = new Deployment(
            models,
            async () => true,
            () => {},
            async (_, __, ___, signal) => {
                await delay(20000, undefined, { signal })
            },
            mode === 'timeout' ? 50 : 3000,
        )
        t.after(() => d.stop())
        d.start(id, settings)
        if (mode === 'cancel') {
            await until(d, 'Loading')
            await d.stop()
            assert.equal(d.state.phase, 'Stopped')
        } else {
            await until(d, 'Failed')
            assert.match(d.state.detail, mode === 'timeout' ? /timed out/ : /exited/)
        }
        assert.equal(d.active, false)
    }
})

test('One deployment handles complete, cancel, complete and then stop with no retained text', unix, async (t) => {
    const { models, id } = await setup(t)
    let dir = ''
    const d = new Deployment(
        models,
        async () => true,
        () => {},
        async (socket) => {
            dir = dirname(socket)
        },
        3000,
        () => async (input, emit, signal) => {
            emit('private output')
            if (input.prompt === 'hold') await delay(20000, undefined, { signal })
            return { outputTokens: 1 }
        },
    )
    t.after(() => d.stop())
    d.start(id, settings)
    await until(d, 'Ready')
    assert.ok(d.state.pid)
    assert.equal(d.state.launch?.total, 2048)
    await assert.rejects(stat(join(dir, 'key')))
    const deployment = d.state.id!
    for (const prompt of ['private prompt', 'hold', 'third']) {
        const result = d.command({ action: 'send', deployment, input: { prompt, maxTokens: 4, temperature: 0 } })
        assert.ok('id' in result)
        const request = result.id
        if (prompt === 'hold') d.command({ action: 'cancel', deployment, id: request })
        await delay(10)
        const read = d.command({ action: 'read', deployment, id: request, offset: 0 })
        assert.ok('frame' in read)
        assert.equal(read.frame.phase, prompt === 'hold' ? 'Cancelled' : 'Completed')
        assert.equal(read.frame.text, 'private output')
        assert.equal(d.state.running, 0)
    }
    await d.stop()
    assert.ok(
        'error' in
            d.command({ action: 'send', deployment, input: { prompt: 'late', temperature: 0, maxTokens: 4 } }),
    )
    assert.doesNotMatch(JSON.stringify(d.measurements()), /private|gguf/)
    assert.equal(d.measurements().filter((e) => e.ended != null).length, 3)
    await assert.rejects(stat(dir))
})
test('Private socket fixture starts, streams, cancels, streams again and exits', unix, async (t) => {
    const sandbox = await temp(t)
    const probe = createServer()
    try {
        await new Promise<void>((resolve, reject) => {
            probe.once('error', reject)
            probe.listen(join(sandbox, 'check.sock'), resolve)
        })
    } catch (e) {
        if ((e as NodeJS.ErrnoException).code === 'EPERM') return t.skip('Host blocks Unix sockets')
        throw e
    }
    probe.close()
    const quote = (x: string) => "'" + x.replaceAll("'", "'\\''") + "'"
    const cmd =
        'exec ' +
        quote(process.execPath) +
        ' ' +
        quote(join(process.cwd(), 'tests', 'fixture-server.cjs')) +
        ' "$@"'
    const { models, id } = await setup(t, cmd)
    const d = new Deployment(
        models,
        async () => true,
        () => {},
    )
    t.after(() => d.stop())
    d.start(id, settings)
    await until(d, 'Ready')
    const deployment = d.state.id!
    for (const prompt of ['first', 'hold', 'third']) {
        const result = d.command({ action: 'send', deployment, input: { prompt, maxTokens: 16, temperature: 0 } })
        assert.ok('id' in result)
        const read = () => d.command({ action: 'read', deployment, id: result.id, offset: 0 })
        for (let i = 0; i < 150; i++) {
            const r = read()
            if ('frame' in r && (r.frame.ended != null || (prompt === 'hold' && r.frame.text))) break
            await delay(10)
        }
        const r = read()
        assert.ok('frame' in r)
        if (prompt === 'hold') {
            assert.equal(r.frame.phase, 'Streaming')
            d.command({ action: 'cancel', deployment, id: result.id })
        } else {
            assert.equal(r.frame.phase, 'Completed')
            assert.equal(r.frame.text, 'hello world')
        }
    }
    await d.stop()
    assert.equal(d.state.phase, 'Stopped')
})

test('Idle shutdown never interrupts generation and restarts after the last request', unix, async (t) => {
    const { models, id } = await setup(t)
    let release!: () => void
    const gate = new Promise<void>((resolve) => {
        release = resolve
    })
    const d = new Deployment(
        models,
        async () => true,
        () => {},
        async () => {},
        3000,
        () => async (_, emit) => {
            await gate
            emit('ok')
            return {}
        },
        100,
    )
    t.after(() => {
        release()
        return d.stop()
    })
    d.start(id, settings)
    await until(d, 'Ready')
    const deployment = d.state.id!
    const request = d.command({
        action: 'send',
        deployment,
        input: { prompt: 'test', temperature: 0, maxTokens: 4 },
    })
    assert.ok('id' in request)
    await delay(175)
    assert.equal(d.state.phase, 'Ready')
    assert.equal(d.state.running, 1)
    release()
    await until(d, 'Stopped')
    assert.match(d.state.detail, /Idle limit/)
    assert.equal(d.measurements().at(-1)?.phase, 'Completed')
})

import { Fleet } from '../src/platform/desktop/fleet.js'
import { combined, type DeploymentState } from '../src/core/deployment.js'
test(
    'Fleet serializes admission, separates keys and socket paths, routes by ID and stops workers independently',
    unix,
    async (t) => {
        const { models, id } = await setup(t)
        const paths = new Set<string>(),
            keys = new Set<string>(),
            summaries: string[] = []
        const states = new Map<string, DeploymentState>()
        const fleet = new Fleet(
            models,
            async (text) => {
                summaries.push(text)
                return true
            },
            (s) => states.set(s.id!, s),
            async (path, key) => {
                paths.add(path)
                keys.add(key)
            },
        )
        t.after(() => fleet.stop())
        async function wait(id: string) {
            for (let i = 0; i < 300 && states.get(id)?.phase !== 'Ready'; i++) await delay(10)
            assert.equal(states.get(id)?.phase, 'Ready', states.get(id)?.detail)
        }
        const a = fleet.start(id, settings).id!
        assert.match(fleet.start(id, settings).detail, /transition/)
        await wait(a)
        const b = fleet.start(id, settings).id!
        await wait(b)
        assert.equal(paths.size, 2)
        assert.equal(keys.size, 2)
        assert.notEqual(states.get(a)?.pid, states.get(b)?.pid)
        assert.match(summaries[1], /Combined \(2\)/)
        const send = fleet.command({
            action: 'send',
            deployment: a,
            input: { prompt: 'hi', maxTokens: 5, temperature: 0 },
        })
        assert.ok('id' in send)
        assert.ok('error' in fleet.command({ action: 'cancel', deployment: b, id: send.id }))
        await fleet.stop(a)
        assert.equal(states.get(a)?.phase, 'Stopped')
        assert.equal(states.get(b)?.phase, 'Ready')
        assert.equal(fleet.active, true)
        await fleet.stop()
        assert.equal(fleet.active, false)
    },
)
test('Combined admission guards aggregate pressure even for individually valid plans', async () => {
    const buf = fixture(),
        m = await inspectGGUF(buf.length, async (p, n) => buf.subarray(p, p + n), new AbortController().signal)
    const p = plan(settings, m, 4, 8 * 1024 ** 3)
    const other = {
        ...p,
        cacheKnown: true,
        modelName: 'm',
        version: 'v',
        runtimeDigest: 'a',
        modelDigest: 'b',
        ramEstimate: [p.low, p.high] as [number, number],
    }
    assert.equal(combined(p, [other], 8 * 1024 ** 3, 1).risk, true)
    assert.throws(() => combined(p, [other], p.low, 4), /physical/)
})

test(
    'Stop and restart reuse the approved plan with fresh credentials and tolerate a re-registered model',
    unix,
    async (t) => {
        const { models, id } = await setup(t)
        const states = new Map<string, DeploymentState>(),
            keys = new Set<string>(),
            paths = new Set<string>()
        let approvals = 0
        const fleet = new Fleet(
            models,
            async () => {
                approvals++
                return true
            },
            (s) => states.set(s.id!, s),
            async (socket, key) => {
                keys.add(key)
                paths.add(socket)
            },
        )
        t.after(() => fleet.stop())
        async function ready(id: string) {
            for (let i = 0; i < 300 && states.get(id)?.phase !== 'Ready'; i++) await delay(10)
            assert.equal(states.get(id)?.phase, 'Ready', states.get(id)?.detail)
            return states.get(id)!
        }
        const first = await ready(fleet.start(id, settings).id!)
        await fleet.stop(first.id)
        const pending = fleet.restart(first.id!)
        assert.equal((await fleet.restart(first.id!)).phase, 'Failed')
        const second = await ready((await pending).id!)
        assert.equal(second.replaces, first.id)
        assert.deepEqual(second.launch, first.launch)
        assert.equal((await fleet.restart(first.id!)).id, undefined)
        const third = await ready((await fleet.restart(second.id!)).id!)
        assert.equal(states.get(second.id!)?.phase, 'Stopped')
        await fleet.stop(third.id)
        await models.run('forget', id)
        assert.match((await fleet.restart(third.id!)).detail, /Model registration/)
        assert.equal(states.size, 3)
        const newId = (await models.run('add')).id
        const fourth = await ready((await fleet.restart(third.id!)).id!)
        assert.equal(fourth.launch?.modelId, newId)
        assert.equal(approvals, 4)
        assert.equal(keys.size, 4)
        assert.equal(paths.size, 4)
        const cancelled = fleet.restart(fourth.id!)
        await fleet.stop()
        assert.equal((await cancelled).id, undefined)
        assert.equal(fleet.active, false)
    },
)

test('Restart refuses a changed executable before stopping a healthy worker', unix, async (t) => {
    const { models, id, runtime } = await setup(t)
    let approvals = 0
    const fleet = new Fleet(
        models,
        async () => {
            approvals++
            return true
        },
        () => {},
        async () => {},
    )
    t.after(() => fleet.stop())
    const run = fleet.start(id, settings).id!
    for (let i = 0; i < 300 && fleet.state.phase !== 'Ready'; i++) await delay(10)
    assert.equal(fleet.state.phase, 'Ready')
    const pid = fleet.state.pid
    await writeFile(runtime, '#!/bin/sh\nexit 1\n')
    const result = await fleet.restart(run)
    assert.equal(result.id, undefined)
    assert.match(result.detail, /changed/)
    assert.equal(fleet.state.pid, pid)
    assert.equal(fleet.state.phase, 'Ready')
    assert.equal(approvals, 1)
    assert.equal(fleet.tracking, true)
    await fleet.stop()
    assert.equal(fleet.tracking, false)
})

test(
    'Metrics stay with the selected worker and never contain prompt text or registration paths',
    unix,
    async (t) => {
        const { models, id } = await setup(t)
        const fleet = new Fleet(
            models,
            async () => true,
            () => {},
            async () => {},
        )
        t.after(() => fleet.stop())
        const run = fleet.start(id, settings).id!
        for (let i = 0; i < 300 && fleet.state.phase !== 'Ready'; i++) await delay(10)
        assert.equal(fleet.state.phase, 'Ready')
        const send = (prompt: string) =>
            fleet.command({ action: 'send', deployment: run, input: { prompt, maxTokens: 5, temperature: 0 } })
        assert.ok('error' in send(''))
        assert.ok('id' in send('private request'))
        await fleet.stop(run)
        const t1 = fleet.metrics(run)!
        assert.equal(t1.requests.length, 1)
        assert.equal(t1.rejected, 1)
        assert.equal(t1.phases.at(-1)?.phase, 'Stopped')
        assert.doesNotMatch(JSON.stringify(t1), /private request|gguf|llama-server|tmp|sha256|digest/i)
        const next = await fleet.restart(run)
        assert.ok(next.id)
        assert.equal(fleet.metrics(next.id)?.previous, run)
        assert.equal(fleet.metrics(next.id)?.requests.length, 0)
        assert.deepEqual(fleet.metrics(run), t1)
        assert.equal(fleet.metrics('other'), null)
    },
)
