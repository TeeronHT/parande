import test from 'node:test'
import assert from 'node:assert/strict'
import { project, type Snapshot } from '../src/observability/metrics.js'
import { macFrame } from '../src/platform/desktop/mac.js'
import { disks, interfaces, memoryInfo } from '../src/platform/desktop/linux.js'
import { collect } from '../src/platform/desktop/counters.js'
import { existsSync } from 'node:fs'
import { CounterSession } from '../src/platform/desktop/session.js'

const frame = {
    v: 1,
    ioAt: 1,
    processAt: 1,
    process: {
        partial: false,
        rows: [
            [42, 1700000000123456, '/secret/helper', 12, 4, 100, 250, 311],
            [12, 10000, 'parent', 1, null, null, null, null],
        ],
    },
    memory: { wired: 123, pressure: 2, swapIn: 100 },
    disks: [['123', 512, 0, 2, 0, 1000000, 0]],
    network: [[1, 'lo0', true, 100, 200, 3, 4, 0, 1]],
    volumes: [['disk1s1', 100, 50]],
    gpu: [['Test GPU', true]],
    secret: 'secret',
}
function snapshot(time: number): Snapshot {
    return {
        time,
        monotonic: time,
        os: 'test',
        arch: 'test',
        cores: 2,
        total: 1024,
        free: 512,
        busy: 0,
        ticks: 0,
        times: [
            { user: time, system: 0, idle: time },
            { user: 0, system: time, idle: 3 * time },
        ],
        ...macFrame(JSON.stringify(frame)),
        ioAt: time,
        processAt: time,
    }
}
test('Native frame keeps RSS and footprint independent, preserves microsecond identity and rejects malformed payloads', () => {
    const s = project('a', snapshot(1))
    assert.equal(s.processes[0].resident, 250)
    assert.equal(s.processes[0].footprint, 311)
    assert.equal(s.processes[1].footprint, null)
    assert.equal(s.processes[0].parent, 12)
    assert.equal(s.processes[1].parent, null)
    assert.match(s.processes[0].key, /1700000000123456$/)
    assert.doesNotMatch(JSON.stringify(s), /secret/)
    assert.equal(s.memory.pressure, 'Warning')
    assert.equal(s.volumes[0].available, 50)
    assert.equal(s.accelerators[0].unified, true)
    assert.equal(s.accelerators[0].used, null)
    for (const input of [
        { v: 2 },
        { network: [[1]] },
        { volumes: [['/path', 1, 1]] },
        { gpu: [['bad', 1]] },
        { process: { partial: false, rows: Array(4097).fill(frame.process.rows[0]) } },
    ])
        assert.throws(() => macFrame(JSON.stringify({ ...frame, ...input })))
})
test('macOS loopback flags accept legacy integer and native boolean encodings without dropping the snapshot', () => {
    for (const [off, on] of [
        [0, 1],
        [false, true],
    ]) {
        const s = macFrame(
            JSON.stringify({
                ...frame,
                network: [
                    [1, 'en0', off, 0, 0, 0, 0, 0, 0],
                    [2, 'lo0', on, 3, 2, 1, 1, 0, 0],
                ],
            }),
        )
        assert.equal(s.source, 'macOS native')
        assert.deepEqual(
            s.devices?.map((d) => d.kind),
            ['Interface', 'Loopback', 'Disk'],
        )
        assert.equal(s.rows[0].footprint, 311)
        assert.equal(s.memory?.wired, 123)
    }
})
test('macOS rejects non-flags with a fixed private diagnostic', () => {
    for (const flag of ['0', 'private name', null, 2, -1, {}, []]) {
        assert.throws(
            () => macFrame(JSON.stringify({ ...frame, network: [[1, 'private name', flag, 0, 0, 0, 0, 0, 0]] })),
            { message: 'Invalid macOS frame (network)' },
        )
    }
    assert.throws(() => macFrame('private invalid JSON'), { message: 'Invalid macOS frame (JSON)' })
})
test('Cadence, weighted CPU, process scan midpoint, counter resets and device replacement', () => {
    const a = snapshot(1000),
        b = snapshot(6000)
    a.processAt = 1050
    b.processAt = 6150
    b.rows[0].ms = 5200
    b.devices![1].read = 5632
    b.devices![1].readMs = 9
    b.devices![1].reads = 6
    b.devices![0].read = 50
    b.memory!.swapIn = 110
    const s = project('host', b, a, 5000)
    assert.equal(s.cpu, 100 / 3)
    assert.deepEqual(
        s.perCore.map((d) => d.busy),
        [50, 25],
    )
    assert.equal(s.processes[0].cpu, 100)
    assert.equal(s.devices[1].read, 1024)
    assert.equal(s.devices[1].readLatency, 2)
    assert.equal(s.devices[0].read, null)
    assert.equal(s.memory.swapIn, 2)
    assert.equal(project('host', b, a, 2000).devices[1].read, null)
    assert.equal(project('host', b, a, 5000, 1).cpu, null)
    a.devices![1].identity = 'changed'
    a.times![1].idle = 50000
    a.source = 'ps'
    const reset = project('host', b, a, 5000)
    assert.equal(reset.cpu, null)
    assert.equal(reset.devices[1].read, null)
    assert.equal(reset.processes[0].cpu, null)
    assert.equal(project('h', { ...b, free: 2048 }).used, null)
})
test('Linux units, disk partitions, loopback, missing PSI and swap pages', () => {
    const n = interfaces(' lo: 1 2 3 4 0 0 0 0 8 9 10 11 0 0 0 0')
    assert.equal(n[0].kind, 'Loopback')
    assert.equal(n[0].drops, 15)
    const io = disks('8 0 sda 1 0 4 50 2 0 8 15 0 1 0\n8 1 sda1 1 0 4 50 2 0 8 15 0 1 0')
    assert.equal(io.length, 1)
    assert.equal(io[0].write, 4096)
    const m = memoryInfo('SwapTotal: 500 kB\nSwapFree:  123 kB', 'pswpin 20\npswpout 4', '', 4096)
    assert.equal(m.swapOut, 16384)
    assert.equal(m.swapUsed, 377 * 1024)
    assert.equal(m.stalled, null)
    assert.equal(memoryInfo('', '', 'some avg10=2.30 avg60=0', 0).stalled, 2.3)
})
test(
    'Native integration on macOS with compiled helper',
    { skip: process.platform !== 'darwin' || !existsSync('build/src/platform/desktop/monitor') },
    async (t) => {
        const session = new CounterSession()
        t.after(() => session.stop())
        const signal = new AbortController().signal
        const first = await collect(signal, session)
        assert.equal(first.source, 'macOS native', session.failure)
        const pid = session.pid
        assert.ok(pid)
        const s = await collect(signal, session)
        assert.equal(s.source, 'macOS native', session.failure)
        assert.equal(session.pid, pid)
        const me = s.rows.find((r) => r.pid === process.pid)
        assert.ok(me?.footprint && me.threads && me.resident)
        assert.ok(s.memory?.wired)
    },
)

import { Timeline } from '../src/observability/timeline.js'
test('Only selected history persists. No false exit on gaps, failed or partial scans, or changed providers', () => {
    const t = new Timeline()
    const a = project('host', snapshot(1000))
    t.push(a)
    t.select(a.processes[0])
    assert.ok(!('processes' in t.frames[0]))
    assert.equal(t.frames[0].selected?.pid, 42)
    t.push({ ...a, time: 2000, gap: false, coverage: 'partial', processes: [] })
    t.push({ ...a, time: 3000, gap: false })
    t.fail(3200)
    t.push({ ...a, time: 4000, gap: false, processes: [] })
    t.push({ ...a, time: 5000, gap: true })
    t.push({ ...a, time: 6000, gap: false, source: 'ps', processes: [] })
    t.push({ ...a, time: 7000, gap: false })
    assert.ok(!t.events.some((e) => e.pid))
    t.push({ ...a, time: 8000, gap: false, processes: a.processes.slice(1) })
    assert.equal(t.events[0].label, 'Observed exit')
    assert.equal(t.events[0].pid, 42)
    t.select(a.processes[1])
    assert.ok(!t.frames[0].selected)
    for (let i = 0; i < 350; i++)
        t.push({ ...a, time: 9000 + i * 1000, gap: false, processes: i % 2 ? a.processes : [] })
    assert.equal(t.frames.length, 300)
    assert.equal(t.events.length, 256)
    t.clear()
    assert.deepEqual([t.frames, t.events], [[], []])
})
