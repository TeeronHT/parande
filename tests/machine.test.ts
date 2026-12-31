import test from 'node:test'
import assert from 'node:assert/strict'
import { setTimeout as wait } from 'node:timers/promises'
import { History, project, sharedRows, type Snapshot } from '../src/observability/metrics.js'
import { macTable, collect, linuxRow } from '../src/platform/desktop/counters.js'
import { Sampling } from '../src/platform/desktop/sampling.js'

const first: Snapshot = {
    time: 1000,
    monotonic: 1000,
    os: 'test',
    arch: 'arm64',
    cores: 4,
    busy: 200,
    ticks: 400,
    total: 2000,
    free: 400,
    rows: [{ pid: 12, owner: 100, start: '1', name: 'editor', ms: 200, resident: 64 }],
    coverage: 'complete',
}
const next: Snapshot = {
    ...first,
    time: 2000,
    monotonic: 2000,
    busy: 300,
    ticks: 800,
    rows: [{ ...first.rows[0], ms: 1700 }],
}

test('Machine CPU uses all cores and process CPU uses one. Gaps, resets and PID reuse drop invalid rates', () => {
    const sample = project('host', next, first)
    assert.equal(sample.cpu, 25)
    assert.equal(sample.used, 1600)
    assert.equal(sample.processes[0].cpu, 150)
    for (const s of [
        { ...next, time: 7000 },
        { ...next, monotonic: 7000 },
        { ...next, cores: 8 },
    ]) {
        assert.equal(project('host', s, first).cpu, null)
        assert.equal(project('host', s, first).processes[0].cpu, null)
    }
    assert.equal(project('host', first).cpu, null)
    assert.equal(project('host', { ...next, busy: 10 }, first).cpu, null)
    const reused = project('host', { ...next, rows: [{ ...next.rows[0], start: '2' }] }, first)
    assert.notEqual(reused.processes[0].key, sample.processes[0].key)
    assert.equal(reused.processes[0].cpu, null)
})
test('Personal allowlist drops secrets and shared rows exclude other accounts and unknown owners', () => {
    const mine = {
        ...first.rows[0],
        args: 'SECRET argument',
        env: 'SECRET value',
        path: '/SECRET/file',
        username: 'SECRET',
    }
    const output = JSON.stringify(project('host', { ...first, rows: [mine] }))
    assert.doesNotMatch(output, /SECRET|owner|args|username|env/)
    const rows = [mine, { ...mine, name: 'private', owner: 200 }, { ...mine, name: 'unknown', owner: null }]
    assert.deepEqual(sharedRows(rows, 100), [{ pid: 12, name: 'editor', resident: 64 }])
    assert.deepEqual(sharedRows(rows, -1), [])
})
test('Mac ps C-locale fixtures, Linux parentheses and inaccessible counters', () => {
    const table = macTable(
        '  17 501 Wed Dec  9 14:30:12 2026   2:01.40   1200 Parande Helper (GPU)\n  75 0 Wed Dec  9 14:30:12 2026 - - launchd\n',
    )
    assert.equal(table.coverage, 'complete')
    assert.equal(table.rows[0].ms, 121400)
    assert.equal(table.rows[0].resident, 1228800)
    assert.equal(table.rows[0].name, 'Parande Helper (GPU)')
    assert.equal(table.rows[1].resident, null)
    assert.equal(macTable('unexpected output').coverage, 'unavailable')
    const row = linuxRow(
        '21 (a) b) R 2 1 1 0 -1 4194304 267 0 0 0 30 10 0 0 20 0 1 0 277177 3371008 160',
        100,
        4096,
        10,
    )
    assert.deepEqual(row, {
        pid: 21,
        start: '277177',
        name: 'a) b',
        ms: 400,
        resident: 655360,
        owner: 10,
        parent: 2,
        threads: 1,
    })
})
test('History is bounded by count and elapsed time, and resets on clock reversal', () => {
    const h = new History()
    for (let i = 0; i < 1000; i++) h.add({ time: i * 500, cpu: 1, memory: 1 })
    assert.equal(h.points.length, 300)
    h.add({ time: 850000, cpu: 1, memory: 1 })
    assert.equal(h.points.length, 1)
    h.add({ time: 1, cpu: null, memory: 0 })
    assert.equal(h.points.length, 1)
})
test('Subscription validates input, coalesces requests and discards an aborted read', async (t) => {
    let reads = 0,
        sent = 0,
        aborted = false
    const sampler = new Sampling(
        () => sent++,
        async (signal) => {
            reads++
            await wait(10)
            aborted = signal.aborted
            return first
        },
    )
    t.after(() => sampler.stop())
    for (const arg of ['true', 1, null, { command: 'ps' }, ['/']]) sampler.subscribe(arg)
    assert.equal(reads, 0)
    sampler.subscribe(1000)
    sampler.subscribe(1000)
    sampler.stop()
    await wait(40)
    assert.ok(aborted)
    assert.equal(reads, 1)
    assert.equal(sent, 0)
})
test('Live local collection identifies this process without exposing its command line', async () => {
    const snapshot = await collect(new AbortController().signal)
    assert.ok(snapshot.total > 0)
    if (['darwin', 'linux'].includes(process.platform)) {
        const me = snapshot.rows.find((r) => r.pid === process.pid)
        assert.ok(me, 'Missing test process in ' + snapshot.coverage + ' sample')
        assert.ok(me.resident! > 0)
        assert.doesNotMatch(me.name, /machine.test|--test/)
    }
})
test('A failed read emits a fixed unavailable state without error details', async (t) => {
    const samples: unknown[] = []
    const sampler = new Sampling(
        (s) => samples.push(s),
        async () => {
            throw Error('secret private path')
        },
    )
    t.after(() => sampler.stop())
    sampler.subscribe(1000)
    await wait(20)
    assert.deepEqual(samples, [null])
})

test('Slow collection stays single-flight and a stopped subscription releases its timer', async (t) => {
    let reads = 0,
        sent = 0
    const sampler = new Sampling(
        () => sent++,
        async () => {
            reads++
            await wait(1100)
            return first
        },
    )
    t.after(() => sampler.stop())
    sampler.subscribe(1000)
    await wait(1300)
    assert.equal(reads, 1)
    assert.equal(sent, 1)
    sampler.stop()
    await wait(1050)
    assert.equal(reads, 1)
})
