import type { Files, Entry } from '../core/types.js'
import { matches, splitText } from '../editor/text.js'
const ignored = new Set([
    'node_modules',
    'build',
    'dist',
    '.git',
    '.build',
    '.venv',
    'target',
    'DerivedData',
    '.cache',
])
export function sorted(items: Entry[]) {
    return items.sort(
        (a, b) =>
            Number(b.folder) - Number(a.folder) || a.name.localeCompare(b.name, undefined, { numeric: true }),
    )
}
export type Indexed = { id: string; name: string; text: string; file?: Entry }
export type Hit = { item: Indexed; at: number; line: number; sample: string }
export async function search(
    files: Pick<Files, 'list' | 'read'>,
    roots: Entry[],
    open: Indexed[],
    query: string,
    names: boolean,
    signal: AbortSignal,
) {
    const hits: Hit[] = [],
        seen = new Set<string>()
    let count = 0,
        bytes = 0,
        skipped = 0
    const full = () => signal.aborted || hits.length >= 250 || count >= 1800 || bytes > 32 * 1024 * 1024
    function add(item: Indexed) {
        seen.add(item.id)
        const text = names ? item.name : item.text
        const found = query ? matches(text, query, false, false, 250 - hits.length) : [0]
        let line = 1,
            pos = 0
        for (const at of found) {
            if (full()) return
            for (; pos < at; pos++) if (text[pos] === '\n') line++
            hits.push({
                item,
                at,
                line,
                sample: text
                    .slice(Math.max(0, text.lastIndexOf('\n', at - 1) + 1, at - 60), at + 100)
                    .split('\n')[0]
                    .trim(),
            })
        }
    }
    for (const item of open) if (!full()) add(item)
    const queue = roots.slice()
    while (queue.length && !full()) {
        const f = queue.shift()!
        if (seen.has(f.id)) continue
        seen.add(f.id)
        count++
        try {
            if (f.folder) {
                if (!ignored.has(f.name)) for (const child of await files.list(f.id)) queue.push(child)
            } else {
                let text = ''
                if (!names) {
                    text = splitText((await files.read(f.id)).text).text
                    bytes += text.length * 2
                }
                add({ id: f.id, name: f.name, text, file: f })
            }
        } catch {
            skipped++
        }
    }
    return { hits, skipped, limited: full() }
}
