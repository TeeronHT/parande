import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import type { Counter, Snapshot } from '../../observability/metrics.js'
import type { IO } from '../../observability/resources.js'
import { value } from '../../observability/resources.js'
import type { Reading } from '../../core/machine.js'

const executable = fileURLToPath(new URL('./monitor', import.meta.url))
function check(ok: unknown): asserts ok {
    if (!ok) throw Error('Invalid monitor frame')
}
function list(input: unknown, limit: number, width: number): unknown[][] {
    check(
        Array.isArray(input) &&
            input.length <= limit &&
            input.every((a) => Array.isArray(a) && a.length === width),
    )
    return input
}
function number(n: unknown) {
    check(typeof n === 'number' && value(n) != null)
    return n
}
function integer(n: unknown) {
    check(Number.isSafeInteger(n))
    return number(n)
}
function optional(n: unknown) {
    return n == null ? null : number(n)
}
function ms(n: unknown): Reading {
    return n == null ? null : number(n) / 1e6
}
function label(s: unknown) {
    check(typeof s === 'string' && s.length <= 256)
    return (
        s
            .replace(/[\p{Cc}\p{Cf}]/gu, '')
            .split('/')
            .at(-1)!
            .trim()
            .slice(0, 96) || 'Unnamed'
    )
}
export function macFrame(json: string): Pick<
    Snapshot,
    'ioAt' | 'processAt' | 'rows' | 'coverage' | 'memory' | 'devices' | 'volumes' | 'accelerators'
> & {
    source: 'macOS native'
} {
    check(json.length <= 2097152)
    const f = JSON.parse(json)
    check(f?.v === 1 && typeof f.process?.partial === 'boolean')
    const seen = new Set<number>()
    const rows: Counter[] = list(f.process.rows, 4096, 8).map(
        ([id, start, name, parent, threads, cpu, resident, footprint]) => {
            const pid = integer(id)
            check(pid > 0 && !seen.has(pid))
            seen.add(pid)
            return {
                pid,
                start: String(integer(start)),
                started: integer(start) / 1000,
                name: label(name),
                owner: null,
                parent: integer(parent),
                threads: optional(threads),
                ms: optional(cpu),
                resident: optional(resident),
                footprint: optional(footprint),
            }
        },
    )
    check(rows.length)
    const m = f.memory
    const devices: IO[] = []
    for (const [id, name, lo, rx, tx, reads, writes, errors, drops] of list(f.network, 64, 9)) {
        const key = label(name)
        check(typeof lo === 'boolean')
        devices.push({
            name: key,
            identity: 'net/' + integer(id),
            kind: lo
                ? 'Loopback'
                : /^(utun|bridge|gif|stf|vlan|vmenet|feth|ipsec)/.test(key)
                  ? 'Virtual'
                  : 'Interface',
            read: number(rx),
            write: number(tx),
            reads: number(reads),
            writes: number(writes),
            errors: number(errors),
            drops: number(drops),
        })
    }
    for (const [i, [key, r, w, reads, writes, rt, wt]] of list(f.disks, 32, 7).entries()) {
        check(typeof key === 'string' && /^\d{1,20}$/.test(key))
        devices.push({
            name: 'Drive ' + (i + 1),
            identity: 'disk/' + key,
            kind: 'Disk',
            read: number(r),
            write: number(w),
            reads: optional(reads),
            writes: optional(writes),
            readMs: ms(rt),
            writeMs: ms(wt),
            errors: null,
            drops: null,
        })
    }
    return {
        source: 'macOS native',
        ioAt: number(f.ioAt),
        processAt: number(f.processAt),
        rows,
        coverage: f.process.partial ? 'partial' : 'complete',
        memory: {
            pressure:
                m.pressure === 1 ? 'Normal' : m.pressure === 2 ? 'Warning' : m.pressure === 4 ? 'Critical' : null,
            cache: optional(m.cache),
            wired: optional(m.wired),
            compressed: optional(m.compressed),
            swapTotal: optional(m.swapTotal),
            swapUsed: optional(m.swapUsed),
            swapIn: optional(m.swapIn),
            swapOut: optional(m.swapOut),
        },
        devices,
        volumes: list(f.volumes, 32, 3).map(([name, total, available]) => {
            check(typeof name === 'string' && /^disk[0-9s]+$/.test(name))
            return { name, total: number(total), available: number(available) }
        }),
        accelerators: list(f.gpu, 16, 2).map(([name, unified]) => {
            check(typeof unified === 'boolean')
            return { name: label(name), unified, busy: null, used: null, total: null }
        }),
    }
}

// A single outstanding request. A failed or malformed response retires the
// helper for this subscription. No stderr, inherited credentials or shell.
export class MacSession {
    private child?: ReturnType<typeof spawn>
    private pending?: { resolve: (s: string) => void; reject: () => void }
    private failed = false
    private start() {
        const child = (this.child = spawn(executable, [], {
            stdio: ['pipe', 'pipe', 'ignore'],
            env: { LC_ALL: 'C' },
        }))
        let size = 0,
            chunks: Buffer[] = []
        const fail = () => {
            if (this.child === child) this.stop()
        }
        child.on('error', fail).on('close', fail)
        child.stdin.on('error', fail)
        child.stdout.on('error', fail).on('data', (data: Buffer) => {
            if (this.child !== child) return
            size += data.length
            if (!this.pending || size > 2097153) return fail()
            chunks.push(data)
            const end = data.indexOf(10)
            if (end < 0) return
            if (end !== data.length - 1) return fail()
            this.pending.resolve(Buffer.concat(chunks).toString('utf8'))
            this.pending = undefined
            size = 0
            chunks = []
        })
    }
    async read(signal: AbortSignal) {
        signal.throwIfAborted()
        check(!this.failed && !this.pending)
        const stop = () => this.stop()
        const timeout = setTimeout(stop, 900)
        signal.addEventListener('abort', stop, { once: true })
        try {
            if (!this.child) this.start()
            return macFrame(
                await new Promise<string>((resolve, reject) => {
                    this.pending = { resolve, reject: () => reject(Error('Monitor unavailable')) }
                    this.child!.stdin!.write('1')
                }),
            )
        } catch (e) {
            this.stop()
            throw e
        } finally {
            clearTimeout(timeout)
            signal.removeEventListener('abort', stop)
        }
    }
    stop() {
        this.failed = true
        this.pending?.reject()
        this.pending = undefined
        this.child?.kill()
        this.child = undefined
    }
}
