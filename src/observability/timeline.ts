import type { MachineSample, ProcessRow } from '../core/machine.js'

export type Frame = Omit<MachineSample, 'processes'> & { selected?: ProcessRow }
export type Observation = { time: number; label: string; pid?: number; name?: string; key?: string }

export class Timeline {
    frames: Frame[] = []
    events: Observation[] = []
    private last?: MachineSample
    private key?: string
    private failed = false

    private log(time: number, label: string, row?: ProcessRow) {
        this.events.unshift({ time, label, pid: row?.pid, name: row?.name, key: row?.key })
        if (this.events.length > 256) this.events.length = 256
    }
    fail(time: number) {
        if (!this.failed) this.log(time, 'Collection failed')
        this.failed = true
        this.last = undefined
        this.expire(time)
    }
    private expire(now: number) {
        while (this.frames.length > 300 || this.frames[0]?.time <= now - 300000) this.frames.shift()
        while (this.events.length && this.events.at(-1)!.time <= now - 300000) this.events.pop()
    }
    select(row?: ProcessRow) {
        if (this.key === row?.key) return
        this.key = row?.key
        for (const frame of this.frames) delete frame.selected
        if (this.frames.length) this.frames.at(-1)!.selected = row
    }
    push(s: MachineSample) {
        if (this.frames.length && this.frames.at(-1)!.time >= s.time) {
            this.frames = []
            this.events = []
            this.last = undefined
        }
        const prev = this.last
        const { processes, ...frame } = s
        const gap = s.gap || this.failed
        if (this.failed) this.log(s.time, 'Collection resumed')
        if (s.dropped) this.log(s.time, s.dropped + ' skipped polls')
        else if (s.gap && prev) this.log(s.time, 'New sampling interval')
        if (prev && prev.source !== s.source) this.log(s.time, 'Process source changed · ' + s.source)
        if (s.coverage !== prev?.coverage && (prev || s.coverage !== 'complete'))
            this.log(s.time, 'Process list · ' + s.coverage)
        if (!gap && prev?.coverage === 'complete' && s.coverage === 'complete' && prev.source === s.source) {
            const before = new Set(prev.processes.map((r) => r.key))
            const after = new Set(processes.map((r) => r.key))
            for (const row of prev.processes) if (!after.has(row.key)) this.log(s.time, 'Observed exit', row)
            for (const row of processes) if (!before.has(row.key)) this.log(s.time, 'First seen', row)
        }
        this.frames.push({ ...frame, gap, selected: processes.find((r) => r.key === this.key) })
        this.expire(s.time)
        this.failed = false
        this.last = s
    }
    clear() {
        this.frames = []
        this.events = []
        this.key = undefined
        this.last = undefined
        this.failed = false
    }
}
