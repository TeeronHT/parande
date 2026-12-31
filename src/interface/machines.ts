import { $, el, input, icon } from './dom.js'
import { History } from '../observability/metrics.js'
import type { MachineSample, ProcessRow } from '../core/machine.js'

function bytes(value: number | null) {
    if (value == null) return '—'
    const i = Math.max(0, Math.min(4, Math.floor(Math.log2(value || 1) / 10)))
    return (value / 1024 ** i).toFixed(i < 2 ? 0 : 1) + ' ' + ['B', 'KiB', 'MiB', 'GiB', 'TiB'][i]
}
const pct = (n: number | null) => (n == null ? '—' : n.toFixed(1) + '%')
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
    let priorSpan = 0
    return (history: History, now: number, max = 100, span = 300000) => {
        if (!small && span !== priorSpan) {
            priorSpan = span
            const unit = span === 300000 ? 'm' : 's'
            const step = span === 300000 ? 1 : span / 5000
            labels.replaceChildren(
                ...[5, 4, 3, 2, 1, 0].map((n) =>
                    el('span', '', n ? n * step + unit + (n === 5 ? ' ago' : '') : 'Now'),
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
            if (p.gap || p.time - last > 2500) finish()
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
    const host = new History(),
        task = new History()
    const drawCPU = plot('cpuPlot', 'cpu'),
        drawMem = plot('memPlot', 'memory')
    const drawTaskCPU = plot('taskCPU', 'cpu', true),
        drawTaskMem = plot('taskMemory', 'memory', true)
    let span = 15000,
        gap = true
    let opened = false,
        paused = false,
        subscribed = false,
        broken = false,
        ageTimer = 0
    let sample: MachineSample | undefined, chosen: ProcessRow | undefined
    let visible: ProcessRow[] = []
    let order: 'cpu' | 'resident' | 'pid' | 'name' = 'cpu',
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
                : elapsed > 3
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
        const next = opened && !page.hidden && !paused && !document.hidden
        if (next !== subscribed) {
            subscribed = next
            gap = true
            api?.observeMachine(next)
        }
        clearInterval(ageTimer)
        if (!page.hidden && !document.hidden) ageTimer = window.setInterval(status, 1000)
        status()
    }
    document.addEventListener('visibilitychange', subscribe)
    $('pauseSampling').onclick = () => {
        paused = !paused
        subscribe()
    }
    function details(record = false) {
        $('processDetails').hidden = !chosen
        if (!sample || !chosen) return
        const current = sample.processes.find((p) => p.key === chosen!.key)
        if (current) chosen = current
        const valid = current && !broken
        $('chosenName').textContent = chosen.name
        $('chosenState').textContent =
            'PID ' +
            chosen.pid +
            ' · ' +
            (valid ? 'Selected' : broken || sample.coverage !== 'complete' ? 'Unavailable' : 'Exited')
        $('chosenCPU').textContent = 'CPU  ' + pct(valid ? chosen.cpu : null)
        $('chosenMemory').textContent = 'RSS  ' + bytes(valid ? chosen.resident : null)
        if (record)
            task.add({
                time: sample.time,
                gap,
                cpu: valid ? chosen.cpu : null,
                memory: valid ? chosen.resident : null,
            })
        drawTaskCPU(task, sample.time, Math.max(100, ...task.points.map((p) => p.cpu ?? 0)), span)
        drawTaskMem(task, sample.time, Math.max(1, ...task.points.map((p) => p.memory ?? 0)), span)
    }
    function select(row?: ProcessRow, reveal = false) {
        const changed = chosen?.key !== row?.key
        if (changed) task.clear()
        chosen = row
        details(changed)
        body.querySelector('.selected')?.classList.remove('selected')
        const active = row && body.children[visible.indexOf(row)]
        active?.classList.add('selected')
        if (reveal) active?.scrollIntoView({ block: 'nearest' })
    }
    $('clearProcess').onclick = () => {
        select()
        list.focus()
    }
    const compare = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })
    function drawRows() {
        const term = query.value.trim().toLowerCase()
        visible = (sample?.processes ?? []).filter(
            (r) => r.name.toLowerCase().includes(term) || String(r.pid).includes(term),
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
        $('coverage').textContent = broken
            ? 'Last sample'
            : sample?.coverage === 'partial'
              ? 'Partial list'
              : 'Resident memory'
        $('noProcesses').hidden = !!visible.length
        $('noProcesses').textContent =
            broken || sample?.coverage === 'unavailable'
                ? 'Process data unavailable'
                : sample
                  ? 'No matching processes'
                  : 'Reading processes…'
        // Keep the table and its keyboard focus in place between samples.
        while (body.children.length > visible.length) body.lastChild!.remove()
        visible.forEach((row, i) => {
            let tr = body.children[i] as HTMLTableRowElement
            if (!tr) {
                tr = el('tr')
                for (let k = 0; k < 4; k++) tr.append(el('td'))
                body.append(tr)
            }
            tr.classList.toggle('selected', row.key === chosen?.key)
            const cells = [row.name, String(row.pid), row.cpu?.toFixed(1) ?? '—', bytes(row.resident)]
            cells.forEach((v, j) => {
                if (tr.cells[j].textContent !== v) tr.cells[j].textContent = v
            })
        })
    }
    body.onclick = (e) => {
        const row = (e.target as Element).closest('tr')
        if (row) {
            select(visible[row.sectionRowIndex])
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
    api?.onMachine((data) => {
        if (!subscribed) return
        broken = !data
        if (data) {
            sample = data
            $('hostSpecs').textContent = [
                data.os,
                data.arch,
                data.cores ? data.cores + ' logical CPUs' : 'CPU count unavailable',
            ].join('  ·  ')
            $('cpuValue').textContent = pct(data.cpu)
            $('memValue').textContent = bytes(data.used) + ' / ' + bytes(data.total)
            host.add({ time: data.time, gap, cpu: data.cpu, memory: data.used })
            const duration = data.time - host.points[0].time
            span = duration < 15000 ? 15000 : duration < 60000 ? 60000 : 300000
            drawCPU(host, data.time, 100, span)
            drawMem(host, data.time, data.total, span)
        } else if (!sample) $('hostSpecs').textContent = 'System information unavailable'
        status()
        drawRows()
        details(!!data)
        gap = !data
    })
    return {
        title,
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
            query.focus({ preventScroll: true })
        },
        hide: leave,
        filter() {
            query.focus()
            query.select()
        },
        close() {
            opened = false
            paused = false
            broken = false
            leave()
            sample = undefined
            chosen = undefined
            visible = []
            host.clear()
            task.clear()
            body.replaceChildren()
            query.value = ''
            list.scrollTop = 0
            $('processDetails').hidden = true
            for (const id of ['chosenName', 'chosenState', 'chosenCPU', 'chosenMemory', 'rowCount', 'sampleTime'])
                $(id).textContent = ''
            $('hostSpecs').textContent = 'Reading system information…'
            $('cpuValue').textContent = $('memValue').textContent = '—'
            drawCPU(host, 0)
            drawMem(host, 0)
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
