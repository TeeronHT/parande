import { $, drag, el, notify, select } from '../interface/dom.js'
import { Screen, keyData, pasteData } from './screen.js'
type Shell = { id: string; grid: Screen; exit?: number }
export function terminal(cwd: () => string | undefined, focus: () => void) {
    const api = window.parande,
        area = $('screen'),
        panel = $('panel'),
        picker = select('shells')
    const sessions = new Map<string, Shell>()
    let current: Shell | undefined,
        paint = 0,
        number = 0,
        starting = false
    const pending = new Map<string, Array<[string, number?]>>()
    // Scrollback is immutable once a row leaves the live screen.
    const historyRows = new WeakMap<Screen['lines'][number], HTMLElement>()
    function render() {
        paint = 0
        if (!current || panel.hidden) return
        const grid = current.grid
        const nearBottom = area.scrollTop + area.clientHeight >= area.scrollHeight - 20
        const before = area.scrollTop
        const frag = document.createDocumentFragment()
        const lines = grid.alternate ? grid.lines : grid.history.concat(grid.lines)
        const cursorRow = lines.length - grid.rows + grid.y
        for (let y = 0; y < lines.length; y++) {
            const history = y < lines.length - grid.rows
            const cached = history && historyRows.get(lines[y])
            if (cached) {
                frag.append(cached)
                continue
            }
            const row = el('div')
            if (history) historyRows.set(lines[y], row)
            let run = '',
                prev,
                prevCursor = false
            const cells = lines[y]
            for (let i = 0; i < cells.length; i++) {
                const cell = cells[i]
                const cursor = current.exit == null && grid.cursor && y === cursorRow && i === grid.x
                if (!prev || prev !== cell.style || prevCursor !== cursor) {
                    const span = el('span', cursor ? 'caret' : '')
                    const s = cell.style
                    span.style.color = s.inverse ? s.bg || 'var(--paper)' : s.fg || ''
                    span.style.backgroundColor = s.inverse ? s.fg || 'var(--fg)' : s.bg || ''
                    if (s.bold) span.style.fontWeight = 'bold'
                    if (s.underline) span.style.textDecoration = 'underline'
                    if (row.lastChild) row.lastChild.textContent = run
                    run = ''
                    row.append(span)
                    prev = cell.style
                    prevCursor = cursor
                }
                run += cell.text
            }
            if (row.lastChild) row.lastChild.textContent = run
            frag.append(row)
        }
        if (current.exit != null) frag.append(el('div', 'muted', 'Process exited (' + current.exit + ')'))
        area.replaceChildren(frag)
        area.scrollTop = nearBottom ? area.scrollHeight : before
    }
    function schedule() {
        if (!paint && !panel.hidden) paint = requestAnimationFrame(render)
    }
    function size() {
        const span = el('span', '', 'MMMMMMMMMM')
        area.append(span)
        const width = span.getBoundingClientRect().width / 10
        span.remove()
        return [
            Math.max(2, Math.floor((area.clientWidth - 23) / width)),
            Math.max(2, Math.floor((area.clientHeight - 6) / 18)),
        ]
    }
    function fit() {
        if (!current || panel.hidden) return
        const [cols, rows] = size()
        if (cols !== current.grid.cols || rows !== current.grid.rows) {
            current.grid.resize(cols, rows)
            api?.resize(current.id, cols, rows)
            schedule()
        }
    }
    function show(shell: Shell) {
        panel.hidden = false
        current = shell
        picker.value = shell.id
        fit()
        render()
        area.scrollTop = area.scrollHeight
        area.focus()
    }
    function hide() {
        panel.hidden = true
        focus()
    }
    function output(id: string, text: string, exit?: number) {
        const shell = sessions.get(id)
        if (!shell) {
            if (starting) {
                const backlog = pending.get(id) ?? []
                backlog.push([text, exit])
                pending.set(id, backlog)
            }
            return
        }
        shell.grid.consume(text)
        if (exit != null) shell.exit = exit
        if (shell === current) schedule()
    }
    api?.onOutput(output)
    async function create() {
        if (!api) {
            notify('Use Parande Desktop to run a local shell.')
            return
        }
        if (starting) return
        starting = true
        panel.hidden = false
        try {
            const [cols, rows] = size()
            const { id, shell } = await api.start(cwd(), cols, rows)
            const grid = new Screen((s) => api.input(id, s))
            grid.resize(cols, rows)
            const session = { id, grid }
            sessions.set(id, session)
            picker.add(new Option(++number + ' · ' + shell, id))
            for (const [text, exit] of pending.get(id) ?? []) output(id, text, exit)
            show(session)
        } catch (e) {
            notify(e)
            if (!current) hide()
        } finally {
            starting = false
            pending.clear()
        }
    }
    function toggle() {
        if (!panel.hidden) hide()
        else if (current) show(current)
        else void create()
    }
    $('toggleTerm').onclick = $('term').onclick = toggle
    $('plusTerm').onclick = create
    $('hideTerm').onclick = hide
    $('kill').onclick = () => {
        if (!current) return
        if (current.exit == null && !confirm('End this shell and interrupt running jobs?')) return
        api?.stop(current.id)
        sessions.delete(current.id)
        picker.remove(picker.selectedIndex)
        current = sessions.values().next().value
        if (current) show(current)
        else {
            area.replaceChildren()
            hide()
        }
    }
    picker.onchange = () => show(sessions.get(picker.value)!)
    drag('divider', (e) => {
        const work = $('work').getBoundingClientRect()
        panel.style.setProperty(
            '--split',
            Math.min(50, Math.max(16, (100 * (work.bottom - e.clientY)) / work.height)) + '%',
        )
    })
    new ResizeObserver(fit).observe(area)
    area.onkeydown = (e) => {
        if (!current || e.metaKey || (e.code === 'Backquote' && e.ctrlKey)) return
        if (
            e.ctrlKey &&
            ((e.key.toLowerCase() === 'c' && !window.getSelection()?.isCollapsed) || e.key.toLowerCase() === 'v')
        )
            return
        const data = keyData(e.key, e.ctrlKey, e.shiftKey, current.grid.application, e.altKey)
        if (data) {
            e.preventDefault()
            e.stopPropagation()
            area.scrollTop = area.scrollHeight
            api?.input(current.id, data)
        }
    }
    area.oncopy = (e) => {
        const selected = window.getSelection()
        if (!selected?.isCollapsed && area.contains(selected?.anchorNode ?? null)) {
            e.preventDefault()
            e.clipboardData?.setData('text/plain', selected!.toString().replace(/ +$/gm, ''))
        }
    }
    area.onpaste = (e) => {
        e.preventDefault()
        if (!current) return
        const text = e.clipboardData?.getData('text/plain') ?? ''
        if (/[\r\n\t]/.test(text) && !confirm('Paste multiple lines or tabs into this shell? Commands may run.'))
            return
        try {
            api?.input(current.id, pasteData(text, current.grid.bracketed))
        } catch (e) {
            notify(e)
        }
    }
    return { toggle, create, running: () => starting || Array.from(sessions.values()).some((s) => s.exit == null) }
}
