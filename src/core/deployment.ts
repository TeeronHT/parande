import { ModelError, type ModelInfo } from './models.js'
export type Settings = {
    context: number
    slots: number
    threads: number
    layers: number
    batch: number
    idle: number
}
export type DeploymentState = {
    phase: 'Stopped' | 'Validating' | 'Starting' | 'Loading' | 'Ready' | 'Stopping' | 'Failed'
    id?: string
    replaces?: string
    file?: string
    started?: number
    detail: string
    pid?: number
    launch?: Settings & {
        modelId?: string
        runtimeId?: string
        total: number
        version: string
        modelDigest: string
        runtimeDigest: string
        modelName: string
        ramEstimate: [number, number]
        cacheKnown: boolean
    }
    running?: number
    waiting?: number
}
export const limits = {
    context: [256, 131072],
    slots: [1, 8],
    threads: [1, 256],
    layers: [0, 1024],
    batch: [1, 2048],
    idle: [1, 120],
} as const
export function plan(input: unknown, m: ModelInfo, cores: number, ram: number) {
    if (!input || typeof input !== 'object' || Array.isArray(input) || Object.keys(input).length !== 6)
        throw new ModelError('Invalid launch settings.')
    const s = input as Settings
    for (const key of Object.keys(limits) as (keyof Settings)[]) {
        const [lo, hi] = limits[key]
        if (!Object.hasOwn(s, key) || !Number.isSafeInteger(s[key]) || s[key] < lo || s[key] > hi)
            throw new ModelError('Invalid ' + key + ' setting.')
    }
    const total = s.context * s.slots
    if (
        total > 131072 ||
        s.context > (m.context ?? 131072) ||
        s.threads > cores ||
        s.batch > total ||
        s.layers > (m.blocks ?? 0)
    )
        throw new ModelError('Settings exceed model or machine limits.')
    const kv =
        m.blocks && m.embedding && m.heads && m.kvHeads
            ? Math.ceil((4 * total * m.blocks * m.embedding * m.kvHeads) / m.heads)
            : undefined
    if (kv !== undefined && !Number.isSafeInteger(kv)) throw new ModelError('Invalid cache dimensions.')
    const base = m.weightBytes + (kv ?? 0)
    const low = base + 256 * 2 ** 20,
        high = base + 1024 ** 3 + Math.ceil(base * 0.15)
    if (!s.layers && m.weightBytes > ram) throw new ModelError('Weights exceed physical RAM for CPU placement.')
    return Object.freeze({
        ...s,
        total,
        kv,
        low,
        high,
        overhead: [low - base, high - base],
        risk: !kv || high > ram * 0.8 || s.layers > 0,
    })
}

export function combined(
    p: ReturnType<typeof plan>,
    others: NonNullable<DeploymentState['launch']>[],
    ram: number,
    cores: number,
) {
    const low = others.reduce((a, b) => a + b.ramEstimate[0], p.low)
    const high = others.reduce((a, b) => a + b.ramEstimate[1], p.high)
    const threads = others.reduce((a, b) => a + b.threads, p.threads)
    const unknown = !p.kv || others.some((d) => !d.cacheKnown)
    if (others.length && low > ram)
        throw new ModelError('Combined low estimate exceeds physical memory. Stop a deployment first.')
    return {
        low,
        high,
        threads,
        unknown,
        risk: p.risk || unknown || high > ram * 0.8 || threads > cores || others.some((d) => d.layers > 0),
    }
}
