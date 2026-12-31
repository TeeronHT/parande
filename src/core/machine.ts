// Only these fields may cross the desktop bridge. CPU percentages use different
// denominators: all logical CPUs for the machine, one logical CPU for a process.
export type ProcessRow = {
    key: string
    pid: number
    name: string
    cpu: number | null
    resident: number | null
}
export type MachineSample = {
    id: string
    os: string
    arch: string
    cores: number
    time: number
    cpu: number | null
    total: number
    used: number
    processes: ProcessRow[]
    coverage: 'complete' | 'partial' | 'unavailable'
}
export type MachineEvent = MachineSample | null
