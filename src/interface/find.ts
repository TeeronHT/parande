import { $, input, notify } from './dom.js'
import { Matcher, type Match } from '../workspace/pattern.js'
import { insert, type view } from '../editor/view.js'
import { plan, replaceRich } from '../editor/replace.js'

export function documentFind(current: () => { view: ReturnType<typeof view>; note?: unknown } | undefined) {
    const needle = input('needle')
    let hits: Match[] = [],
        index = -1,
        queryText = '',
        controller: AbortController | undefined
    const on = (id: string) => $(id).classList.contains('on')
    function display(reveal: boolean) {
        const hit = hits[index]
        $('total').textContent = hit ? index + 1 + ' / ' + (hits.length === 3001 ? '3000+' : hits.length) : '0 / 0'
        if (reveal && hit) current()?.view.selectRange(hit.at, hit.end)
    }
    function locate(step: number, reveal = true) {
        if ($('find').hidden) return
        if (!reveal) {
            void scan(false, false)
            return
        }
        index = hits.length ? (index + step + hits.length) % hits.length : -1
        display(true)
    }
    async function scan(reveal = true, reset = true) {
        controller?.abort()
        const doc = current()
        if (!doc || $('find').hidden) return
        controller = new AbortController()
        const signal = controller.signal
        const matcher = new Matcher({ regex: on('regex'), exact: on('case'), whole: on('word') }, signal)
        const text = doc.view.value()
        const focused = document.activeElement === needle
        hits = []
        $('total').title = ''
        try {
            const result = await matcher.scan(text, needle.value)
            if (signal.aborted || current() !== doc || $('find').hidden) return
            hits = result
            queryText = text
            index = hits.length ? (reset ? 0 : Math.max(0, Math.min(index, hits.length - 1))) : -1
            display(reveal)
            if (focused && reveal) needle.focus()
        } catch (e) {
            $('total').textContent = 'Error'
            $('total').title = e instanceof Error ? e.message : String(e)
        } finally {
            matcher.close()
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
        void scan(false)
        needle.focus()
        needle.select()
    }
    function dismiss() {
        controller?.abort()
        $('find').hidden = true
        current()?.view.focus()
    }
    needle.oninput = () => void scan()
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
    for (const id of ['case', 'word', 'regex'])
        $(id).onclick = () => {
            $(id).setAttribute('aria-pressed', String($(id).classList.toggle('on')))
            void scan()
        }
    function replaceAll(all: boolean) {
        const d = current()
        if (!d || !hits.length || index < 0) return
        if (queryText !== d.view.value()) {
            void scan()
            return
        }
        try {
            const edits = plan(queryText, all ? hits : [hits[index]], input('replacement').value)
            if (d.note) replaceRich(d.view.root, queryText, edits)
            else {
                const first = edits[0].at,
                    last = edits.at(-1)!.end
                let next = '',
                    pos = first
                for (const edit of edits) {
                    next += queryText.slice(pos, edit.at) + edit.replacement
                    pos = edit.end
                }
                d.view.selectRange(first, last)
                insert(next)
            }
            void scan(false, false)
        } catch (e) {
            notify(e)
        }
    }
    $('one').onclick = () => replaceAll(false)
    $('all').onclick = () => replaceAll(true)
    input('replacement').onkeydown = (e) => {
        if (e.key === 'Enter') replaceAll(false)
    }
    return { locate, find, dismiss }
}
