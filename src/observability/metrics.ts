import type { MachineSample, ProcessRow } from '../core/machine.js'

export type Counter = {
    pid: number
    start: string
    name: string
    owner: number | null
    ms: number | null
    resident: number | null
}
export type Snapshot = {
    time: number
    monotonic: number
    os: string
    arch: string
    cores: number
    busy: number
    ticks: number
    total: number
    free: number
    rows: Counter[]
    coverage: MachineSample['coverage']
}

// A shared view gets a separate record type. It never receives a personal
// snapshot, totals, process ancestry or counts from other accounts.
export function sharedRows(rows: Counter[], uid: number) {
    if (!Number.isSafeInteger(uid) || uid < 0) return []
    return rows.filter((r) => r.owner === uid).map((r) => ({ pid: r.pid, name: r.name, resident: r.resident }))
}

function ratio(current: number, prior: number, elapsed: number) {
    const delta = current - prior
    return elapsed > 0 && delta >= 0 && Number.isFinite(delta) ? (100 * delta) / elapsed : null
}

export function project(id: string, now: Snapshot, last?: Snapshot): MachineSample {
    const elapsed = last ? now.monotonic - last.monotonic : 0
    const contiguous =
        last &&
        elapsed > 0 &&
        elapsed < 2600 &&
        Math.abs(now.time - last.time - elapsed) < 1000 &&
        last.cores === now.cores
    const usage = contiguous ? ratio(now.busy, last.busy, now.ticks - last.ticks) : null
    const key = (r: Counter) => id + '/' + r.pid + '/' + r.start
    const previous = new Map(contiguous ? last.rows.map((r) => [key(r), r.ms]) : [])
    const processes: ProcessRow[] = now.rows.map((r) => {
        const k = key(r)
        const ms = previous.get(k)
        const cpu = r.ms != null && ms != null ? ratio(r.ms, ms, elapsed) : null
        return { key: k, pid: r.pid, name: r.name, cpu, resident: r.resident }
    })
    return {
        id,
        time: now.time,
        os: now.os,
        arch: now.arch,
        cores: now.cores,
        cpu: usage !== null && usage <= 100 ? usage : null,
        total: now.total,
        used: Math.max(0, now.total - now.free),
        processes,
        coverage: now.coverage,
    }
}

export type Point = { gap?: boolean; time: number; cpu: number | null; memory: number | null }
export class History {
    points: Point[] = []
    add(p: Point) {
        if (this.points.length && this.points.at(-1)!.time >= p.time) this.clear()
        this.points.push(p)
        while (this.points.length > 300 || this.points[0].time <= p.time - 300000) this.points.shift()
    }
    clear() {
        this.points = []
    }
}
