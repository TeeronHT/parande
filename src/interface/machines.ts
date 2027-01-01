import { $, el, input, icon } from './dom.js'
import { History } from '../observability/metrics.js'
import type { MachineSample, ProcessRow } from '../core/machine.js'

import { Timeline } from '../observability/timeline.js'
import { isPeriod, type Period } from '../core/machine.js'
import { bytes, pct, clock, inspect, charts, ancestry, sections, type Section } from './resources.js'
const ns = 'http://www.w3.org/2000/svg'

function plot(id: string, field: 'cpu' | 'memory', small = false) {
    const root = $(id)
    const svg = document.createElementNS(ns, 'svg')
    svg.setAttribute('viewBox', '0 0 400 100')
    svg.setAttribute('preserveAspectRatio', 'none')
    svg.setAttribute('aria-hidden', 'true')
    const area = document.createElementNS(ns, 'path')
    const line = document.createElementNS(ns, 'path')
    line.setAttribute('vector-effect', 'non-scaling-stroke')
    const dot = document.createElementNS(ns, 'circle')
    dot.setAttribute('r', '2.8')
    svg.append(area, line, dot)
    root.className = 'trend ' + field
    root.append(svg)
    const labels = el('div', 'timeAxis')
    if (!small) root.append(labels)
    let priorSpan = 0,
        wasFrozen = false
    return (history: History, now: number, max = 100, span = 300000, frozen = false) => {
        if (!small && (span !== priorSpan || wasFrozen !== frozen)) {
            priorSpan = span
            wasFrozen = frozen
            const unit = span === 300000 ? 'm' : 's'
            const step = span === 300000 ? 1 : span / 5000
            labels.replaceChildren(
                ...[5, 4, 3, 2, 1, 0].map((n) =>
                    el('span', '', n ? n * step + unit + (n === 5 ? ' ago' : '') : frozen ? 'End' : 'Now'),
                ),
            )
        }
        let stroke = '',
            fill = '',
            start = 0,
            x = 0,
            y = 0,
            last = 0
        const finish = () => {
            if (last) fill += ' L' + x + ' 100 H' + start + ' Z'
            last = 0
        }
        for (const p of history.points) {
            const n = p[field]
            const age = now - p.time
            if (age < 0 || age > span || n == null) {
                finish()
                continue
            }
            if (p.gap) finish()
            x = +(396 - (age / span) * 392).toFixed(2)
            y = +(97 - 94 * Math.min(1, n / Math.max(1, max))).toFixed(2)
            if (!last) start = x
            const cmd = (last ? ' L' : ' M') + x + ' ' + y
            stroke += cmd
            fill += cmd
            last = p.time
        }
        dot.setAttribute('visibility', last ? 'visible' : 'hidden')
        dot.setAttribute('cx', String(x))
        dot.setAttribute('cy', String(y))
        finish()
        area.setAttribute('d', fill)
        line.setAttribute('d', stroke)
    }
}

export function machineView() {
    const api = window.parande
    let query = input('processQuery')
    const page = $('machinePage'),
        list = $('processList'),
        body = $('processRows')
    const title = navigator.platform.startsWith('Mac') ? 'This Mac' : 'This machine'
    $('hostTitle').textContent = title
    const task = new History()
    const drawCPU = plot('cpuPlot', 'cpu'),
        drawMem = plot('memPlot', 'memory')
    const drawTaskCPU = plot('taskCPU', 'cpu', true),
        drawTaskMem = plot('taskMemory', 'memory', true)
    let span = 15000
    let period: Period = 1000
    let opened = false,
        paused = false,
        subscribed: Period | false = false,
        broken = false,
        ageTimer = 0
    let sample: MachineSample | undefined, chosen: ProcessRow | undefined
    let workerPID: number | undefined
    const workers = new Map<string, number>()
    api?.onDeployment((state) => {
        if (!state.id) return
        if (state.pid) workers.set(state.id, state.pid)
        else {
            if (workerPID === workers.get(state.id)) workerPID = undefined
            workers.delete(state.id)
        }
    })
    let visible: ProcessRow[] = []
    let order: 'cpu' | 'resident' | 'footprint' | 'pid' | 'name' = 'cpu',
        ascending = false
    const headers = Array.from(page.querySelectorAll<HTMLButtonElement>('[data-order]'))
    function status() {
        const elapsed = sample ? Math.max(0, Math.floor((Date.now() - sample.time) / 1000)) : 0
        const state = paused
            ? 'Paused'
            : broken
              ? 'Unavailable'
              : !sample
                ? 'Starting'
                : elapsed >= (period * 2) / 1000 + 1
                  ? 'Stale'
                  : 'Live'
        $('liveState').textContent = state
        $('liveState').classList.toggle('live', state === 'Live')
        $('sampleTime').textContent = sample
            ? new Date(sample.time).toLocaleTimeString([], { hour12: false }) + ' · ' + elapsed + 's ago'
            : ''
        $('pauseSampling').textContent = paused ? 'Resume' : 'Pause'
    }
    function subscribe() {
        const next = opened && !page.hidden && !paused && !document.hidden ? period : false
        if (next !== subscribed) {
            subscribed = next
            api?.observeMachine(next)
        }
        clearInterval(ageTimer)
        if (!page.hidden && !document.hidden) ageTimer = window.setInterval(status, 1000)
        status()
    }
    document.addEventListener('visibilitychange', subscribe)
    $('pauseSampling').onclick = () => {
        paused = !paused
        cursorTime = undefined
        subscribe()
        paint()
    }
    function details() {
        $('processDetails').hidden = !chosen
        if (!sample || !chosen) return
        const current = sample.processes.find((p) => p.key === chosen!.key)
        if (current) chosen = current
        const valid = current && !broken
        const exited = timeline.events.some((e) => e.label === 'Observed exit' && e.key === chosen?.key)
        $('chosenName').textContent = chosen.name
        $('chosenState').textContent =
            'PID ' + chosen.pid + ' · ' + (valid ? 'Selected' : exited ? 'Exited' : 'Unavailable')
        $('chosenCPU').textContent = 'CPU  ' + pct(valid ? chosen.cpu : null)
        $('chosenMemory').textContent = 'RSS  ' + bytes(valid ? chosen.resident : null)
        const extra = $('chosenExtra')
        extra.textContent = extra.title = valid ? ancestry(chosen, sample.processes) : 'No current readings'
        task.clear()
        for (const f of timeline.frames)
            task.add({
                time: f.time,
                gap: f.gap,
                cpu: f.selected?.cpu ?? null,
                memory: f.selected?.resident ?? null,
            })
        drawTaskCPU(task, sample.time, Math.max(100, ...task.points.map((p) => p.cpu ?? 0)), span)
        drawTaskMem(task, sample.time, Math.max(1, ...task.points.map((p) => p.memory ?? 0)), span)
    }
    function select(row?: ProcessRow, reveal = false) {
        const changed = chosen?.key !== row?.key
        if (changed) task.clear()
        chosen = row
        timeline.select(row)
        details()
        if (reveal && row) {
            const top = visible.indexOf(row) * rowHeight
            const viewport = list.clientHeight - (table.tHead?.offsetHeight ?? 0)
            if (top < list.scrollTop) list.scrollTop = top
            else if (top + rowHeight > list.scrollTop + viewport) list.scrollTop = top + rowHeight - viewport
        }
        renderWindow()
    }
    $('clearProcess').onclick = () => {
        select()
        list.focus()
    }
    const compare = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })
    // Keep a real table and sticky header. Two empty sections preserve the
    // scroll range without keeping thousands of offscreen rows in the DOM.
    const table = body.closest('table')!
    const rowHeight = 27
    function spacer() {
        const group = el('tbody')
        group.setAttribute('aria-hidden', 'true')
        const cell = group.insertRow().insertCell()
        cell.colSpan = 5
        cell.className = 'scrollSpace'
        return group
    }
    const above = spacer(),
        below = spacer()
    body.before(above)
    body.after(below)
    list.onscroll = renderWindow
    new ResizeObserver(renderWindow).observe(list)
    function drawRows() {
        const term = query.value.trim().toLowerCase()
        visible = (sample?.processes ?? []).filter((r) =>
            workerPID !== undefined
                ? r.pid === workerPID
                : r.name.toLowerCase().includes(term) || String(r.pid).includes(term),
        )
        visible.sort((a, b) => {
            const x = a[order],
                y = b[order]
            if (x == null || y == null) return Number(x == null) - Number(y == null) || a.pid - b.pid
            const diff = typeof x === 'string' ? compare.compare(x, String(y)) : x - Number(y)
            return (ascending ? diff : -diff) || a.pid - b.pid
        })
        for (const h of headers)
            h.parentElement!.setAttribute(
                'aria-sort',
                h.dataset.order === order ? (ascending ? 'ascending' : 'descending') : 'none',
            )
        $('rowCount').textContent = String(visible.length)
        list.classList.toggle('hasFootprint', sample?.source === 'macOS native')
        $('noProcesses').hidden = !!visible.length
        $('noProcesses').textContent =
            broken || sample?.coverage === 'unavailable'
                ? 'Process data unavailable'
                : sample
                  ? 'No matching processes'
                  : 'Reading processes…'
        table.setAttribute('aria-rowcount', String(visible.length + 1))
        renderWindow()
    }
    function renderWindow() {
        if (list.hidden || page.hidden) return
        const padding = 10
        const count = Math.ceil(list.clientHeight / rowHeight) + padding * 2
        const start = Math.max(
            0,
            Math.min(visible.length - count, Math.floor(list.scrollTop / rowHeight) - padding),
        )
        const end = Math.min(visible.length, start + count)
        above.hidden = start === 0
        below.hidden = end === visible.length
        above.rows[0].cells[0].style.height = start * rowHeight + 'px'
        below.rows[0].cells[0].style.height = (visible.length - end) * rowHeight + 'px'
        while (body.children.length > end - start) body.lastChild!.remove()
        for (let index = start; index < end; index++) {
            const i = index - start,
                row = visible[index]
            let tr = body.children[i] as HTMLTableRowElement
            if (!tr) {
                tr = el('tr')
                for (let k = 0; k < 5; k++) tr.append(el('td'))
                body.append(tr)
            }
            tr.dataset.index = String(index)
            tr.setAttribute('aria-rowindex', String(index + 2))
            tr.classList.toggle('selected', row.key === chosen?.key)
            const cells = [
                row.name,
                String(row.pid),
                row.cpu?.toFixed(1) ?? '—',
                bytes(row.resident),
                bytes(row.footprint),
            ]
            cells.forEach((v, j) => {
                if (tr.cells[j].textContent !== v) tr.cells[j].textContent = v
            })
        }
    }
    body.onclick = (e) => {
        const row = (e.target as Element).closest('tr')
        if (row) {
            select(visible[Number(row.dataset.index)])
            list.focus({ preventScroll: true })
        }
    }
    function key(e: KeyboardEvent) {
        if (!visible.length) return
        const i = visible.findIndex((r) => r.key === chosen?.key)
        const to: Record<string, number> = {
            ArrowUp: Math.max(0, i - 1),
            ArrowDown: Math.min(visible.length - 1, i + 1),
            Home: 0,
            End: visible.length - 1,
            Enter: Math.max(0, i),
        }
        if (!Object.hasOwn(to, e.key)) return
        e.preventDefault()
        select(visible[to[e.key]], true)
        list.focus({ preventScroll: true })
    }
    list.onkeydown = (e) => {
        if (e.target === list) key(e)
    }
    function bindFilter() {
        query.onkeydown = (e) => {
            if (['Enter', 'ArrowDown'].includes(e.key)) key(e)
        }
        query.oninput = () => {
            workerPID = undefined
            list.scrollTop = 0
            drawRows()
        }
    }
    bindFilter()
    function leave() {
        // Chromium tracks edits to text inputs on the same undo stack as
        // documents. Detach the old input when switching back to an editor.
        const replacement = query.cloneNode() as HTMLInputElement
        query.replaceWith(replacement)
        query = replacement
        bindFilter()
        page.hidden = true
        subscribe()
    }
    for (const h of headers)
        h.onclick = () => {
            const field = h.dataset.order as typeof order
            ascending = field === order ? !ascending : field === 'name' || field === 'pid'
            order = field
            list.scrollTop = 0
            drawRows()
        }
    const timeline = new Timeline()
    let section: Section = 'Overview'
    let cursorTime: number | undefined
    const cursor = input('cursor')
    const refresh = $<HTMLSelectElement>('samplingPeriod')
    const ranges = Array.from(page.querySelectorAll<HTMLButtonElement>('[data-span]'))
    function paint() {
        const frames = timeline.frames
        const last = frames.at(-1)
        const position = cursorTime == null ? frames.length - 1 : frames.findIndex((f) => f.time === cursorTime)
        const frame = frames[position] ?? last
        const historical = frame !== last
        const table = (section === 'Overview' || section === 'Processes') && !historical
        $('resourceTitle').textContent = section
        $('processTools').hidden = list.hidden = !table
        $('resourceDetail').hidden = table
        $('scrub').hidden = !paused || frames.length < 2
        $('processDetails').hidden = !chosen || !table
        for (const b of ranges) b.setAttribute('aria-pressed', String(Number(b.dataset.span) === span))
        if (!frame || !last) {
            $('plots').hidden = true
            if (!table)
                $('resourceDetail').textContent = broken ? 'Collection failed' : 'Waiting for the first sample…'
            return
        }
        cursor.max = String(frames.length - 1)
        cursor.value = String(position)
        $('cursorTime').textContent = clock(frame.time)
        cursor.setAttribute('aria-valuetext', clock(frame.time))
        const [a, b] = charts(section, frame)
        const history = new History()
        for (const f of frames) {
            if (f.time > frame.time || frame.time - f.time > span) continue
            history.add({ time: f.time, gap: f.gap, cpu: a.get(f), memory: b.get(f) })
        }
        const maxA = a.max || Math.max(1, ...history.points.map((p) => p.cpu ?? 0))
        const maxB = b.max || Math.max(1, ...history.points.map((p) => p.memory ?? 0))
        for (const [i, series, max] of [
            [0, a, maxA],
            [1, b, maxB],
        ] as const) {
            const heading = $(i ? 'metricB' : 'metricA')
            heading.textContent = series.title
            heading.closest('section')!.title =
                series.title + ' · ' + span / 1000 + ' s · scale to ' + series.format(max)
            $(i ? 'memValue' : 'cpuValue').textContent = series.format(series.get(frame))
        }
        drawCPU(history, frame.time, maxA, span, paused || broken)
        drawMem(history, frame.time, maxB, span, paused || broken)
        $('plots').hidden =
            section === 'Processes' ||
            (section === 'Accelerators' && !frame.accelerators.some((d) => d.busy != null || d.used != null))
        if (!table) {
            if (historical && (section === 'Overview' || section === 'Processes')) {
                const p = frame.selected
                $('resourceDetail').replaceChildren(
                    el(
                        'p',
                        'readingNote',
                        p
                            ? p.name +
                                  ' · PID ' +
                                  p.pid +
                                  ' · CPU ' +
                                  pct(p.cpu) +
                                  ' · RSS ' +
                                  bytes(p.resident) +
                                  ' · Footprint ' +
                                  bytes(p.footprint)
                            : 'No process was tracked at this time.',
                    ),
                    el(
                        'p',
                        'readingNote',
                        'Only the selected process has history. Move to the last sample to see the full list.',
                    ),
                )
            } else inspect(section, frame, timeline.events, span, broken && !historical)
        }
        const source = frame.source === 'ps' ? 'ps · 1 s start precision' : frame.source
        $('metricSource').textContent = table
            ? 'Process CPU · 100% per logical CPU'
            : source + ' · ' + clock(frame.time)
        $('coverage').textContent = broken
            ? 'Last good sample'
            : table
              ? (frame.coverage === 'partial' ? 'Partial list · ' : '') + source
              : 'Collected in ' + Math.round(frame.duration) + ' ms'
        $('sourceInfo').textContent =
            'Host · OS CPU and RAM counters. Process source · ' +
            source +
            '. Refresh ' +
            frame.period / 1000 +
            ' s. Last collection ' +
            Math.round(frame.duration) +
            ' ms. Process interval ' +
            (frame.processWindow == null ? 'unavailable' : Math.round(frame.processWindow) + ' ms') +
            '.'
        if (table) {
            drawRows()
            details()
        }
    }
    refresh.onchange = () => {
        const n = Number(refresh.value)
        if (!isPeriod(n)) return
        period = n
        subscribe()
    }
    for (const b of ranges)
        b.onclick = () => {
            span = Number(b.dataset.span)
            paint()
        }
    cursor.oninput = () => {
        cursorTime = timeline.frames[Number(cursor.value)]?.time
        paint()
    }
    $('device').onchange = paint
    $('definitions').onclick = () => $<HTMLDialogElement>('metricHelp').showModal()
    function openResource(next: Section) {
        section = next
        page.classList.toggle('process-view', next === 'Processes')
        $('resourceDetail').scrollTop = 0
        paint()
    }
    api?.onMachine((data) => {
        if (!subscribed || (data && data.period !== period)) return
        broken = !data
        if (data) {
            sample = data
            if (workerPID !== undefined && !chosen) {
                const row = data.processes.find((r) => r.pid === workerPID)
                if (row) select(row)
            }
            timeline.push(data)
            $('hostSpecs').textContent = [
                data.os,
                data.arch,
                data.cores ? data.cores + ' logical CPUs' : 'CPU count unavailable',
            ].join('  ·  ')
        } else {
            timeline.fail(Date.now())
            if (!sample) $('hostSpecs').textContent = 'System information unavailable'
        }
        status()
        paint()
    })
    return {
        title,
        sections,
        openResource,
        get resource() {
            return section
        },
        get active() {
            return !page.hidden
        },
        get opened() {
            return opened
        },
        show() {
            opened = true
            page.hidden = false
            subscribe()
            paint()
            if (!$('processTools').hidden) query.focus({ preventScroll: true })
            else $('resourceDetail').focus({ preventScroll: true })
        },
        worker(pid: number) {
            paused = false
            cursorTime = undefined
            workerPID = pid
            select()
            query.value = String(pid)
            list.scrollTop = 0
            openResource('Processes')
            subscribe()
        },
        hide: leave,
        filter() {
            if ($('processTools').hidden) {
                const target = document.querySelector<HTMLElement>('[data-resource="Processes"]')
                cursorTime = undefined
                if (target) target.click()
                else openResource('Processes')
            }
            query.focus()
            query.select()
        },
        close() {
            workerPID = undefined
            opened = false
            paused = false
            broken = false
            leave()
            sample = undefined
            chosen = undefined
            visible = []
            timeline.clear()
            section = 'Overview'
            page.classList.remove('process-view')
            cursorTime = undefined
            $('device').replaceChildren()
            delete $('device').dataset.options
            $('device').hidden = true
            $('resourceDetail').replaceChildren()
            $('metricSource').textContent = 'Process CPU · 100% per logical CPU'
            $('chosenExtra').textContent = $('chosenExtra').title = ''
            $('cursorTime').textContent = $('sourceInfo').textContent = $('coverage').textContent = ''
            $('plots').hidden = false
            $('metricA').textContent = 'CPU'
            $('metricB').textContent = 'RAM − free'
            paint()
            task.clear()
            body.replaceChildren()
            above.hidden = below.hidden = true
            query.value = ''
            list.scrollTop = 0
            $('processDetails').hidden = true
            for (const id of ['chosenName', 'chosenState', 'chosenCPU', 'chosenMemory', 'rowCount', 'sampleTime'])
                $(id).textContent = ''
            $('hostSpecs').textContent = 'Reading system information…'
            $('cpuValue').textContent = $('memValue').textContent = '—'
            drawCPU(task, 0)
            drawMem(task, 0)
            drawTaskCPU(task, 0)
            drawTaskMem(task, 0)
            drawRows()
        },
        tab(show: () => void, close: () => void) {
            const tab = el('div', 'tab' + (!page.hidden ? ' active' : ''))
            const name = el('button', 'machine-tab', title)
            name.prepend(icon('machine'))
            name.onclick = show
            const x = el('button')
            x.title = 'Close ' + title
            x.append(icon('close'))
            x.onclick = close
            tab.onauxclick = (e) => {
                if (e.button === 1) close()
            }
            tab.append(name, x)
            return tab
        },
    }
}
