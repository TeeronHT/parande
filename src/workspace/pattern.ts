import { matches } from '../editor/text.js'
export type Match = { at: number; end: number; groups?: Array<string | undefined> }
export type Options = { regex?: boolean; exact?: boolean; whole?: boolean }
export function regexScan(text: string, query: string, options: Options, limit: number): Match[] {
    const pattern = options.whole ? '(?<![\\p{L}\\p{N}_])(?:' + query + ')(?![\\p{L}\\p{N}_])' : query
    const re = new RegExp(pattern, options.exact ? 'gmu' : 'gimu')
    const result: Match[] = []
    let size = 0
    for (const match of text.matchAll(re)) {
        if (match.length > 100) throw Error('Use fewer capture groups.')
        for (const group of match) size += group?.length ?? 0
        if (size > 16 * 1024 * 1024) throw Error('Narrow your expression.')
        result.push({ at: match.index, end: match.index + match[0].length, groups: Array.from(match) })
        if (result.length >= limit) break
    }
    return result
}
export function substitution(match: Match, value: string) {
    if (!match.groups) return value
    let output = 0
    return value.replace(/\$(\$|&|[0-9]{1,2})/g, (token, key) => {
        const index = key === '&' ? 0 : Number(key)
        const part = key === '$' ? '$' : index < match.groups!.length ? (match.groups![index] ?? '') : token
        output += part.length
        if (output > 8388608) throw Error('Replacement is too large.')
        return part
    })
}
// One worker per ongoing search. A pathological pattern can be interrupted
// without interrupting the editor or its autosave timer.
export class Matcher {
    private worker?: Worker
    constructor(
        private options: Options,
        private signal: AbortSignal,
    ) {}
    async scan(text: string, query: string, limit = 3001): Promise<Match[]> {
        if (this.signal.aborted || !query) return []
        if (!this.options.regex)
            return matches(text, query, this.options.exact, this.options.whole, limit).map((at) => ({
                at,
                end: at + query.length,
            }))
        if (query.length > 2048) throw Error('Expression exceeds 2,048 characters.')
        const worker = (this.worker ??= new Worker(new URL('./regex-worker.js', import.meta.url), {
            type: 'module',
        }))
        return new Promise((resolve, reject) => {
            const finish = (hits: Match[], message?: string) => {
                clearTimeout(timeout)
                this.signal.removeEventListener('abort', abort)
                if (message) reject(Error(message))
                else resolve(hits)
            }
            const abort = () => {
                this.close()
                finish([])
            }
            const timeout = setTimeout(() => {
                this.close()
                finish([], 'Regex timed out. Narrow the expression.')
            }, 850)
            this.signal.addEventListener('abort', abort, { once: true })
            worker.onmessage = (e) => finish(e.data.hits, e.data.error)
            worker.onerror = () => finish([], 'Cannot start regex worker.')
            worker.postMessage({ text, query, options: this.options, limit })
        })
    }
    close() {
        this.worker?.terminate()
        this.worker = undefined
    }
}
