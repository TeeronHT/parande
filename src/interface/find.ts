import { $, input, notify } from './dom.js'
import { matches } from '../editor/text.js'
import { insert, type view } from '../editor/view.js'

export function documentFind(current: () => { view: ReturnType<typeof view>; note?: unknown } | undefined) {
    let hits: number[] = [],
        index = -1
    const needle = input('needle')
    function locate(step: number, reveal = true) {
        const active = current()
        if (!active || $('find').hidden) return
        hits = matches(
            active.view.value(),
            needle.value,
            $('case').classList.contains('on'),
            $('word').classList.contains('on'),
        )
        index = hits.length ? (Math.max(0, index) + step + hits.length) % hits.length : -1
        $('total').textContent = hits.length ? index + 1 + ' / ' + hits.length : '0 / 0'
        if (reveal && hits.length) {
            const start = hits[index]
            active.view.selectRange(start, start + needle.value.length)
        }
    }
    function find(replace = false) {
        const active = current()
        if (!active) return
        $('find').hidden = false
        $('replaceRow').hidden = !replace
        const a = active.view.area
        const val = active.note ? getSelection()?.toString() : a.value.slice(a.selectionStart, a.selectionEnd)
        if (val && val.length < 120 && !val.includes('\n')) needle.value = val
        index = -1
        locate(0, false)
        needle.focus()
        needle.select()
    }
    function dismiss() {
        $('find').hidden = true
        current()?.view.focus()
    }
    needle.oninput = () => {
        index = 0
        locate(0)
        needle.focus()
    }
    needle.onkeydown = (e) => {
        if (e.key === 'Enter') {
            e.preventDefault()
            locate(e.shiftKey ? -1 : 0)
        }
    }
    $('prev').onclick = () => locate(-1)
    $('next').onclick = () => locate(1)
    $('closeFind').onclick = dismiss
    $('expand').onclick = () => ($('replaceRow').hidden = !$('replaceRow').hidden)
    for (const id of ['case', 'word'])
        $(id).onclick = () => {
            $(id).classList.toggle('on')
            index = 0
            locate(0)
        }
    function replaceAll(all: boolean) {
        const d = current()
        if (!d || !hits.length || index < 0) return
        const found = all ? hits.slice() : [hits[index]],
            len = needle.value.length,
            r = input('replacement').value
        if (
            all &&
            (hits.length >= 3000 || d.view.value().length + (r.length - len) * hits.length > 8 * 1024 * 1024)
        ) {
            notify('Narrow the search before replacing this many matches.')
            return
        }
        if (all && !d.note) {
            const text = d.view.value()
            let next = '',
                prev = 0
            for (const at of found) {
                next += text.slice(prev, at) + r
                prev = at + len
            }
            d.view.selectRange(0, text.length)
            insert(next + text.slice(prev))
        } else
            for (const at of found.reverse()) {
                d.view.selectRange(at, at + len)
                if (d.note && getSelection()?.toString().toLowerCase() !== needle.value.toLowerCase()) {
                    notify('Could not select this formatted match.')
                    break
                }
                insert(r)
            }
        locate(0)
    }
    $('one').onclick = () => replaceAll(false)
    $('all').onclick = () => replaceAll(true)
    input('replacement').onkeydown = (e) => {
        if (e.key === 'Enter') replaceAll(false)
    }

    return { locate, find, dismiss }
}
