export const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T
export const input = (id: string) => $<HTMLInputElement>(id)
export const select = (id: string) => $<HTMLSelectElement>(id)
export function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls = '', label = '') {
    const e = document.createElement(tag)
    e.className = cls
    e.textContent = label
    return e
}
const icons: Record<string, string> = {
    left: 'M20 12H4m7-7-7 7 7 7',
    right: 'M4 12h16m-7-7 7 7-7 7',
    up: 'M5 12l7-7 7 7m-7-7v14',
    down: 'M5 12l7 7 7-7m-7 7V5',
    search: 'M16 16l5 5M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0Z',
    side: 'M3 4h18v16H3ZM9 4v16',
    bottom: 'M3 4h18v16H3ZM3 14h18',
    gear: 'M9 4l1-2h4l1 2 2 1 2-.3 2 3.5L19 11v2l2 2.8-2 3.5-2-.3-2 1-1 2h-4l-1-2-2-1-2 .3-2-3.5L5 13v-2L3 8.2l2-3.5L7 5zM16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0Z',
    models: 'M12 2 2.8 7v10L12 22l9.2-5V7L12 2Zm0 20V12M3 7l9 5 9-5M7.5 4.5l9 5v5',
    machine: 'M3 4h18v13H3zM9 21h6M12 17v4M5 11h3l2-4 3 7 2-4h4',
    files: 'M7 7h9l5 5v10H7ZM16 7v5h5M3 17V2h10l3 3',
    file: 'M5 2h9l5 5v15H5ZM14 2v6h5',
    note: 'M4 3h16v13l-5 5H4ZM14 21v-6h6M8 8h8M8 12h5',
    folder: 'M2 5h8l2 2h10v13H2z',
    folderOpen: 'M3 18V5h7l2 2h8v3M2 20l3-10h17l-3 10z',
    term: 'M2 4h20v16H2ZM6 8l4 4-4 4m7 0h5',
    trash: 'M3 6h18M6 6l1 15h10l1-15M9 6V3h6v3m-5 4v7m4-7v7',
    close: 'M6 6l12 12M6 18 18 6',
    plus: 'M12 4v16M4 12h16',
    chev: 'M9 5l7 7-7 7',
    refresh: 'M20 10a8 8 0 1 0-.5 6M20 4v6h-6',
    download: 'M12 3v12m-5-5 5 5 5-5M4 15v5h16v-5',
    list: 'M8 6h13M8 12h13M8 18h13M3 6h1M3 12h1M3 18h1',
    clear: 'M4 5h14M11 5 7 19m7-6 6 6m0-6-6 6',
    code: 'M7 6l-5 6 5 6m10-12 5 6-5 6M14 3l-4 18',
}
export function icon(name: string) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('aria-hidden', 'true')
    const path = document.createElementNS(svg.namespaceURI, 'path')
    path.setAttribute('d', icons[name] ?? icons.file)
    svg.append(path)
    return svg
}
export function buttons() {
    document.querySelectorAll<HTMLElement>('[data-icon]').forEach((b) => {
        b.prepend(icon(b.dataset.icon!))
        if (b.title) b.setAttribute('aria-label', b.title)
    })
    if (!navigator.platform.includes('Mac')) document.querySelector('kbd')!.textContent = 'Ctrl P'
}
let toast = 0
export function notify(error: unknown) {
    if (error instanceof DOMException && error.name === 'AbortError') return
    const e = $('toast')
    e.hidden = false
    e.textContent = error instanceof Error ? error.message : String(error)
    clearTimeout(toast)
    toast = window.setTimeout(() => (e.hidden = true), 4800)
}
window.addEventListener('unhandledrejection', (e) => {
    e.preventDefault()
    notify(e.reason)
})
export function ask(label: string, value = ''): Promise<string> {
    const dlg = $<HTMLDialogElement>('prompt')
    dlg.querySelector('label')!.textContent = label
    const answer = input('answer')
    answer.value = value
    dlg.returnValue = ''
    dlg.showModal()
    answer.select()
    return new Promise(
        (resolve) => (dlg.onclose = () => resolve(dlg.returnValue === 'ok' ? answer.value.trim() : '')),
    )
}
export function menu(event: MouseEvent, items: Record<string, () => unknown>) {
    event.preventDefault()
    event.stopPropagation()
    const m = $('menu')
    const previous = document.activeElement
    m.onkeydown = (e) => {
        if (e.key === 'Escape') {
            e.stopPropagation()
            m.hidden = true
            if (previous instanceof HTMLElement) previous.focus()
        }
    }
    m.replaceChildren()
    for (const [name, fn] of Object.entries(items)) {
        const b = el('button', '', name)
        b.onclick = () => {
            m.hidden = true
            fn()
        }
        m.append(b)
    }
    m.hidden = false
    m.querySelector('button')?.focus({ preventScroll: true })
    m.style.left = Math.min(event.clientX, innerWidth - m.offsetWidth - 6) + 'px'
    m.style.top = Math.min(event.clientY, innerHeight - m.offsetHeight - 6) + 'px'
}
document.addEventListener('pointerdown', (e) => {
    if (!$('menu').contains(e.target as Node)) $('menu').hidden = true
})
export function drag(id: string, update: (event: PointerEvent) => void) {
    const target = $(id)
    target.onpointerdown = (e) => {
        e.preventDefault()
        target.setPointerCapture(e.pointerId)
    }
    target.onpointermove = (e) => {
        if (target.hasPointerCapture(e.pointerId)) update(e)
    }
}
