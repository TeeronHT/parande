import test from 'node:test'
import assert from 'node:assert/strict'
import { setTimeout as wait } from 'node:timers/promises'
import { groupInfo } from '../src/platform/desktop/linux.js'
import { windowsFrame } from '../src/platform/desktop/windows.js'
import { CounterSession } from '../src/platform/desktop/session.js'
import { collect } from '../src/platform/desktop/counters.js'
import { Sampling } from '../src/platform/desktop/sampling.js'
import { project, type Snapshot } from '../src/observability/metrics.js'
import { processLimit } from '../src/core/machine.js'

const row = [98, '133444736000000001', 'C:\\secret\\Ñode', 1220, 1024, 10]
const frame = (rows: unknown[], partial = false) =>
    windowsFrame(JSON.stringify({ v: 1, processAt: 500, rows, partial, extra: 'secret' }))
test('Windows keeps exact process identity, working set and Unicode without leaking names of directories', () => {
    const a = frame([row, [42, '133444736000000002', '測試', null, 2048, 5]], true)
    assert.equal(a.coverage, 'partial')
    assert.equal(a.rows[0].name, 'Ñode')
    assert.equal(a.rows[1].name, '測試')
    assert.equal(a.rows[0].started, 1700000000000)
    assert.equal(a.rows[1].ms, null)
    assert.notEqual(a.rows[0].start, a.rows[1].start)
    assert.doesNotMatch(JSON.stringify(a), /secret/)
    for (const bad of [[row, row], [[1, '2', 'x', 0, 1, 2]], [[2, row[1], 'ok', -1, 0, 0]], Array(4097).fill(row)])
        assert.throws(() => frame(bad))
})
test('Linux group limits stay separate, unlabeled paths and traversal never select a counter', async () => {
    const data: Record<string, string> = {
        'cpu.max': '50000 100000',
        'memory.current': '1024',
        'memory.max': '2048',
    }
    const read = async (path: string) => {
        assert.ok(path.startsWith('/sys/fs/cgroup/private/'))
        return data[path.split('/').at(-1)!]
    }
    assert.deepEqual(await groupInfo('0::/private\n', read), {
        groupCurrent: 1024,
        groupLimit: 2048,
        groupCPU: 0.5,
    })
    data['cpu.max'] = 'max 10000'
    data['memory.max'] = 'max'
    assert.deepEqual(await groupInfo('0::/private', read), {
        groupCurrent: 1024,
        groupLimit: null,
        groupCPU: null,
    })
    for (const path of ['0::/../x', '3:cpu:/container', '0::/x/./bad'])
        assert.deepEqual(await groupInfo(path, async () => assert.fail()), {})
})
const fixture: Snapshot = {
    time: 1,
    monotonic: 1,
    os: 'test',
    arch: 'test',
    cores: 128,
    total: 1234,
    free: 1000,
    busy: 0,
    ticks: 0,
    ...frame([row]),
}
test('Bound the outgoing table independently of provider caps and omit parents outside the projection', () => {
    for (const n of [100, 1000, 4096, 4600]) {
        const rows = Array.from({ length: n }, (_, i) => ({ ...fixture.rows[0], pid: i + 1, parent: 4500 }))
        const snap = project('a', { ...fixture, rows })
        assert.equal(snap.processes.length, Math.min(n, processLimit))
        assert.equal(snap.coverage, n > processLimit ? 'partial' : 'complete')
        assert.equal(snap.processes[0].parent, null)
    }
})
test('Stopped helper cannot respawn. Mac uses ps if the helper is offline', async () => {
    const session = new CounterSession()
    session.stop()
    await assert.rejects(session.read(new AbortController().signal))
    if (process.platform === 'darwin') {
        const snapshot = await collect(new AbortController().signal, session)
        assert.equal(snapshot.source, 'ps')
        assert.ok(snapshot.rows.some((r) => r.pid === process.pid))
    }
    assert.equal(session.pid, undefined)
})
test('Changing cadence while busy never publishes a cancelled sample or overlaps reads', async (t) => {
    let running = 0,
        peak = 0
    const periods: number[] = []
    const sampler = new Sampling(
        (sample) => {
            if (sample) periods.push(sample.period)
        },
        async () => {
            peak = Math.max(peak, ++running)
            await wait(25)
            running--
            return fixture
        },
    )
    t.after(() => sampler.stop())
    sampler.subscribe(5000)
    sampler.subscribe(1000)
    await wait(1150)
    assert.equal(peak, 1)
    assert.deepEqual(periods, [1000])
})

test('A stalled renderer skips polls instead of creating an IPC backlog', async (t) => {
    let ready = false,
        reads = 0
    const results: number[] = []
    const sampler = new Sampling(
        (sample) => {
            if (sample) results.push(sample.dropped)
        },
        async () => {
            reads++
            return fixture
        },
        () => ready,
    )
    t.after(() => sampler.stop())
    sampler.subscribe(1000)
    assert.equal(reads, 0)
    ready = true
    await wait(1150)
    assert.equal(reads, 1)
    assert.deepEqual(results, [1])
})
