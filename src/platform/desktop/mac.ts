import type { Counter, Snapshot } from '../../observability/metrics.js'
import type { IO } from '../../observability/resources.js'
import { value } from '../../observability/resources.js'
import type { Reading } from '../../core/machine.js'

// Do not propagate JSON parser errors. They can include private frame contents.
type Section = 'JSON' | 'header' | 'processes' | 'network' | 'disks' | 'memory' | 'volumes' | 'GPU'
export class MacFrameError extends Error {
    constructor(section: Section) {
        super('Invalid macOS frame (' + section + ')')
    }
}

// M6.3 boxed the C loopback comparison as an integer.
function loopback(flag: unknown): boolean {
    check(typeof flag === 'boolean' || flag === 0 || flag === 1)
    return flag === true || flag === 1
}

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
    let section: Section = 'JSON'
    try {
        check(json.length <= 2097152)
        const f = JSON.parse(json)
        section = 'header'
        check(f?.v === 1 && typeof f.process?.partial === 'boolean')
        const ioAt = number(f.ioAt),
            processAt = number(f.processAt)
        section = 'processes'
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
        section = 'network'
        const devices: IO[] = []
        for (const [id, name, lo, rx, tx, reads, writes, errors, drops] of list(f.network, 64, 9)) {
            const key = label(name)
            const local = loopback(lo)
            devices.push({
                name: key,
                identity: 'net/' + integer(id),
                kind: local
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
        section = 'disks'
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
        section = 'memory'
        const memory: NonNullable<Snapshot['memory']> = {
            pressure:
                m.pressure === 1 ? 'Normal' : m.pressure === 2 ? 'Warning' : m.pressure === 4 ? 'Critical' : null,
            cache: optional(m.cache),
            wired: optional(m.wired),
            compressed: optional(m.compressed),
            swapTotal: optional(m.swapTotal),
            swapUsed: optional(m.swapUsed),
            swapIn: optional(m.swapIn),
            swapOut: optional(m.swapOut),
        }
        section = 'volumes'
        const volumes = list(f.volumes, 32, 3).map(([name, total, available]) => {
            check(typeof name === 'string' && /^disk[0-9s]+$/.test(name))
            return { name, total: number(total), available: number(available) }
        })
        section = 'GPU'
        const accelerators = list(f.gpu, 16, 2).map(([name, unified]) => {
            check(typeof unified === 'boolean')
            return { name: label(name), unified, busy: null, used: null, total: null }
        })
        return {
            source: 'macOS native',
            ioAt,
            processAt,
            rows,
            coverage: f.process.partial ? 'partial' : 'complete',
            memory,
            devices,
            volumes,
            accelerators,
        }
    } catch {
        throw new MacFrameError(section)
    }
}
