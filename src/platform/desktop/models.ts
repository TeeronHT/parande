import { randomUUID, createHash } from 'node:crypto'
import { constants, type BigIntStats } from 'node:fs'
import { lstat, realpath, open, rename, unlink, type FileHandle } from 'node:fs/promises'
import { basename, join, isAbsolute, relative, sep } from 'node:path'
import { totalmem, availableParallelism } from 'node:os'
import { inspectGGUF } from '../../models/gguf.js'
import {
    ModelError,
    type Catalog,
    type CatalogAction,
    type ModelProgress,
    type CatalogResult,
    type Registration,
    type RuntimeInfo,
} from '../../core/models.js'
import { probeRuntime } from './runtime.js'

type RecordFile = { id: string; path: string; stamp: string; bytes: number; digest: string }
type Store = {
    version: 1
    others?: (RecordFile & { info: RuntimeInfo })[]
    models: RecordFile[]
    runtime?: RecordFile & { info: RuntimeInfo }
}
type Hooks = {
    choose: (runtime: boolean) => Promise<string | undefined>
    approve: (path: string, digest: string) => Promise<boolean>
    progress: (event: ModelProgress) => void
}
const stamp = (s: BigIntStats) => [s.dev, s.ino, s.size, s.mtimeNs, s.ctimeNs].join(':')
const limit = 1024 * 1024
const unavailable = 'The selected file is unavailable or changed. Choose the original file again.'
function check(ok: unknown, message = unavailable): asserts ok {
    if (!ok) throw new ModelError(message)
}
function validRecord(r: RecordFile) {
    return (
        r &&
        typeof r.path === 'string' &&
        isAbsolute(r.path) &&
        !r.path.includes('\0') &&
        typeof r.id === 'string' &&
        /^[a-f0-9-]{36}$/.test(r.id) &&
        typeof r.stamp === 'string' &&
        typeof r.digest === 'string' &&
        /^[a-f0-9]{64}$/.test(r.digest) &&
        Number.isSafeInteger(r.bytes) &&
        r.bytes > 0
    )
}
function validRuntime(info: RuntimeInfo) {
    return (
        info &&
        typeof info.version === 'string' &&
        info.version.length <= 128 &&
        Array.isArray(info.devices) &&
        info.devices.length <= 32 &&
        info.devices.every((n) => typeof n === 'string' && n.length < 64) &&
        [info.context, info.parallel, info.offload, info.server].every((v) => typeof v === 'boolean')
    )
}
async function readAt(file: FileHandle, offset: number, length: number) {
    const bytes = Buffer.alloc(length)
    for (let i = 0; i < length;) {
        const { bytesRead } = await file.read(bytes, i, length - i, offset + i)
        check(bytesRead)
        i += bytesRead
    }
    return bytes
}
const flags = constants.O_RDONLY | (constants.O_NOFOLLOW || 0) | (constants.O_NONBLOCK || 0)
export class Models {
    private file: string
    mutating = false
    private job?: AbortController
    constructor(
        private root: string,
        private hooks: Hooks,
        private probe = probeRuntime,
    ) {
        this.file = join(root, 'models.json')
    }
    cancel() {
        this.job?.abort()
    }
    private async load(): Promise<Store> {
        try {
            const f = await open(this.file, flags)
            try {
                const stat = await f.stat()
                if (!stat.isFile() || stat.size > limit) throw Error()
                const s: Store = JSON.parse((await readAt(f, 0, stat.size)).toString('utf8'))
                if (
                    s.version !== 1 ||
                    (s.others !== undefined &&
                        (!Array.isArray(s.others) ||
                            s.others.length > 15 ||
                            !s.runtime ||
                            !s.others.every((r) => validRecord(r) && validRuntime(r.info)) ||
                            new Set([s.runtime, ...s.others].map((r) => r.id)).size !== s.others.length + 1)) ||
                    !Array.isArray(s.models) ||
                    s.models.length > 128 ||
                    !s.models.every(validRecord) ||
                    new Set(s.models.map((m) => m.id)).size !== s.models.length ||
                    (s.runtime && (!validRecord(s.runtime) || !validRuntime(s.runtime.info)))
                )
                    throw Error()
                return s
            } finally {
                await f.close()
            }
        } catch (e) {
            if ((e as NodeJS.ErrnoException).code === 'ENOENT') return { version: 1, models: [] }
            throw new ModelError('Cannot read the model registry. It was left untouched.')
        }
    }
    private async save(s: Store, signal: AbortSignal) {
        const text = JSON.stringify(s)
        check(Buffer.byteLength(text) <= limit, 'Model registry size limit reached.')
        const temp = this.file + '.' + randomUUID()
        const f = await open(temp, 'wx', 0o600)
        try {
            try {
                await f.writeFile(text)
                await f.sync()
            } finally {
                await f.close()
            }
            signal.throwIfAborted()
            await rename(temp, this.file)
        } finally {
            await unlink(temp).catch(() => {})
        }
    }
    private async verify(path: string) {
        const actual = await realpath(path)
        const rel = relative(this.root, actual)
        check(
            actual === path && (rel === '..' || rel.startsWith('..' + sep) || isAbsolute(rel)),
            'Select an original file outside Parande’s private storage.',
        )
        const s = await lstat(path, { bigint: true })
        check(
            s.isFile() && s.size > 0 && s.size <= BigInt(Number.MAX_SAFE_INTEGER),
            'Choose a nonempty regular file.',
        )
        return s
    }
    private async describe(r: RecordFile): Promise<Registration> {
        let state: Registration['state'] = 'current'
        try {
            if (stamp(await this.verify(r.path)) !== r.stamp) state = 'changed'
        } catch (e) {
            state = (e as NodeJS.ErrnoException).code === 'ENOENT' ? 'missing' : 'unavailable'
        }
        return {
            id: r.id,
            file: basename(r.path).replace(/[\p{Cc}\p{Cf}]/gu, ''),
            bytes: r.bytes,
            digest: r.digest,
            state,
        }
    }
    private async catalog(s: Store): Promise<Catalog> {
        const models: Registration[] = []
        for (const m of s.models) models.push(await this.describe(m))
        const runtimes: NonNullable<Catalog['runtimes']> = []
        for (const runtime of s.runtime ? [s.runtime, ...(s.others ?? [])] : []) {
            const { version, devices, parallel, context, server, offload } = runtime.info
            runtimes.push({
                ...(await this.describe(runtime)),
                info: { version, devices, parallel, context, server, offload },
            })
        }
        return {
            models,
            runtime: runtimes[0],
            runtimes,
            ram: totalmem(),
            cores: availableParallelism(),
            arch: process.arch,
            platform: process.platform,
        }
    }
    private async digest(f: FileHandle, size: number, signal: AbortSignal, runtime: boolean) {
        const hash = createHash('sha256'),
            buffer = Buffer.alloc(Math.min(size, 2 ** 20))
        let previous = -1
        for (let offset = 0; offset < size;) {
            signal.throwIfAborted()
            const { bytesRead } = await f.read(buffer, 0, Math.min(buffer.length, size - offset), offset)
            check(bytesRead)
            hash.update(buffer.subarray(0, bytesRead))
            offset += bytesRead
            const percent = Math.floor((100 * offset) / size)
            if (percent !== previous)
                this.hooks.progress({ stage: runtime ? 'Checking runtime' : 'Hashing model', percent })
            previous = percent
        }
        signal.throwIfAborted()
        return hash.digest('hex')
    }
    // A registration can be removed and added again while a worker is stopped.
    // Only recover a missing ID by an unambiguous match on the original bytes.
    async resolveRestart(plan: NonNullable<import('../../core/deployment.js').DeploymentState['launch']>) {
        const s = await this.load()
        const match = (records: RecordFile[], id: string | undefined, digest: string) => {
            const old = records.find((r) => r.id === id)
            if (old) return old.digest === digest ? old.id : undefined
            const same = records.filter((r) => r.digest === digest)
            return same.length === 1 ? same[0].id : undefined
        }
        const model = match(s.models, plan.modelId, plan.modelDigest)
        const runtime = match(
            s.runtime ? [s.runtime, ...(s.others ?? [])] : [],
            plan.runtimeId,
            plan.runtimeDigest,
        )
        check(model, 'Model registration changed. Select the model in Overview.')
        check(runtime, 'Runtime registration changed. Check Runtime settings.')
        for (const record of [
            s.models.find((m) => m.id === model)!,
            [s.runtime, ...(s.others ?? [])].find((r) => r?.id === runtime)!,
        ]) {
            check(
                (await this.describe(record)).state === 'current',
                'A launch file changed or moved. Recheck it before restarting.',
            )
        }
        return { model, runtime }
    }
    async launchFiles(id: string, signal: AbortSignal, runtimeId?: string) {
        const s = await this.load()
        const model = s.models.find((m) => m.id === id),
            runtime =
                runtimeId === undefined || runtimeId === s.runtime?.id
                    ? s.runtime
                    : s.others?.find((r) => r.id === runtimeId)
        check(model && runtime, 'Register a model and a trusted runtime first.')
        const verify = async () => {
            for (const r of [model, runtime]) {
                signal.throwIfAborted()
                check(
                    stamp(await this.verify(r.path)) === r.stamp,
                    'A registered file changed. Recheck it before starting.',
                )
            }
        }
        await verify()
        check(
            !/[\p{Cc}\p{Cf}]/u.test(model.path + runtime.path) &&
                /\.gguf$/i.test(model.path) &&
                basename(runtime.path) === 'llama-server',
            'Invalid launch files.',
        )
        async function read<T>(record: RecordFile, fn: (file: FileHandle) => Promise<T>) {
            const file = await open(record.path, flags)
            try {
                check(stamp(await file.stat({ bigint: true })) === record.stamp)
                const result = await fn(file)
                check(stamp(await file.stat({ bigint: true })) === record.stamp)
                return result
            } finally {
                await file.close()
            }
        }
        const info = await read(model, (f) => inspectGGUF(model.bytes, (at, n) => readAt(f, at, n), signal))
        const validate = async () => {
            for (const r of [runtime, model]) {
                const digest = await read(r, (f) => this.digest(f, r.bytes, signal, r === runtime))
                check(digest === r.digest, 'Fingerprint mismatch. Recheck the selected files.')
            }
            await verify()
        }
        return { model, runtime, info, verify, validate }
    }
    async run(action: CatalogAction, id?: string): Promise<CatalogResult> {
        check(!this.job, 'A model operation is already running.')
        this.mutating = action !== 'list' && action !== 'inspect'
        const job = (this.job = new AbortController())
        try {
            const result = await this.perform(action, id, job.signal)
            job.signal.throwIfAborted()
            return result
        } catch (error) {
            if (job.signal.aborted) throw new ModelError('Cancelled.')
            if (error instanceof ModelError) throw error
            throw new ModelError('Could not complete this model operation. Check file access and try again.')
        } finally {
            this.mutating = false
            this.job = undefined
        }
    }
    private async perform(
        action: CatalogAction,
        id: string | undefined,
        signal: AbortSignal,
    ): Promise<CatalogResult> {
        const s = await this.load()
        const registry = async () => ({ catalog: await this.catalog(s) })
        if (action === 'useRuntime') {
            const next = s.others?.find((r) => r.id === id)
            check(next && s.runtime, 'Unknown runtime.')
            s.others = [s.runtime, ...s.others!.filter((r) => r !== next)]
            s.runtime = next
            await this.save(s, signal)
            return registry()
        }
        const old = s.models.find((m) => m.id === id)
        const needsID = ['inspect', 'rescan', 'locate', 'forget'].includes(action)
        check(needsID ? !!old : id === undefined, 'Invalid model registration.')
        if (action === 'list') return registry()
        if (action === 'removeRuntime' || action === 'clear' || action === 'forget') {
            if (action === 'clear') {
                delete s.runtime
                delete s.others
            }
            if (action === 'removeRuntime') {
                s.runtime = s.others?.shift()
                if (!s.runtime) delete s.others
            }
            if (action === 'clear') s.models = []
            if (action === 'forget') s.models = s.models.filter((m) => m !== old)
            await this.save(s, signal)
            return registry()
        }
        check(
            ['add', 'inspect', 'rescan', 'locate', 'runtime', 'homebrew'].includes(action),
            'Unknown model action.',
        )
        const runtime = action === 'runtime' || action === 'homebrew'
        const pick = runtime || action === 'locate' || action === 'add'
        let found: string | undefined
        if (action === 'homebrew') {
            check(process.platform === 'darwin', 'Homebrew discovery requires macOS.')
            for (const base of ['/opt/homebrew', '/usr/local']) {
                const actual = await realpath(base + '/bin/llama-server').catch(() => undefined)
                if (actual?.startsWith(base + '/Cellar/llama.cpp/') && basename(actual) === 'llama-server') {
                    found = actual
                    break
                }
            }
            check(found, 'No standard Homebrew installation found. Choose the executable manually.')
        }
        const selected = found ?? (pick ? await this.hooks.choose(runtime) : old?.path)
        if (!selected) return registry()
        signal.throwIfAborted()
        check(
            isAbsolute(selected) && !(await lstat(selected)).isSymbolicLink(),
            'Choose the original file instead of a link.',
        )
        const path = pick ? await realpath(selected) : selected
        const stat = await this.verify(path)
        const size = Number(stat.size)
        const current = stamp(stat)
        if (runtime) {
            check(
                basename(path) === (process.platform === 'win32' ? 'llama-server.exe' : 'llama-server') &&
                    (process.platform === 'win32' || (stat.mode & 0o111n) !== 0n),
                'Select the installed llama-server executable.',
            )
            check(!/[\p{Cc}\p{Cf}]/u.test(path), 'Unsupported runtime path.')
        } else {
            check(
                /\.gguf$/i.test(path) && !/-\d{5}-of-\d{5}\.gguf$/i.test(path),
                'Choose a single, unsplit .gguf file.',
            )
            check(old || s.models.length < 128, 'Model registration limit reached.')
            check(
                !s.models.some((m) => m !== old && (m.path === path || m.stamp === current)),
                'This file is already registered.',
            )
            if (action === 'inspect')
                check(current === old?.stamp, 'The model changed. Rescan before inspecting it.')
        }
        const file = await open(path, flags)
        try {
            const verify = async () => {
                signal.throwIfAborted()
                check(
                    stamp(await file.stat({ bigint: true })) === current &&
                        stamp(await this.verify(path)) === current,
                )
            }
            await verify()
            if (!runtime) this.hooks.progress({ stage: 'Reading metadata', percent: 0 })
            const info = runtime ? undefined : await inspectGGUF(size, (at, n) => readAt(file, at, n), signal)
            await verify()
            if (action === 'inspect') return { ...(await registry()), id, info }
            const digest = await this.digest(file, size, signal, runtime)
            await verify()
            const record = { id: old?.id ?? randomUUID(), path, bytes: size, digest, stamp: current }
            if (runtime) {
                const entries = s.runtime ? [s.runtime, ...(s.others ?? [])] : []
                const same = entries.find((r) => r.path === path)
                check(same || entries.length < 16, 'Forget a runtime before adding another.')
                if (same) record.id = same.id
                if (!(await this.hooks.approve(path, digest))) return registry()
                await verify()
                this.hooks.progress({ stage: 'Probing runtime', percent: 100 })
                const report = await this.probe(path, signal, verify)
                await verify()
                s.others = entries.filter((r) => r !== same)
                s.runtime = { ...record, info: report }
            } else {
                if (action === 'locate')
                    check(old?.digest === digest, 'Contents differ. Add this as a separate model.')
                if (old) s.models[s.models.indexOf(old)] = record
                else s.models.push(record)
            }
            await this.save(s, signal)
            return { ...(await registry()), id: runtime ? undefined : record.id, info }
        } finally {
            await file.close()
        }
    }
}
