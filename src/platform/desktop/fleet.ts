import { RunTrace } from './traces.js'
import type { MachineEvent } from '../../core/machine.js'
import type { Command, Reply } from '../../core/inference.js'
import { ModelError } from '../../core/models.js'
import type { DeploymentState } from '../../core/deployment.js'
import { Deployment } from './deployment.js'
import type { Models } from './models.js'

// Serialize startup through readiness so two approvals cannot spend the same memory budget.
export class Fleet {
    private workers = new Map<string, Deployment>()
    private records = new Map<string, DeploymentState>()
    private traces = new Map<string, RunTrace>()
    private restarting?: { id: string }
    get tracking() {
        return [...this.workers.values()].some((w) => !!w.state.pid)
    }
    sample(sample: MachineEvent, started: number) {
        for (const id of this.workers.keys()) this.traces.get(id)?.sample(sample, started)
    }
    metrics(id: string) {
        return this.traces.get(id)?.snapshot() ?? null
    }
    constructor(
        private models: Models,
        private approve: (detail: string, risk: boolean) => Promise<boolean>,
        private publish: (state: DeploymentState) => void,
        private check?: ConstructorParameters<typeof Deployment>[3],
    ) {}
    get active() {
        return this.workers.size > 0
    }
    get state(): DeploymentState {
        return [...this.workers.values()].at(-1)?.state ?? { phase: 'Stopped', detail: '' }
    }
    get description() {
        return [...this.workers.values()].map((d) => d.state.file || 'Local model').join('\n')
    }
    command(c: Command): Reply {
        const result = this.workers.get(c?.deployment)?.command(c) ?? { error: 'Deployment is unavailable.' }
        if (c?.action === 'send' && 'error' in result) this.traces.get(c.deployment)?.reject()
        return result
    }
    start(id: string, input: unknown, runtime?: string): DeploymentState {
        if (this.restarting) return { phase: 'Failed', detail: 'Restart in progress.' }
        return this.launch(id, input, runtime)
    }
    async restart(id: string): Promise<DeploymentState> {
        const previous = this.records.get(id)
        const plan = previous?.launch
        const fail = (detail: string): DeploymentState => ({ phase: 'Failed', detail })
        if (!previous || !plan) return fail('Select a previous launch.')
        if (this.restarting || [...this.workers.values()].some((w) => w.state.phase !== 'Ready'))
            return fail('Wait for the current transition to finish.')
        if (!this.workers.has(id) && this.workers.size >= 4) return fail('Stop a deployment first.')
        if (this.models.mutating) return fail('Wait for registration to finish.')
        const operation = (this.restarting = { id })
        try {
            const resolved = await this.models.resolveRestart(plan)
            if (this.restarting !== operation) return fail('Restart cancelled.')
            if (this.models.mutating) return fail('Wait for registration to finish.')
            const worker = this.workers.get(id)
            await worker?.stop()
            if (worker?.state.phase === 'Failed') return fail(worker.state.detail)
            if (this.restarting !== operation) return fail('Restart cancelled.')
            const { context, slots, batch, layers, idle, threads } = plan
            return this.launch(
                resolved.model,
                { context, slots, batch, layers, idle, threads },
                resolved.runtime,
                previous,
            )
        } catch (error) {
            return fail(error instanceof ModelError ? error.message : 'Unable to verify the previous launch.')
        } finally {
            if (this.restarting === operation) this.restarting = undefined
        }
    }
    private launch(id: string, input: unknown, runtime?: string, previous?: DeploymentState) {
        const fail = (detail: string): DeploymentState => ({ phase: 'Failed', detail })
        if (
            typeof id !== 'string' ||
            id.length !== 36 ||
            (runtime !== undefined && (typeof runtime !== 'string' || runtime.length !== 36))
        )
            return fail('Invalid launch identifiers.')
        if (this.workers.size >= 4) return fail('Stop a deployment first. Four local deployments are supported.')
        const others = [...this.workers.values()]
        if (others.some((d) => d.state.phase !== 'Ready'))
            return fail('Wait for the current transition to finish.')
        const worker = new Deployment(
            this.models,
            this.approve,
            (state) => {
                if (state.id) {
                    if (previous?.id) this.records.delete(previous.id)
                    this.records.set(state.id, state)
                    if (!this.traces.has(state.id))
                        this.traces.set(state.id, new RunTrace(state.id, state.replaces))
                    this.traces.get(state.id)!.transition(state)
                    if (this.traces.size > 24) {
                        const old = [...this.traces.keys()].find((k) => !this.records.has(k))
                        if (old) this.traces.delete(old)
                    }
                    if (state.phase === 'Stopped' || state.phase === 'Failed') this.workers.delete(state.id)
                    else this.workers.set(state.id, worker)
                    if (this.records.size > 12) {
                        const oldest = [...this.records.keys()].find((k) => !this.workers.has(k))
                        if (oldest) this.records.delete(oldest)
                    }
                }
                this.publish(state)
            },
            this.check,
            undefined,
            undefined,
            undefined,
            previous,
            (event) => this.traces.get(event.deployment)?.record(event),
        )
        worker.start(
            id,
            input,
            runtime,
            others.map((d) => d.state.launch!),
        )
        return worker.state
    }
    async stop(id?: string) {
        if (!id || this.restarting?.id === id) this.restarting = undefined
        if (id !== undefined) {
            await this.workers.get(id)?.stop()
            return
        }
        await Promise.all([...this.workers.values()].map((d) => d.stop()))
    }
}
