import type { DeploymentState } from '../../core/deployment.js'
import type { Measurement } from '../../core/inference.js'
import type { MachineEvent } from '../../core/machine.js'
import type { Trace } from '../../observability/inference.js'

// Session-only. Never hold a Frame, a launch plan, a process row or runtime error text.
export class RunTrace {
    private identity?: string
    private pid?: number
    private since = Infinity
    private data: Trace
    private ended?: number
    constructor(
        id: string,
        previous?: string,
        private origin = performance.now(),
    ) {
        this.data = { id, previous, phases: [], requests: [], samples: [], rejected: 0, evicted: 0, now: 0 }
    }
    transition(state: DeploymentState, now = performance.now()) {
        if (this.ended != null || state.id !== this.data.id) return
        const { phase, launch, pid } = state
        if (this.data.phases.at(-1)?.phase !== phase) this.data.phases.push({ phase, at: now - this.origin })
        if (phase === 'Stopped' || phase === 'Failed') this.ended = now
        if (pid && !this.pid) this.since = now
        this.pid = pid
        if (launch) {
            this.data.estimate = [...launch.ramEstimate]
            this.data.context = launch.context
        }
    }
    reject() {
        if (this.ended == null) this.data.rejected++
    }
    record(m: Measurement) {
        if (m.deployment !== this.data.id || this.ended != null) return
        const rows = this.data.requests
        const index = rows.findIndex((r) => r.id === m.id)
        const relative = (n?: number) => (n == null ? undefined : n - this.origin)
        const row: Measurement = {
            deployment: m.deployment,
            id: m.id,
            phase: m.phase,
            kind: m.kind,
            queued: m.queued - this.origin,
            sent: relative(m.sent),
            first: relative(m.first),
            last: relative(m.last),
            ended: relative(m.ended),
            inputTokens: m.inputTokens,
            outputTokens: m.outputTokens,
            planned: m.planned,
            omitted: m.omitted,
            cacheRequested: m.cacheRequested,
            cached: m.cached,
            maxTokens: m.maxTokens,
            promptMs: m.promptMs,
            decodeMs: m.decodeMs,
            decoded: m.decoded,
            finish: ['length', 'stop', 'content_filter'].includes(m.finish ?? '') ? m.finish : undefined,
        }
        if (index !== -1) rows[index] = row
        else {
            if (rows.length >= 128) {
                const old = rows.findIndex((r) => r.ended != null)
                if (old < 0) return
                rows.splice(old, 1)
                this.data.evicted++
            }
            rows.push(row)
        }
    }
    sample(sample: MachineEvent, started: number, now = performance.now()) {
        if (!this.pid || started < this.since || this.ended != null) return
        const points = this.data.samples,
            at = (started + now) / 2 - this.origin
        const last = points.at(-1)
        if (last && at <= last.at) return
        const match = sample?.processes.find(
            (p) => p.pid === this.pid && (p.parent == null || p.parent === process.pid),
        )
        // Only pin a previously unseen process when the parent confirms ownership.
        if (match && !this.identity && match.parent === process.pid) this.identity = match.key
        const p = match && match.key === this.identity ? match : undefined
        const gap =
            !p ||
            !last ||
            !sample ||
            sample.gap ||
            !!sample.dropped ||
            at - last.at > sample.period * 1.65 ||
            !sample.processWindow
        points.push({
            at,
            gap,
            cpu: gap ? null : (p?.cpu ?? null),
            window: gap ? null : (sample?.processWindow ?? null),
            rss: p?.resident ?? null,
            footprint: p?.footprint ?? null,
            threads: p?.threads ?? null,
            source: sample?.source ?? 'Unavailable',
        })
        while (points.length > 300 || at - points[0].at > 300000) points.shift()
    }
    snapshot(): Trace {
        return structuredClone({ ...this.data, now: (this.ended ?? performance.now()) - this.origin })
    }
}
