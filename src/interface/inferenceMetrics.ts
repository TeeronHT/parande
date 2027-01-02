import { $, el } from './dom.js'
import { bytes, pct } from './resources.js'
import { plot } from './plot.js'
import type { Bridge } from '../core/types.js'
import type { Measurement } from '../core/inference.js'
import { interval, resources, stats, type Trace } from '../observability/inference.js'

const ms = (n?: number) =>
    n == null ? '—' : n >= 1000 ? (n / 1000).toFixed(2) + ' s' : n < 1 && n > 0 ? '<1 ms' : Math.round(n) + ' ms'
const rate = (n?: number) => (n == null ? '—' : n.toFixed(1) + ' tok/s')
const count = (n?: number) => (n == null ? '—' : n.toLocaleString())
function facts(pairs: [string, string][]) {
    const dl = el('dl', 'runFacts')
    for (const [name, value] of pairs) {
        const block = el('div')
        block.append(el('dt', '', name), el('dd', '', value))
        dl.append(block)
    }
    return dl
}

function requestDetail(t: Trace, m: Measurement) {
    const section = el('section', 'runDetail')
    const finish = m.ended ?? t.now
    const first = interval(m.first, m.sent),
        tail = interval(m.ended, m.first)
    const overlapping =
        m.sent != null &&
        t.requests.some(
            (other) =>
                other !== m && other.sent != null && other.sent < finish && (other.ended ?? t.now) > m.sent!,
        )
    const points = t.samples.filter((p) => m.sent != null && p.at >= m.sent && p.at <= finish && p.rss != null)
    const line = el('div', 'runLine')
    line.append(
        el('strong', '', m.kind + ' · ' + m.id.slice(0, 8)),
        el('span', '', m.phase + (m.finish ? ' · ' + m.finish : '')),
    )
    section.append(
        line,
        facts([
            ['Queued at', '+' + ms(m.queued)],
            ['Queue', ms(interval(m.sent, m.queued))],
            ['First text', ms(first)],
            ['After first text', ms(tail)],
            ['Total', ms(interval(m.ended, m.queued))],
            ['Input tokens', count(m.inputTokens)],
            ['Output tokens', count(m.outputTokens)],
            ['Output limit', count(m.maxTokens)],
            ['Prompt eval', ms(m.promptMs)],
            ['Decode', ms(m.decodeMs)],
            ['Decode rate', rate(m.decodeMs && m.decoded != null ? (1000 * m.decoded) / m.decodeMs : undefined)],
            ['Cached tokens', count(m.cached)],
            ...(m.kind === 'Completion'
                ? []
                : ([
                      ['Planned input', count(m.planned)],
                      ['Omitted turns', count(m.omitted)],
                      ['Prefix reuse', m.cacheRequested ? 'Requested' : 'Off'],
                      ['Slot context', count(t.context)],
                  ] as [string, string][])),
        ]),
    )
    section.append(
        el(
            'p',
            'runHint',
            [
                overlapping ? 'Concurrent work' : '',
                points.length
                    ? points.length +
                      ' RSS sample' +
                      (points.length === 1 ? '' : 's') +
                      ' · peak ' +
                      bytes(resources(points).rss ?? null)
                    : 'No RSS samples during this request',
                'Resources cover the whole worker.',
            ]
                .filter(Boolean)
                .join(' · '),
        ),
    )
    return section
}
function summary(t: Trace) {
    const root = el('div'),
        overview = el('section', 'runSummary')
    const s = stats(t.requests)
    const windows = (v: typeof s.queue) => (v.n ? ms(v.p50) + ' / ' + ms(v.p95) : '—')
    const line = el('div', 'runLine')
    const ready = t.phases.find((p) => p.phase === 'Ready')?.at
    const loading = t.phases.find((p) => p.phase === 'Loading')?.at
    line.append(
        el('strong', '', 'Requests · ' + s.total),
        el('span', '', 'Load & verify  ' + ms(interval(ready, loading))),
    )
    overview.append(
        line,
        facts([
            ['Queue · p50 / p95', windows(s.queue)],
            ['First text · p50 / p95', windows(s.first)],
            ['Total · p50 / p95', windows(s.totalTime)],
            ['Output / wall time', rate(s.rate)],
        ]),
    )
    overview.append(
        el(
            'p',
            'runHint',
            [
                s.completed + ' completed',
                s.cancelled + ' cancelled',
                s.failed + ' failed',
                s.timeout + ' timed out',
                t.rejected + ' rejected',
                t.evicted ? t.evicted + ' older entries dropped' : '',
            ]
                .filter(Boolean)
                .join('  ·  '),
        ),
    )
    root.append(overview)
    const worker = el('section', 'runWorker')
    const last = t.samples.at(-1),
        span = t.now > 60000 ? 300000 : 60000
    const samples = t.samples.filter((p) => t.now - p.at <= span)
    const r = resources(samples)
    const head = el('div', 'runLine')
    head.append(
        el('strong', '', 'Worker · ' + (span === 60000 ? '1 min' : '5 min')),
        el(
            'span',
            '',
            (last?.source ?? 'Waiting for samples') +
                (last ? ' · ' + ms(t.now - last.at) + ' since last sample' : ''),
        ),
    )
    worker.append(head)
    const charts = el('div', 'runGraphs')
    const points = samples.map((p) => ({ time: p.at, gap: p.gap, cpu: p.cpu, memory: p.rss }))
    for (const field of ['cpu', 'memory'] as const) {
        const block = el('div'),
            caption = el('div', 'runLine'),
            graph = el('div')
        caption.append(
            el('span', '', field === 'cpu' ? 'CPU · 100% per core' : 'Resident memory'),
            el('code', '', field === 'cpu' ? 'Peak ' + pct(r.peak ?? null) : 'Peak ' + bytes(r.rss ?? null)),
        )
        plot(graph, field)(
            { points },
            t.now,
            field === 'cpu' ? Math.max(r.peak ?? 0, 100) : r.rss || 1,
            span,
            ['Stopped', 'Failed'].includes(t.phases.at(-1)?.phase ?? ''),
        )
        block.append(caption, graph)
        charts.append(block)
    }
    worker.append(
        charts,
        facts([
            ['Mean CPU', pct(r.cpu ?? null)],
            ['CPU coverage', ms(r.time)],
            ['Peak footprint', bytes(r.footprint ?? null)],
            ['Launch estimate', t.estimate ? t.estimate.map(bytes).join(' – ') : '—'],
        ]),
    )
    root.append(worker)
    return root
}
function row(m: Measurement, max: number, now: number) {
    const b = el('button', 'runRow')
    b.dataset.request = m.id
    const bar = el('span', 'runBar')
    const end = m.ended ?? now,
        sent = m.sent ?? end,
        first = m.first ?? end
    for (const [name, v] of [
        ['Wait', sent - m.queued],
        ['First', first - sent],
        ['Output', end - first],
    ] as const) {
        const segment = el('i', 'run' + name)
        segment.style.width = (100 * v) / max + '%'
        bar.append(segment)
    }
    b.append(
        el('span', '', m.kind ?? 'Completion'),
        el('span', '', m.phase),
        bar,
        el('span', '', ms(interval(m.first, m.sent))),
        el('span', '', ms(interval(m.ended, m.queued))),
        el('span', '', count(m.outputTokens)),
    )
    b.title = m.id
    return b
}
export function inferenceMetrics(api: Bridge) {
    const pane = $('inferenceMetrics'),
        bar = el('div', 'modelActions runToolbar'),
        label = el('strong'),
        notice = el('span', 'fill'),
        back = el('button', '', 'Previous run'),
        latest = el('button', '', 'Current run'),
        pause = el('button', '', 'Pause'),
        save = el('button', '', 'Export JSON'),
        scroll = el('div', 'runScroll'),
        overview = el('div'),
        list = el('div'),
        details = el('div')
    pause.title = 'Freeze the view. Sampling continues.'
    save.title = 'Export timings, counts and worker samples without messages or file paths'
    const notes = el('details', 'runNotes')
    notes.append(
        el('summary', '', 'Measurement details'),
        el(
            'p',
            '',
            'Times start at queue entry. First text starts at dispatch and includes chat preparation. Percentiles use completed requests with available measurements. Output rate divides completed output tokens by the time from first dispatch to last completion, including idle time. Previews are excluded.',
        ),
        el(
            'p',
            '',
            'CPU is weighted by scan duration. Gaps indicate missing samples. RSS and footprint are separate measures. Prompt, decode and cache figures come from the runtime. Metrics stay in memory until exported.',
        ),
    )
    const header = el('div', 'runRow runHeader')
    for (const s of ['Request', 'Status', 'Queue / first text / output', 'First text', 'Total', 'Out'])
        header.append(el('span', '', s))
    bar.append(label, notice, back, latest, pause, save)
    scroll.append(overview, notes, details, header, list)
    pane.append(bar, scroll)
    let active: string | undefined,
        target: string | undefined,
        selected: string | undefined,
        trace: Trace | undefined,
        timer = 0,
        paused = false,
        reading = false
    function draw(t: Trace) {
        trace = t
        if (notice.textContent === 'Metrics unavailable') notice.textContent = ''
        label.textContent = 'Run ' + t.id.slice(0, 5) + ' · ' + t.phases.at(-1)?.phase
        label.title = t.phases.map((p) => p.phase + ' +' + ms(p.at)).join(' / ')
        save.disabled = false
        back.hidden = !t.previous
        latest.hidden = active === target
        const finished = ['Stopped', 'Failed'].includes(t.phases.at(-1)?.phase ?? '')
        pause.hidden = finished
        if (finished) clearInterval(timer)
        overview.replaceChildren(summary(t))
        const m = t.requests.find((q) => q.id === selected)
        details.replaceChildren(...(m ? [requestDetail(t, m)] : []))
        const max = Math.max(1, ...t.requests.map((q) => (q.ended ?? t.now) - q.queued))
        const focus =
            document.activeElement instanceof HTMLElement ? document.activeElement.dataset.request : undefined
        list.replaceChildren(
            ...t.requests
                .slice()
                .reverse()
                .map((q) => {
                    const b = row(q, max, t.now)
                    b.setAttribute('aria-pressed', String(q === m))
                    b.onclick = () => {
                        selected = q === m ? undefined : q.id
                        draw(t)
                        if (selected)
                            scroll.scrollTop +=
                                details.getBoundingClientRect().top - scroll.getBoundingClientRect().top
                    }
                    return b
                }),
        )
        if (!list.childElementCount) list.append(el('p', 'runHint', 'No requests yet.'))
        if (focus)
            Array.from(list.children)
                .find((b): b is HTMLElement => b instanceof HTMLElement && b.dataset.request === focus)
                ?.focus({ preventScroll: true })
    }
    async function read() {
        if (!target || paused || reading) return
        const id = target
        reading = true
        try {
            const t = await api.inferenceMetrics(id)
            if (id !== target || paused) return
            if (t && t.id === id) draw(t)
            else {
                notice.textContent = 'Run unavailable'
                scroll.hidden = true
                clearInterval(timer)
            }
        } catch {
            if (id === target) notice.textContent = 'Metrics unavailable'
        } finally {
            reading = false
            if (id !== target) void read()
        }
    }
    function load(id?: string) {
        clearInterval(timer)
        paused = false
        pause.textContent = 'Pause'
        selected = undefined
        trace = undefined
        target = id
        save.disabled = true
        latest.hidden = id === active
        back.hidden = pause.hidden = true
        label.title = ''
        label.textContent = id ? 'Run ' + id.slice(0, 5) : 'No deployment'
        notice.textContent = id ? '' : 'Select a deployment to view metrics.'
        overview.replaceChildren()
        list.replaceChildren()
        details.replaceChildren()
        scroll.hidden = !id
        scroll.scrollTop = 0
        if (id) {
            void read()
            timer = window.setInterval(read, 1000)
        }
    }
    pause.onclick = () => {
        paused = !paused
        pause.textContent = paused ? 'Resume' : 'Pause'
        if (!paused) void read()
    }
    back.onclick = () => load(trace?.previous)
    latest.onclick = () => load(active)
    save.onclick = async () => {
        if (!trace) return
        const t = trace
        try {
            const saved = await api.saveAs(
                'inference-' + t.id.slice(0, 5) + '.json',
                JSON.stringify({ version: 1, timeUnit: 'ms', memoryUnit: 'bytes', ...t }, null, 2),
            )
            if (trace?.id === t.id) notice.textContent = saved ? 'Exported' : ''
        } catch {
            if (trace?.id === t.id) notice.textContent = 'Export failed'
        }
    }
    return (visible: boolean, id?: string) => {
        pane.hidden = !visible
        if (!visible) {
            if (active || target) {
                active = undefined
                load()
            }
            return
        }
        if (active !== id || !target) {
            active = id
            load(id)
        }
    }
}
