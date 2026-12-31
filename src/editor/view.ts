import { el, input, select } from '../interface/dom.js'
import { highlight, language, comment, escape, indexLines } from './text.js'
import { safeNote } from '../notebook/store.js'
export function insert(text: string) {
    if (!document.execCommand('insertText', false, text) && !text) document.execCommand('delete')
}
export function view(
    name: string,
    text: string,
    html: string | undefined,
    changed: () => void,
    position: () => void,
) {
    const rich = html !== undefined
    let lang = language(name)
    const root = el('div', rich ? 'rich' : 'code')
    const gutter = el('div', 'gutter'),
        source = el('div', 'source'),
        pre = el('pre'),
        area = el('textarea')
    const target = rich ? root : area
    const value = () => (rich ? root.innerText : area.value)
    target.setAttribute('aria-label', rich ? 'Note editor' : 'File editor')
    target.spellcheck = false
    target.oninput = () => {
        paint()
        changed()
        position()
    }
    target.ondrop = (e) => e.preventDefault()
    if (rich) {
        root.contentEditable = 'true'
        root.innerHTML = safeNote(html)
        root.onpaste = (e) => {
            e.preventDefault()
            insert(e.clipboardData?.getData('text/plain') ?? '')
        }
        root.onkeydown = (e) => {
            if (e.key === 'Tab') {
                e.preventDefault()
                insert('\t')
            }
        }
    } else {
        area.value = text
        area.setSelectionRange(0, 0)
        area.wrap = 'off'
        area.autocomplete = 'off'
        source.append(pre, area)
        root.append(gutter, source)
        area.onscroll = sync
        area.onselect = position
        area.onkeydown = (e) => {
            if (e.isComposing) return
            const a = area.selectionStart,
                b = area.selectionEnd,
                t = area.value
            const start = t.lastIndexOf('\n', a - 1) + 1
            const width = Number(select('width').value)
            const unit = input('spaces').checked ? ' '.repeat(width) : '\t'
            const prefix = t.slice(start, a)
            const pairs: Record<string, string> = {
                '(': ')',
                '[': ']',
                '{': '}',
                '"': '"',
                "'": "'",
                '\x60': '\x60',
            }
            const toggle = (e.metaKey || e.ctrlKey) && e.key === '/'
            if (e.key === 'Tab' || toggle) {
                e.preventDefault()
                if (!toggle && !e.shiftKey && a === b) {
                    insert(unit)
                    return
                }
                const end = t.indexOf('\n', Math.max(a, b - 1))
                const last = end < 0 ? t.length : end
                const rows = t.slice(start, last).split('\n')
                const marker = comment(lang)
                const strip = rows.every((row) => !row.trim() || row.trimStart().startsWith(marker))
                const next = rows
                    .map((line) => {
                        if (toggle)
                            return strip
                                ? line.replace(/^(\s*)(?:\/\/|#) ?/, '$1')
                                : line.replace(/^(\s*)/, '$1' + marker + ' ')
                        return e.shiftKey ? line.replace(new RegExp('^(\\t| {1,' + width + '})'), '') : unit + line
                    })
                    .join('\n')
                area.setSelectionRange(start, last)
                insert(next)
                area.setSelectionRange(start, start + next.length)
            } else if (e.key === 'Enter') {
                e.preventDefault()
                const indent = prefix.match(/^[\t ]*/)?.[0] ?? ''
                const extra = /[{[(]$/.test(prefix)
                const close = extra && pairs[t[a - 1]] === t[b]
                const before = '\n' + indent + (extra ? unit : '')
                insert(before + (close ? '\n' + indent : ''))
                if (close) area.setSelectionRange(a + before.length, a + before.length)
            } else if (input('pairs').checked && !e.metaKey && !e.ctrlKey && !e.altKey) {
                if (a === b && t[a] === e.key && Object.values(pairs).includes(e.key)) {
                    e.preventDefault()
                    area.setSelectionRange(a + 1, a + 1)
                } else if (Object.hasOwn(pairs, e.key) && (a !== b || !t[a] || /[\s)\]}]/.test(t[a]))) {
                    e.preventDefault()
                    insert(e.key + t.slice(a, b) + pairs[e.key])
                    area.setSelectionRange(a + 1, b + 1)
                } else if (e.key === 'Backspace' && a === b && t[a] && pairs[t[a - 1]] === t[a]) {
                    e.preventDefault()
                    area.setSelectionRange(a - 1, a + 1)
                    insert('')
                }
            }
        }
    }
    let indexed = area.value,
        index = indexLines(indexed),
        large = false
    const windowRows = el('div')
    pre.setAttribute('aria-hidden', 'true')
    gutter.setAttribute('aria-hidden', 'true')
    function lineIndex() {
        if (indexed !== area.value) index = indexLines((indexed = area.value))
        return index
    }
    function sync() {
        if (large) {
            if (gutter.hidden) return
            const height = parseFloat(getComputedStyle(area).lineHeight)
            if (!height) return
            const start = Math.floor(area.scrollTop / height)
            const end = Math.min(index.count, start + Math.ceil(area.clientHeight / height) + 2)
            windowRows.textContent = Array.from({ length: end - start }, (_, i) => i + start + 1).join('\n')
            windowRows.style.transform = 'translateY(' + (start * height - area.scrollTop) + 'px)'
            return
        }
        gutter.scrollTop = area.scrollTop
        pre.scrollTop = area.scrollTop
        pre.scrollLeft = area.scrollLeft
    }
    function paint() {
        if (rich) return
        const { count } = lineIndex()
        large = count > 20000 || indexed.length > 512 * 1024
        const wrap = input('wrap').checked && indexed.length <= 150000 && count <= 4000
        root.classList.toggle('large', large)
        pre.hidden = large
        gutter.hidden = !input('numbers').checked
        gutter.style.width = 'calc(' + Math.max(3, String(count).length) + 'ch + 24px)'
        if (large) {
            root.classList.remove('wrap')
            pre.textContent = ''
            gutter.replaceChildren(windowRows)
            gutter.scrollTop = 0
            sync()
            return
        }
        root.classList.toggle('wrap', wrap)
        const t = area.value
        pre.innerHTML = (input('colors').checked ? highlight(t, lang) : escape(t)) + '\n'
        const lines = t.split('\n')
        if (!gutter.hidden) {
            if (wrap && area.clientWidth) {
                const measure = el('div')
                measure.style.cssText =
                    'position:absolute;visibility:hidden;white-space:pre-wrap;overflow-wrap:anywhere;tab-size:var(--tab);width:' +
                    (area.clientWidth - 14) +
                    'px'
                const samples = lines.map((line) => el('div', '', line || ' '))
                measure.append(...samples)
                root.append(measure)
                const rows = samples.map((sample, i) => {
                    const n = el('div', '', String(i + 1))
                    n.style.height = sample.getBoundingClientRect().height + 'px'
                    return n
                })
                gutter.replaceChildren(...rows)
                measure.remove()
            } else gutter.textContent = lines.map((_, i) => i + 1).join('\n')
        }
        pre.style.width = area.clientWidth + 'px'
        pre.style.height = area.clientHeight + 'px'
        sync()
    }
    function selectRange(a: number, b: number) {
        target.focus()
        if (!rich) {
            area.setSelectionRange(a, b)
            const line = lineIndex().position(a).line - 1
            const height = parseFloat(getComputedStyle(area).lineHeight)
            const top =
                !large && !gutter.hidden && gutter.children[line] instanceof HTMLElement
                    ? (gutter.children[line] as HTMLElement).offsetTop
                    : line * height
            if (top < area.scrollTop || top + height > area.scrollTop + area.clientHeight)
                area.scrollTop = Math.max(0, top - area.clientHeight / 3)
        } else {
            // Map rendered line breaks back to text nodes without replacing styles.
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
            const range = document.createRange()
            range.selectNodeContents(root)
            const raw = value()
            let at = 0,
                started = false
            while (walker.nextNode()) {
                const node = walker.currentNode
                const t = node.textContent!
                const pos = raw.indexOf(t, at)
                if (pos < 0) continue
                at = pos + t.length
                if (!started && a <= at) {
                    range.setStart(node, Math.max(0, a - pos))
                    started = true
                }
                if (b <= at) {
                    range.setEnd(node, Math.max(0, b - pos))
                    break
                }
            }
            if (started) {
                getSelection()?.removeAllRanges()
                getSelection()?.addRange(range)
                root.scrollTop +=
                    range.getBoundingClientRect().top - root.getBoundingClientRect().top - root.clientHeight / 3
            }
        }
    }
    return {
        root,
        target,
        value,
        area,
        paint,
        lineIndex,
        get lang() {
            return lang
        },
        rename(name: string) {
            lang = language(name)
            paint()
        },
        selectRange,
        focus: () => target.focus(),
    }
}
