export type Tensor = { name: string; dimensions: number[]; type: string; bytes: number }
export type ModelInfo = {
    version: number
    name?: string
    architecture: string
    revision?: string
    context?: number
    blocks?: number
    embedding?: number
    heads?: number
    kvHeads?: number
    parameters: number
    weightBytes: number
    types: Record<string, number>
    tensors: Tensor[]
}
export type RuntimeInfo = {
    version: string
    devices: string[]
    context: boolean
    parallel: boolean
    offload: boolean
    privateLaunch?: boolean
    noCache?: boolean
    noAgent?: boolean
    noProxy?: boolean
    server: boolean
}
export type Registration = {
    id: string
    file: string
    bytes: number
    digest: string
    state: 'current' | 'changed' | 'missing' | 'unavailable'
}
export type Catalog = {
    models: Registration[]
    runtimes?: (Registration & { info: RuntimeInfo })[]
    runtime?: Registration & { info: RuntimeInfo }
    ram: number
    cores: number
    arch: string
    platform: string
}
export type CatalogAction =
    | 'list'
    | 'add'
    | 'inspect'
    | 'rescan'
    | 'locate'
    | 'forget'
    | 'runtime'
    | 'homebrew'
    | 'useRuntime'
    | 'removeRuntime'
    | 'clear'
export type CatalogResult = { catalog: Catalog; id?: string; info?: ModelInfo }
export type ModelProgress = {
    stage: 'Reading metadata' | 'Hashing model' | 'Checking runtime' | 'Probing runtime'
    percent: number
}
export class ModelError extends Error {}
