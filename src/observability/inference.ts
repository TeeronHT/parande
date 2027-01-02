import type { Measurement } from '../core/inference.js'
import type { DeploymentState } from '../core/deployment.js'
import type { MachineSample, Reading } from '../core/machine.js'

export type Sample = {
    at: number
    gap: boolean
    window: Reading
    cpu: Reading
    rss: Reading
    footprint: Reading
    threads: Reading
    source: MachineSample['source']
}
export type Trace = {
    id: string
    previous?: string
    phases: { phase: DeploymentState['phase']; at: number }[]
    requests: Measurement[]
    samples: Sample[]
    rejected: number
    evicted: number
    now: number
    estimate?: [number, number]
    context?: number
}
export function interval(end?: number, start?: number) {
    return end != null && start != null && end >= start ? end - start : undefined
}
export function stats(requests: Measurement[]) {
    const rows = requests.filter((m) => m.kind !== 'Preview')
    const done = rows.filter((m) => m.phase === 'Completed' && m.ended != null && m.sent != null)
    const distribution = (read: (m: Measurement) => number | undefined) => {
        const values = done
            .map(read)
            .filter((v): v is number => v != null)
            .sort((a, b) => a - b)
        const percentile = (p: number) => values[Math.ceil(p * values.length) - 1]
        return { n: values.length, p50: percentile(0.5), p95: percentile(0.95) }
    }
    // Shared wall time includes gaps between requests and counts simultaneous work once.
    const span = Math.max(...done.map((m) => m.ended!)) - Math.min(...done.map((m) => m.sent!))
    const tokens = done.reduce((n, m) => n + (m.outputTokens ?? 0), 0)
    return {
        total: rows.length,
        completed: done.length,
        cancelled: rows.filter((m) => m.phase === 'Cancelled').length,
        failed: rows.filter((m) => m.phase === 'Failed').length,
        timeout: rows.filter((m) => m.phase === 'Timed out').length,
        queue: distribution((m) => interval(m.sent, m.queued)),
        first: distribution((m) => interval(m.first, m.sent)),
        totalTime: distribution((m) => interval(m.ended, m.queued)),
        rate: span > 0 && done.every((m) => m.outputTokens != null) ? (1000 * tokens) / span : undefined,
    }
}
export function resources(samples: Sample[]) {
    let weighted = 0,
        time = 0
    let rss: number | undefined, footprint: number | undefined, peak: number | undefined
    for (const p of samples) {
        if (p.rss != null) rss = Math.max(rss ?? 0, p.rss)
        if (p.footprint != null) footprint = Math.max(footprint ?? 0, p.footprint)
        if (!p.gap && p.window && p.cpu != null) {
            time += p.window
            weighted += p.cpu * p.window
            peak = Math.max(peak ?? 0, p.cpu)
        }
    }
    return { rss, footprint, cpu: time ? weighted / time : undefined, peak, time }
}
