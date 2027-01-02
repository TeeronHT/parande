import { Requests, generator } from './completions.js'
import type { Command, Reply, Measurement } from '../../core/inference.js'
import { spawn, type ChildProcess } from 'node:child_process'
import { randomUUID, randomBytes } from 'node:crypto'
import { request } from 'node:http'
import { mkdtemp, chmod, rm, writeFile, lstat } from 'node:fs/promises'
import { availableParallelism, totalmem } from 'node:os'
import { setTimeout as delay } from 'node:timers/promises'
import { basename } from 'node:path'
import { type DeploymentState, combined, plan } from '../../core/deployment.js'
import { ModelError } from '../../core/models.js'
import type { Models } from './models.js'
import { probeRuntime } from './runtime.js'

type Response = { status: number; body: any }
function query(socketPath: string, key: string, signal: AbortSignal, payload?: string): Promise<Response> {
    return new Promise((resolve, reject) => {
        const req = request(
            {
                socketPath,
                path: payload ? '/v1/completions' : '/v1/models',
                method: payload ? 'POST' : 'GET',
                agent: false,
                signal,
                headers: {
                    'Content-Type': 'application/json',
                    ...(key ? { Authorization: 'Bearer ' + key } : {}),
                },
            },
            (res) => {
                const parts: Buffer[] = []
                let n = 0
                res.on('error', reject)
                res.on('data', (b: Buffer) => {
                    n += b.length
                    if (n > 131072) res.destroy(new Error())
                    else parts.push(b)
                })
                res.on('end', () => {
                    let body
                    try {
                        body = JSON.parse(Buffer.concat(parts).toString())
                    } catch {}
                    resolve({ status: res.statusCode ?? 0, body })
                })
            },
        )
        req.on('error', reject)
        req.end(payload)
    })
}
export async function ready(socket: string, key: string, alias: string, signal: AbortSignal, get = query) {
    const models = await get(socket, key, signal)
    if (models.status === 503) return false
    if (
        models.status !== 200 ||
        !Array.isArray(models.body?.data) ||
        !models.body.data.some((m: any) => m?.id === alias)
    )
        throw new ModelError('Unexpected model or authentication failure.')
    const payload = JSON.stringify({ model: alias, prompt: 'Hello', max_tokens: 1, stream: false, temperature: 0 })
    const denied = await get(socket, '', signal, payload)
    if (denied.status === 503) return false
    if (![401, 403].includes(denied.status)) throw new ModelError('Runtime did not enforce authentication.')
    const test = await get(socket, key, signal, payload)
    if (test.status === 503) return false
    if (
        test.status !== 200 ||
        typeof test.body?.choices?.[0]?.text !== 'string' ||
        test.body?.usage?.completion_tokens !== 1
    )
        throw new ModelError('One-token readiness check failed.')
    return true
}
async function waitReady(socket: string, key: string, alias: string, signal: AbortSignal) {
    for (;;) {
        await delay(250, undefined, { signal })
        const stat = await lstat(socket, { bigint: true }).catch(() => undefined)
        if (!stat) continue
        if (!stat.isSocket() || Number(stat.uid) !== process.getuid?.())
            throw new ModelError('Unexpected local endpoint.')
        // The containing directory is already private. Avoid following a swapped symlink with chmod.
        try {
            if (await ready(socket, key, alias, signal)) {
                const checked = await lstat(socket, { bigint: true })
                if (
                    !checked.isSocket() ||
                    checked.uid !== stat.uid ||
                    checked.ino !== stat.ino ||
                    checked.dev !== stat.dev
                )
                    throw new ModelError('Endpoint changed during verification.')
                return checked
            }
        } catch (e) {
            // A socket may have been bound before the accept loop is ready.
            if ((e as NodeJS.ErrnoException).code !== 'ECONNREFUSED') throw e
        }
    }
}
type Approve = (detail: string, risk: boolean) => Promise<boolean>
const mib = (n: number) => Math.ceil(n / 2 ** 20) + ' MiB'
export class Deployment {
    state: DeploymentState = { phase: 'Stopped', detail: '' }
    private requests?: Requests
    private events: Measurement[] = []
    measurements() {
        return this.events.map((m) => ({ ...m }))
    }
    command(c: Command): Reply {
        if (!this.requests || !this.controller || this.controller.signal.aborted)
            return { error: 'Deployment is unavailable.' }
        return this.requests.command(c)
    }
    private controller?: AbortController
    private done?: Promise<void>
    constructor(
        private models: Models,
        private approve: Approve,
        private publish: (s: DeploymentState) => void,
        private check: (
            socket: string,
            key: string,
            alias: string,
            signal: AbortSignal,
        ) => Promise<import('node:fs').BigIntStats | void> = waitReady,
        private timeout = 180000,
        private connect = generator,
        private minute = 60000,
        private previous?: DeploymentState,
        private observe?: (event: Measurement) => void,
    ) {}
    get active() {
        return !!this.controller
    }
    start(id: string, input: unknown, runtimeId?: string, others: NonNullable<DeploymentState['launch']>[] = []) {
        if (this.active || typeof id !== 'string' || id.length !== 36) return
        const controller = (this.controller = new AbortController())
        this.done = this.run(id, input, controller.signal, runtimeId, others)
    }
    async stop() {
        if (this.controller) {
            this.controller.abort()
            await this.done
        }
    }
    private async run(
        id: string,
        input: unknown,
        signal: AbortSignal,
        runtimeId: string | undefined,
        others: NonNullable<DeploymentState['launch']>[],
    ) {
        const alias = randomUUID(),
            started = Date.now()
        let dir = '',
            file = this.previous?.file ?? '',
            child: ChildProcess | undefined,
            exit: Promise<void> | undefined,
            failed = false,
            reason = 'Stopped.'
        this.events = []
        let launch = this.previous?.launch
        const update = (phase: DeploymentState['phase'], detail: string) => {
            this.state = {
                phase,
                detail,
                id: alias,
                replaces: this.previous?.id,
                file,
                started,
                launch,
                pid: phase === 'Ready' || phase === 'Loading' ? child?.pid : undefined,
            }
            this.publish(this.state)
        }
        try {
            update('Validating', 'Checking registration…')
            if (!['linux', 'darwin'].includes(process.platform))
                throw new ModelError('Private local deployment requires macOS or Linux.')
            if (this.models.mutating) throw new ModelError('Wait for registration to finish before starting.')
            const files = await this.models.launchFiles(id, signal, runtimeId)
            const { model, runtime, info } = files
            if (launch && (model.digest !== launch.modelDigest || runtime.digest !== launch.runtimeDigest))
                throw new ModelError('Registration changed during restart. Review the launch in Overview.')
            file = basename(model.path).replace(/[\p{Cc}\p{Cf}]/gu, '')
            const p = plan(input, info, availableParallelism(), totalmem())
            const aggregate = combined(p, others, totalmem(), availableParallelism())
            const summary = [
                'Model  ' + model.path,
                model.digest,
                'Runtime  ' + runtime.path,
                runtime.digest,
                p.threads + ' threads · ' + p.layers + ' GPU layers · batch ' + p.batch,
                p.context + ' tokens × ' + p.slots + ' slots · ' + p.total + ' total · FP16 cache',
                'Estimated ' +
                    mib(p.low) +
                    ' – ' +
                    mib(p.high) +
                    (p.kv ? '' : ' plus unknown KV cache') +
                    ' · ' +
                    mib(totalmem()) +
                    ' physical RAM',
                'Weights ' +
                    mib(info.weightBytes) +
                    ' · FP16 KV ' +
                    (p.kv ? mib(p.kv) : 'unknown') +
                    ' · buffers and overhead ' +
                    p.overhead.map(mib).join(' – '),
                'Combined (' +
                    (others.length + 1) +
                    ') ' +
                    mib(aggregate.low) +
                    ' – ' +
                    mib(aggregate.high) +
                    (aggregate.unknown ? ' plus unknown cache' : '') +
                    ' · ' +
                    aggregate.threads +
                    ' threads / ' +
                    availableParallelism() +
                    ' logical CPUs',
                aggregate.risk
                    ? 'Memory pressure possible. Device capacity and fit are unverified.'
                    : 'This is a rough estimate. Other applications also need memory.',
                'Worker CPU and memory are sampled while Parande is visible. Metrics stay in memory.',
                'The runtime can access your files. Temporary chats stay in memory. Saved chats are local plain text. The runtime may keep its own data.',
                'Run trusted code as your account. Check flags, start a private Unix socket and generate one test token. Stop after ' +
                    p.idle +
                    ' idle minutes.',
            ].join('\n')
            signal.throwIfAborted()
            if (!(await this.approve(summary, aggregate.risk))) {
                reason = 'Launch declined.'
                return
            }
            signal.throwIfAborted()
            update('Validating', 'Verifying SHA-256 fingerprints…')
            await files.validate()
            update('Validating', 'Checking runtime options…')
            const report = await probeRuntime(runtime.path, signal, files.verify)
            if (!report.privateLaunch)
                throw new ModelError('This build does not advertise all required private launch options.')
            if (
                p.layers &&
                !report.devices.some((d) => /^(Metal|CUDA|Vulkan|ROCm|SYCL|OpenCL|HIP|MUSA|CANN)/i.test(d))
            )
                throw new ModelError('No supported accelerator was detected.')
            launch = Object.freeze({
                ...p,
                modelId: id,
                runtimeId: runtime.id,
                modelName: info.name || file,
                version: report.version,
                modelDigest: model.digest,
                runtimeDigest: runtime.digest,
                ramEstimate: [p.low, p.high] as [number, number],
                cacheKnown: p.kv !== undefined,
            })
            update('Starting', 'Preparing private socket…')
            dir = await mkdtemp('/tmp/parande-')
            await chmod(dir, 0o700)
            const socket = dir + '/server.sock',
                key = randomBytes(32).toString('hex'),
                secret = dir + '/key'
            await writeFile(secret, key + '\n', { mode: 0o600, flag: 'wx' })
            try {
                await lstat(socket)
                throw new ModelError('Private endpoint already exists.')
            } catch (e) {
                if ((e as NodeJS.ErrnoException).code !== 'ENOENT') throw e
            }
            await files.verify()
            signal.throwIfAborted()
            child = spawn(
                runtime.path,
                [
                    '--model',
                    model.path,
                    '--alias',
                    alias,
                    '--host',
                    socket,
                    '--api-key-file',
                    secret,
                    '--offline',
                    '--no-webui',
                    '--no-slots',
                    '--no-mmproj',
                    ...(report.noCache ? ['--no-cache-prompt'] : []),
                    ...(report.noAgent ? ['--no-agent'] : []),
                    ...(report.noProxy ? ['--no-ui-mcp-proxy'] : []),
                    '--threads',
                    String(p.threads),
                    '--ctx-size',
                    String(p.total),
                    '--parallel',
                    String(p.slots),
                    '--batch-size',
                    String(p.batch),
                    '--gpu-layers',
                    String(p.layers),
                    '--cache-type-k',
                    'f16',
                    '--cache-type-v',
                    'f16',
                ],
                { cwd: dir, env: { HOME: dir, TMPDIR: dir, PATH: '/usr/bin:/bin', LC_ALL: 'C' }, stdio: 'ignore' },
            )
            const proc = child
            exit = new Promise<void>((resolve) => {
                proc.once('error', () => {
                    if (!proc.pid) resolve()
                })
                proc.once('exit', () => resolve())
            })
            const died = exit.then(() => {
                throw new ModelError(
                    'Runtime exited unexpectedly. Check model compatibility and available memory.',
                )
            })
            const deadline = AbortSignal.timeout(this.timeout)
            const load = new AbortController()
            let endpoint: import('node:fs').BigIntStats | void
            update('Loading', 'Verifying authentication, model and one test token…')
            try {
                endpoint = await Promise.race([
                    died,
                    this.check(socket, key, alias, AbortSignal.any([signal, deadline, load.signal])),
                ])
            } catch (e) {
                if (deadline.aborted) throw new ModelError('Loading timed out.')
                throw e
            } finally {
                load.abort()
            }
            signal.throwIfAborted()
            // The runtime has demonstrated possession of the per-launch key.
            await rm(secret)

            const verify = async () => {
                const live = await lstat(socket, { bigint: true })
                if (
                    !endpoint ||
                    !live.isSocket() ||
                    live.dev !== endpoint.dev ||
                    live.ino !== endpoint.ino ||
                    live.uid !== BigInt(process.getuid!())
                )
                    throw new ModelError('Private endpoint changed.')
            }
            signal.throwIfAborted()
            let wake!: () => void
            const expired = new Promise<void>((resolve) => {
                wake = resolve
            })
            let timer: NodeJS.Timeout | undefined
            const activity = (running: number, waiting: number) => {
                clearTimeout(timer)
                if (!running && !waiting) timer = setTimeout(wake, p.idle * this.minute)
                if (this.state.running !== running || this.state.waiting !== waiting) {
                    this.state = { ...this.state, running, waiting }
                    this.publish(this.state)
                }
            }
            this.requests = new Requests(
                alias,
                p.slots,
                p.context,
                this.connect(socket, key, alias, verify),
                activity,
                120000,
                (event) => {
                    this.observe?.(event)
                    this.events.push(event)
                    if (this.events.length > 256) this.events.shift()
                },
            )
            update(
                'Ready',
                report.version +
                    ' · one token verified · ' +
                    p.total +
                    ' context requested · ' +
                    p.idle +
                    ' min idle limit',
            )
            signal.addEventListener('abort', wake, { once: true })
            if (signal.aborted) wake()
            try {
                activity(0, 0)
                await Promise.race([died, expired])
                if (!signal.aborted) reason = 'Idle limit reached.'
            } finally {
                signal.removeEventListener('abort', wake)
                clearTimeout(timer)
            }
        } catch (e) {
            if (!signal.aborted) {
                failed = true
                reason =
                    e instanceof ModelError
                        ? e.message
                        : 'Launch failed. Check file access and private socket support.'
            }
        } finally {
            this.requests?.close(failed)
            this.requests = undefined
            if (child?.pid && exit && child.exitCode === null && child.signalCode === null) {
                update('Stopping', 'Waiting for the runtime to exit…')
                child.kill('SIGTERM')
                await Promise.race([exit, delay(3000, undefined, { ref: false })])
                if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL')
                await exit
            }
            if (dir)
                try {
                    await rm(dir, { recursive: true, force: true })
                } catch {
                    failed = true
                    reason += ' Temporary directory cleanup failed.'
                }
            this.controller = undefined
            update(failed ? 'Failed' : 'Stopped', reason)
        }
    }
}
