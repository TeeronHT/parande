import type { Command, Reply } from '../../core/inference.js'
import type { DeploymentState } from '../../core/deployment.js'
import { Deployment } from './deployment.js'
import type { Models } from './models.js'

// Serialize startup through readiness so two approvals cannot spend the same memory budget.
export class Fleet {
    private workers = new Map<string, Deployment>()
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
        return this.workers.get(c?.deployment)?.command(c) ?? { error: 'Deployment is unavailable.' }
    }
    start(id: string, input: unknown, runtime?: string): DeploymentState {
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
                    if (state.phase === 'Stopped' || state.phase === 'Failed') this.workers.delete(state.id)
                    else this.workers.set(state.id, worker)
                }
                this.publish(state)
            },
            this.check,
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
        if (id !== undefined) {
            await this.workers.get(id)?.stop()
            return
        }
        await Promise.all([...this.workers.values()].map((d) => d.stop()))
    }
}
