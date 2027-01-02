export type Entry = { id: string; name: string; folder: boolean; parent?: string; path: string }
export type Source = { text: string; version: string }
export interface Files {
    pick(folder: boolean): Promise<Entry[]>
    list(id: string): Promise<Entry[]>
    read(id: string): Promise<Source>
    write(id: string, text: string, version: string): Promise<string>
    create(parent: string, name: string, folder: boolean): Promise<Entry>
    saveAs(name: string, text: string): Promise<Entry | undefined>
}
export type Change = {
    kind: 'rename' | 'move' | 'duplicate' | 'trash'
    id: string
    name?: string
    destination?: string
}
export type Changed = { updates: Entry[]; removed: string[]; created?: Entry }
export interface Bridge extends Files {
    inferenceMetrics(id: string): Promise<import('../observability/inference.js').Trace | null>
    inference(command: import('./inference.js').Command): Promise<import('./inference.js').Reply>
    deployment(
        action: 'state' | 'start' | 'stop' | 'restart',
        id?: string,
        input?: import('./deployment.js').Settings,
        runtimeId?: string,
    ): Promise<import('./deployment.js').DeploymentState>
    onDeployment(fn: (state: import('./deployment.js').DeploymentState) => void): void
    models(
        action: import('./models.js').CatalogAction,
        id?: string,
    ): Promise<import('./models.js').CatalogResult | { error: string }>
    cancelModels(): void
    onModelProgress(fn: (event: import('./models.js').ModelProgress) => void): void
    observeMachine(period: false | 1000 | 2000 | 5000): void
    onMachine(fn: (sample: import('./machine.js').MachineEvent) => void): void
    change(request: Change): Promise<Changed>
    recent(action: 'add' | 'list' | 'clear', id?: string): Promise<Entry[]>
    onOpen(fn: (entries: Entry[], errors: string[]) => void): void
    monitor(ids: string[]): void
    onDisk(fn: (ids: string[]) => void): void
    start(id: string | undefined, cols: number, rows: number): Promise<{ id: string; shell: string }>
    input(id: string, data: string): void
    resize(id: string, cols: number, rows: number): void
    stop(id: string): void
    onOutput(fn: (id: string, text: string, exit?: number) => void): void
    remember(roots: string[], tabs: string[], active?: string): Promise<void>
    restore(): Promise<{ roots: Entry[]; tabs: Entry[]; active?: string }>
    onClose(fn: () => void): void
    approveClose(): void
}
declare global {
    interface Window {
        parande?: Bridge
    }
}
export const limit = 8 * 1024 * 1024
export function checkText(text: string) {
    if (
        typeof text !== 'string' ||
        text.includes('\0') ||
        /[\uD800-\uDFFF]/u.test(text) ||
        new TextEncoder().encode(text).length > limit
    )
        throw Error('Expected valid UTF-8 text up to 8 MiB.')
}
export function decode(bytes: Uint8Array) {
    if (bytes.length > limit) throw Error('File exceeds 8 MiB.')
    const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
    checkText(text)
    return text
}
export function filename(name: string) {
    if (
        typeof name !== 'string' ||
        !name ||
        /^\.git$/i.test(name) ||
        /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(name) ||
        name === '.' ||
        name === '..' ||
        /[\\/\0-\x1f:*?"<>|]/.test(name) ||
        /[. ]$/.test(name)
    )
        throw Error('Invalid name.')
    return name
}
