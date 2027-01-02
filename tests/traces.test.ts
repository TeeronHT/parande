import test from 'node:test'
import assert from 'node:assert/strict'
import type { MachineSample } from '../src/core/machine.js'
import type { Measurement } from '../src/core/inference.js'
import { RunTrace } from '../src/platform/desktop/traces.js'
import { resources, stats } from '../src/observability/inference.js'
const base: Measurement = {
    deployment: 'one',
    id: 'request',
    queued: 100,
    sent: 105,
    first: 110,
    ended: 120,
    phase: 'Completed',
    outputTokens: 3,
}
test('Shared wall time, first text and percentiles exclude previews, incomplete usage and cancellations', () => {
    const s = stats([
        base,
        { ...base, queued: 102, sent: 110, first: 120, ended: 135 },
        { ...base, kind: 'Preview' },
        { ...base, phase: 'Cancelled' },
    ])
    assert.equal(s.rate, 200)
    assert.equal(s.total, 3)
    assert.equal(s.cancelled, 1)
    assert.equal(s.first.p95, 10)
    assert.equal(s.queue.p50, 5)
    assert.equal(s.totalTime.p95, 33)
    assert.equal(stats([{ ...base, outputTokens: undefined }]).rate, undefined)
    assert.equal(stats([]).queue.p95, undefined)
})
test('Run history is bounded, filters content, retains active rows and freezes on stop', () => {
    const trace = new RunTrace('one', 'previous', 50)
    trace.transition({ id: 'one', phase: 'Validating', detail: 'private' }, 50)
    trace.transition({ id: 'one', phase: 'Validating', detail: 'private' }, 52)
    const extra = {
        ...base,
        ended: undefined,
        phase: 'Sent' as const,
        text: 'private',
        prompt: 'private',
        finish: 'private',
    }
    trace.record(extra)
    trace.record({ ...base, deployment: 'wrong' })
    for (let i = 0; i < 150; i++) trace.record({ ...base, id: String(i) })
    trace.reject()
    trace.transition({ id: 'one', phase: 'Stopped', detail: 'private' }, 200)
    trace.record(base)
    const t = trace.snapshot()
    assert.equal(t.previous, 'previous')
    assert.equal(t.phases.length, 2)
    assert.equal(t.now, 150)
    assert.equal(t.requests.length, 128)
    assert.equal(t.evicted, 23)
    assert.equal(t.rejected, 1)
    assert.equal(t.requests[0].phase, 'Sent')
    assert.equal(t.requests[0].queued, 50)
    assert.ok(!JSON.stringify(t).match(/wrong|private/))
    t.requests.pop()
    assert.equal(trace.snapshot().requests.length, 128)
})
test('Resource samples respect worker lifetime, PID identity, parent, gaps, window weights and retention', () => {
    const t = new RunTrace('one', undefined, 0)
    t.transition({ phase: 'Loading', detail: '', id: 'one', pid: 42 }, 100)
    const frame = (cpu: number, window = 1000, key = 'secret', parent = process.pid) =>
        ({
            processes: [{ key, pid: 42, parent, cpu, resident: 100, footprint: 400, threads: 4, name: 'secret' }],
            source: 'procfs',
            period: 1000,
            gap: false,
            dropped: 0,
            processWindow: window,
        }) as unknown as MachineSample
    t.sample(frame(88), 99, 105)
    t.sample(frame(99, 1000, 'bad', 8 + process.pid), 100, 101)
    t.sample(frame(33), 1100, 1101)
    t.sample(frame(66, 500), 1600, 1601)
    t.sample(frame(100, 1000, 'reuse'), 2600, 2601)
    t.sample(null, 3600, 3601)
    t.sample({ ...frame(5), gap: true }, 4600, 4601)
    const samples = t.snapshot().samples
    assert.equal(samples.length, 6)
    assert.equal(samples[0].rss, null)
    assert.equal(samples[3].cpu, null)
    assert.equal(samples[4].footprint, null)
    assert.equal(samples[5].cpu, null)
    assert.equal(samples[5].rss, 100)
    assert.deepEqual(resources(samples), { rss: 100, footprint: 400, cpu: 44, peak: 66, time: 1500 })
    assert.ok(!JSON.stringify(samples).includes('secret'))
    for (let i = 0; i < 333; i++) t.sample(frame(1), 5000 + i * 1000, 5010 + i * 1000)
    assert.equal(t.snapshot().samples.length, 300)
    t.sample(frame(23), 999999, 1000000)
    assert.equal(t.snapshot().samples.length, 1)
    assert.equal(t.snapshot().samples[0].cpu, null)
})
