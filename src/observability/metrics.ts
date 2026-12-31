import { processLimit } from '../core/machine.js'
import type { MachineSample, ProcessRow, Period } from '../core/machine.js'

import { resourceView, value, type Resources } from './resources.js'
export type Counter = {
    footprint?: number | null
    started?: number | null
    threads?: number | null
    parent?: number | null
    pid: number
    start: string
    name: string
    owner: number | null
    ms: number | null
    resident: number | null
}
export type Snapshot = Resources & {
    processAt?: number
    source?: MachineSample['source']
    duration?: number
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

export function project(
    id: string,
    now: Snapshot,
    last?: Snapshot,
    period: Period = 1000,
    dropped = 0,
): MachineSample {
    const elapsed = last ? now.monotonic - last.monotonic : 0
    const valid = (ms: number) => ms > 0 && ms < period * 1.65
    const prior =
        last &&
        valid(elapsed) &&
        Math.abs(now.time - last.time - elapsed) < 1000 &&
        last.cores === now.cores &&
        !dropped
            ? last
            : undefined
    const usage =
        prior && now.ticks - now.busy >= prior.ticks - prior.busy
            ? ratio(now.busy, prior.busy, now.ticks - prior.ticks)
            : null
    const midpoint = (s: Snapshot) => s.processAt ?? s.monotonic
    const scan = prior && now.source === prior.source ? midpoint(now) - midpoint(prior) : 0
    const previous = new Map(prior && valid(scan) ? prior.rows.slice(0, processLimit).map((r) => [r.pid, r]) : [])
    const rows = now.rows.length > processLimit ? now.rows.slice(0, processLimit) : now.rows
    const visible = new Set(rows.map((r) => r.pid))
    const processes: ProcessRow[] = rows.map((r) => {
        const old = previous.get(r.pid)
        const cpu = r.ms != null && old?.ms != null && old.start === r.start ? ratio(r.ms, old.ms, scan) : null
        return {
            key: [id, now.source, r.pid, r.start].join('/'),
            pid: r.pid,
            name: r.name,
            cpu,
            resident: value(r.resident),
            footprint: value(r.footprint),
            threads: value(r.threads),
            cpuMs: value(r.ms),
            started: value(r.started),
            parent: r.parent != null && r.parent !== r.pid && visible.has(r.parent) ? r.parent : null,
        }
    })
    const free = value(now.free) != null && now.free <= now.total ? now.free : null
    const io = (s: Snapshot) => s.ioAt ?? s.monotonic
    const ioElapsed = prior ? io(now) - io(prior) : 0
    const resources = resourceView(now, prior, valid(ioElapsed) ? ioElapsed : 0)
    return {
        ...resources,
        id,
        time: now.time,
        os: now.os,
        arch: now.arch,
        cores: now.cores,
        cpu: now.times?.length ? resources.shares.busy : usage !== null && usage <= 100 ? usage : null,
        total: now.total,
        free,
        used: free == null ? null : now.total - free,
        processes,
        coverage: now.rows.length > processLimit ? 'partial' : now.coverage,
        source: now.source ?? 'Unavailable',
        period,
        gap: !prior,
        dropped,
        duration: now.duration ?? 0,
        processWindow: valid(scan) ? scan : null,
        elapsed: prior ? elapsed : null,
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
