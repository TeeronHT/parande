import type { Accelerator, Core, Device, Memory, Volume, Reading } from '../core/machine.js'

export type CpuTimes = { user: number; system: number; idle: number }
export type IO = Omit<Device, 'readLatency' | 'writeLatency'> & {
    identity: string
    readMs?: Reading
    writeMs?: Reading
}
export type Resources = {
    times?: CpuTimes[]
    memory?: Partial<Memory>
    volumes?: Volume[]
    devices?: IO[]
    accelerators?: Accelerator[]
    ioAt?: number
}
export function value(n?: Reading): Reading {
    return n != null && Number.isFinite(n) && n >= 0 && n <= Number.MAX_SAFE_INTEGER ? n : null
}
function delta(a?: Reading, b?: Reading) {
    return value(a) != null && value(b) != null ? value(a! - b!) : null
}
function rate(a: Reading | undefined, b: Reading | undefined, ms: number) {
    const n = delta(a, b)
    return n == null || ms <= 0 ? null : value((1000 * n) / ms)
}
function average(a: Reading | undefined, b: Reading | undefined, count: Reading) {
    const d = delta(a, b)
    return d == null || !count ? null : value(d / count)
}
function changes(a: CpuTimes, b?: CpuTimes): CpuTimes | null {
    const user = delta(a.user, b?.user),
        system = delta(a.system, b?.system),
        idle = delta(a.idle, b?.idle)
    return user == null || system == null || idle == null ? null : { user, system, idle }
}
function percent(t: CpuTimes | null): Core {
    const total = t && t.user + t.system + t.idle
    if (!t || !total) return { user: null, system: null, idle: null, busy: null }
    return {
        user: (100 * t.user) / total,
        system: (100 * t.system) / total,
        idle: (100 * t.idle) / total,
        busy: (100 * (t.user + t.system)) / total,
    }
}
export function resourceView(now: Resources, last: Resources | undefined, ms: number) {
    const changesByCore = (now.times ?? []).map((t, i) => changes(t, last?.times?.[i]))
    const total = { user: 0, system: 0, idle: 0 }
    for (const d of changesByCore)
        if (d) {
            total.user += d.user
            total.system += d.system
            total.idle += d.idle
        }
    const shares = percent(changesByCore.includes(null) ? null : total)
    const m = now.memory,
        prev = last?.memory
    const memory: Memory = {
        available: value(m?.available),
        cache: value(m?.cache),
        wired: value(m?.wired),
        compressed: value(m?.compressed),
        pressure: m?.pressure ?? null,
        stalled: value(m?.stalled),
        groupCurrent: value(m?.groupCurrent),
        groupLimit: value(m?.groupLimit),
        groupCPU: value(m?.groupCPU),
        swapTotal: value(m?.swapTotal),
        swapUsed: value(m?.swapUsed),
        swapIn: rate(m?.swapIn, prev?.swapIn, ms),
        swapOut: rate(m?.swapOut, prev?.swapOut, ms),
    }
    const previous = new Map(last?.devices?.map((d) => [d.identity, d]))
    const devices: Device[] = (now.devices ?? []).map((d) => {
        const p = previous.get(d.identity)
        const old = p?.kind === d.kind && p.name === d.name && ms > 0 ? p : undefined
        const reads = delta(d.reads, old?.reads),
            writes = delta(d.writes, old?.writes)
        return {
            name: d.name,
            kind: d.kind,
            read: rate(d.read, old?.read, ms),
            write: rate(d.write, old?.write, ms),
            reads: rate(d.reads, old?.reads, ms),
            writes: rate(d.writes, old?.writes, ms),
            readLatency: average(d.readMs, old?.readMs, reads),
            writeLatency: average(d.writeMs, old?.writeMs, writes),
            errors: rate(d.errors, old?.errors, ms),
            drops: rate(d.drops, old?.drops, ms),
        }
    })
    const accelerators = (now.accelerators ?? []).map(({ name, unified, busy, used, total }) => ({
        name,
        unified,
        busy: busy != null && busy <= 100 ? value(busy) : null,
        used: value(used),
        total: value(total),
    }))
    const volumes = (now.volumes ?? [])
        .filter((v) => value(v.total) && value(v.available) != null && v.available <= v.total)
        .map(({ name, available, total }) => ({ name, available, total }))
    return { perCore: changesByCore.map(percent), shares, memory, devices, accelerators, volumes }
}
