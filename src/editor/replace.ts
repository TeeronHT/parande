import type { Match } from '../workspace/pattern.js'
import { substitution } from '../workspace/pattern.js'
import { safeNote } from '../notebook/store.js'

export function plan(text: string, hits: Match[], value: string) {
    let length = text.length
    if (hits.length > 3000) throw Error('Narrow the search to 3,000 matches or fewer.')
    return hits.map((hit) => {
        const replacement = substitution(hit, value)
        length += replacement.length - (hit.end - hit.at)
        if (length > 8388608) throw Error('Replacement exceeds the editing limit.')
        return { ...hit, replacement }
    })
}

// Build the entire rich edit on a detached copy. Apply it in a single native
// undo operation only after every source range has been checked.
export function replaceRich(root: HTMLElement, text: string, edits: ReturnType<typeof plan>) {
    const clone = root.cloneNode(true) as HTMLElement
    const walker = document.createTreeWalker(clone, NodeFilter.SHOW_TEXT)
    const parts: { node: Text; start: number; end: number }[] = []
    let cursor = 0
    while (walker.nextNode()) {
        const node = walker.currentNode as Text
        if (!node.length) continue
        const start = text.indexOf(node.data, cursor)
        if (start < 0) throw Error('Cannot safely map this formatted selection.')
        cursor = start + node.length
        parts.push({ node, start, end: cursor })
    }
    let index = 0
    const changes = edits.map((edit) => {
        while (index + 1 < parts.length && parts[index].end <= edit.at) index++
        const a = parts[index]
        while (index + 1 < parts.length && parts[index].end < edit.end) index++
        const b = parts[index]
        if (!a || a.start > edit.at || b.end < edit.end) throw Error('Select a match inside a paragraph.')
        const r = document.createRange()
        r.setStart(a.node, edit.at - a.start)
        r.setEnd(b.node, edit.end - b.start)
        if (r.toString() !== text.slice(edit.at, edit.end))
            throw Error('Replace across paragraphs is unavailable for formatted notes.')
        return { r, edit, first: a.node }
    })
    for (const { r, edit, first } of changes.reverse()) {
        const start = r.startOffset
        r.deleteContents()
        first.insertData(start, edit.replacement)
    }
    const html = safeNote(clone.innerHTML)
    root.focus()
    const range = document.createRange()
    range.selectNodeContents(root)
    getSelection()?.removeAllRanges()
    getSelection()?.addRange(range)
    if (!document.execCommand(html ? 'insertHTML' : 'delete', false, html))
        throw Error('The editor could not apply this replacement.')
}
