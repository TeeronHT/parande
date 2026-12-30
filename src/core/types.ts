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
export interface Bridge extends Files {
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
    if (!name || name === '.' || name === '..' || /[\\/\0-\x1f:*?"<>|]/.test(name) || /[. ]$/.test(name))
        throw Error('Invalid name.')
    return name
}
