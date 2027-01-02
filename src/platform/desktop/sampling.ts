import { randomUUID } from 'node:crypto'
import { project, type Snapshot } from '../../observability/metrics.js'
import { isPeriod, type Period, type MachineEvent } from '../../core/machine.js'
import { collect } from './counters.js'
import { CounterSession } from './session.js'

export class Sampling {
    private timer?: NodeJS.Timeout
    private request?: AbortController
    private previous?: Snapshot
    private period?: Period
    private session?: CounterSession
    private dropped = 0
    private next = 0
    private id = randomUUID()
    constructor(
        private send: (s: MachineEvent, started: number) => void,
        private read: typeof collect = collect,
        private ready = () => true,
    ) {}
    subscribe(period: unknown) {
        if (period === false) return this.stop()
        if (!isPeriod(period) || period === this.period) return
        this.stop()
        this.period = period
        this.session = new CounterSession()
        this.timer = setInterval(() => this.tick(), period)
        void this.tick()
    }
    private async tick() {
        const period = this.period
        if (!period) return
        if (this.request || !this.ready()) {
            this.dropped++
            return
        }
        if (performance.now() < this.next) return
        const request = (this.request = new AbortController())
        const started = performance.now()
        this.next = started + 800
        const skipped = this.dropped
        this.dropped = 0
        try {
            const snapshot = await this.read(request.signal, this.session)
            if (request.signal.aborted) return
            this.send(project(this.id, snapshot, this.previous, period, skipped), started)
            this.previous = snapshot
        } catch {
            if (!request.signal.aborted) {
                this.previous = undefined
                this.send(null, started)
            }
        } finally {
            this.request = undefined
        }
    }
    stop() {
        if (this.timer) clearInterval(this.timer)
        this.timer = undefined
        this.request?.abort()
        this.session?.stop()
        this.session = undefined
        this.period = undefined
        this.previous = undefined
        this.dropped = 0
    }
}
