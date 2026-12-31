import { randomUUID } from 'node:crypto'
import { project, type Snapshot } from '../../observability/metrics.js'
import type { MachineEvent } from '../../core/machine.js'
import { collect } from './counters.js'

// One sampler per window. The renderer can only opt in or out. Cancellation
// invalidates outstanding reads, including late completions after resubscribe.
export class Sampling {
    private timer?: NodeJS.Timeout
    private request?: AbortController
    private previous?: Snapshot
    private next = 0
    private id = randomUUID()
    constructor(
        private send: (s: MachineEvent) => void,
        private read = collect,
    ) {}
    subscribe(enabled: unknown) {
        if (typeof enabled !== 'boolean') return
        if (!enabled) {
            this.stop()
            return
        }
        if (this.timer) return
        this.timer = setInterval(() => this.tick(), 1000)
        void this.tick()
    }
    private async tick() {
        if (this.request || performance.now() < this.next) return
        const request = (this.request = new AbortController())
        this.next = performance.now() + 900
        try {
            const snapshot = await this.read(request.signal)
            if (request.signal.aborted) return
            this.send(project(this.id, snapshot, this.previous))
            this.previous = snapshot
        } catch {
            if (!request.signal.aborted) {
                this.previous = undefined
                this.send(null)
            }
        } finally {
            this.request = undefined
        }
    }
    stop() {
        if (this.timer) clearInterval(this.timer)
        this.timer = undefined
        this.request?.abort()
        this.previous = undefined
    }
}
