// Only explicitly projected fields cross the desktop bridge.
export const processLimit = 4096
export type Reading = number | null
export type Period = 1000 | 2000 | 5000
export function isPeriod(value: unknown): value is Period {
    return value === 1000 || value === 2000 || value === 5000
}
export type ProcessRow = {
    key: string
    pid: number
    name: string
    cpu: Reading
    resident: Reading
    footprint: Reading
    started: Reading
    cpuMs: Reading
    threads: Reading
    parent: number | null
}
export type Core = { user: Reading; system: Reading; idle: Reading; busy: Reading }
export type Memory = {
    available: Reading
    cache: Reading
    wired: Reading
    compressed: Reading
    swapUsed: Reading
    swapTotal: Reading
    swapIn: Reading
    swapOut: Reading
    pressure: 'Normal' | 'Warning' | 'Critical' | null
    stalled: Reading
    groupCurrent: Reading
    groupLimit: Reading
    groupCPU: Reading
}
export type Volume = { name: string; total: number; available: number }
export type Accelerator = { name: string; unified: boolean | null; busy: Reading; used: Reading; total: Reading }
export type Device = {
    name: string
    kind: 'Disk' | 'Loopback' | 'Virtual' | 'Physical' | 'Interface'
    read: Reading
    write: Reading
    reads: Reading
    writes: Reading
    readLatency: Reading
    writeLatency: Reading
    errors: Reading
    drops: Reading
}
export type MachineSample = {
    id: string
    os: string
    arch: string
    cores: number
    time: number
    cpu: Reading
    total: number
    free: Reading
    used: Reading
    processes: ProcessRow[]
    coverage: 'complete' | 'partial' | 'unavailable'
    source: 'macOS native' | 'ps' | 'procfs' | 'Windows' | 'Unavailable'
    period: Period
    gap: boolean
    dropped: number
    duration: number
    processWindow: Reading
    elapsed: Reading
    perCore: Core[]
    shares: Core
    memory: Memory
    volumes: Volume[]
    devices: Device[]
    accelerators: Accelerator[]
}
export type MachineEvent = MachineSample | null
