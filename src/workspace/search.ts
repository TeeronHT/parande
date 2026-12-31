import type { Files, Entry } from '../core/types.js'
import { Matcher, type Options } from './pattern.js'
import { splitText } from '../editor/text.js'
export const defaults = [
    'node_modules',
    'build',
    'dist',
    '.git',
    '.build',
    '.venv',
    'target',
    'DerivedData',
    '.cache',
]
export function sorted(items: Entry[]) {
    return items.sort(
        (a, b) =>
            Number(b.folder) - Number(a.folder) || a.name.localeCompare(b.name, undefined, { numeric: true }),
    )
}
export type Indexed = { id: string; name: string; text: string; file?: Entry }
export type Hit = { item: Indexed; at: number; end: number; line: number; sample: string }
export async function search(
    files: Pick<Files, 'list' | 'read'>,
    roots: Entry[],
    open: Indexed[],
    query: string,
    names: boolean,
    signal: AbortSignal,
    options: Options & { exclude?: string[] } = {},
) {
    const ignored = new Set(options.exclude ?? defaults)
    const matcher = new Matcher(options, signal)
    const hits: Hit[] = [],
        seen = new Set<string>()
    let count = 0,
        bytes = 0,
        skipped = 0
    const full = () => signal.aborted || hits.length >= 250 || count >= 1800 || bytes > 32 * 1024 * 1024
    async function add(item: Indexed) {
        seen.add(item.id)
        const text = names ? item.name : item.text
        const found = query ? await matcher.scan(text, query, 250 - hits.length) : [{ at: 0, end: 0 }]
        let line = 1,
            pos = 0
        for (const { at, end } of found) {
            if (full()) return
            for (; pos < at; pos++) if (text[pos] === '\n') line++
            hits.push({
                item,
                at,
                end,
                line,
                sample: text
                    .slice(Math.max(0, text.lastIndexOf('\n', at - 1) + 1, at - 60), at + 100)
                    .split('\n')[0]
                    .trim(),
            })
        }
    }
    try {
        for (const item of open) if (!full()) await add(item)
        const queue = roots.slice()
        for (let i = 0; i < queue.length && !full(); i++) {
            const f = queue[i]
            if (seen.has(f.id) || ignored.has(f.name)) continue
            seen.add(f.id)
            count++
            let text = ''
            try {
                if (f.folder) {
                    for (const child of await files.list(f.id)) queue.push(child)
                    continue
                }
                if (!names) {
                    text = splitText((await files.read(f.id)).text).text
                    bytes += text.length * 2
                }
            } catch {
                skipped++
                continue
            }
            await add({ id: f.id, name: f.name, text, file: f })
        }
        return { hits, skipped, limited: full() }
    } finally {
        matcher.close()
    }
}
