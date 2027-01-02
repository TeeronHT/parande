import { $, el } from './dom.js'
import type { Point } from '../observability/metrics.js'
const ns = 'http://www.w3.org/2000/svg'

export function plot(id: string | HTMLElement, field: 'cpu' | 'memory', small = false) {
    const root = typeof id === 'string' ? $(id) : id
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
    return (history: { points: Point[] }, now: number, max = 100, span = 300000, frozen = false) => {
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
