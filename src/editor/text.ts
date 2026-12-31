// The textarea normalizes newlines. Retain the original bytes for unchanged
// lines, even for a file containing a mixture of line endings.
export function splitText(raw: string) {
    const bom = raw.startsWith('\ufeff') ? '\ufeff' : ''
    const text = raw.slice(bom.length).replace(/\r\n?/g, '\n')
    const ends = raw.match(/\r\n|\r|\n/g) ?? []
    const eol = ends[0] ?? '\n'
    return {
        text,
        bom,
        ends,
        eol,
        label: ends.some((e) => e !== eol) ? 'Mixed' : eol === '\r\n' ? 'CRLF' : eol === '\r' ? 'CR' : 'LF',
    }
}
export function joinText(base: ReturnType<typeof splitText>, text: string) {
    if (text === base.text || base.label !== 'Mixed') {
        let index = 0
        return base.bom + text.replace(/\n/g, () => base.ends[index++] ?? base.eol)
    }
    const a = base.text.split('\n'),
        b = text.split('\n')
    let first = 0,
        tail = 0
    while (first < a.length && a[first] === b[first]) first++
    while (tail < Math.min(a.length, b.length) - first && a[a.length - tail - 1] === b[b.length - tail - 1]) tail++
    return (
        base.bom +
        b
            .map((line, i) => {
                if (i === b.length - 1) return line
                const index = i >= b.length - tail ? i + a.length - b.length : i
                return (
                    line +
                    (i < first || i >= b.length - tail || a.length === b.length
                        ? (base.ends[index] ?? base.eol)
                        : base.eol)
                )
            })
            .join('')
    )
}
export function matches(text: string, query: string, exact = false, whole = false, limit = 3000) {
    if (!query) return []
    const pattern = query.replace(/[.*+?^$()|[\]\\]/g, '\\$&')
    const re = new RegExp(
        whole ? '(?<![\\p{L}\\p{N}_])' + pattern + '(?![\\p{L}\\p{N}_])' : pattern,
        exact ? 'gu' : 'giu',
    )
    const out: number[] = []
    for (const m of text.matchAll(re)) {
        out.push(m.index)
        if (out.length >= limit) break
    }
    return out
}
export const languages: Record<string, string> = {
    swift: 'Swift',
    py: 'Python',
    c: 'C',
    h: 'C',
    cpp: 'C++',
    cc: 'C++',
    hpp: 'C++',
    java: 'Java',
    js: 'JavaScript',
    jsx: 'JavaScript',
    mjs: 'JavaScript',
    ts: 'TypeScript',
    tsx: 'TypeScript',
    json: 'JSON',
    sh: 'Shell',
    bash: 'Shell',
    zsh: 'Shell',
    md: 'Markdown',
    markdown: 'Markdown',
    html: 'HTML',
    css: 'CSS',
    yaml: 'YAML',
    yml: 'YAML',
    toml: 'TOML',
    rs: 'Rust',
    go: 'Go',
}
export function language(name: string) {
    return languages[name.split('.').pop()!.toLowerCase()] ?? 'Plain Text'
}
export const escape = (s: string) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
export function comment(lang: string) {
    return ['Python', 'Shell', 'TOML', 'YAML'].includes(lang) ? '#' : '//'
}
const keywords = new Set(
    'let var const if else for while do try catch throw throws async await switch case break default guard return func function class enum public private final static import from export extends struct protocol interface this self super new as is in of true false null nil undefined and or not def elif with lambda yield pass None True False type void int float bool string char long double auto size_t namespace using include package fn match mut pub impl where get set defer init override readonly implements protected fallthrough continue module then fi echo done'.split(
        ' ',
    ),
)
export function highlight(value: string, lang: string) {
    if (lang === 'Plain Text' || value.length > 512 * 1024) return escape(value)
    let re =
        comment(lang) === '#'
            ? /#[^\n]*|'''[\s\S]*?(?:'''|$)|"""[\s\S]*?(?:"""|$)|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\b(?:0x[\da-fA-F]+|\d+\.?\d*)\b|[a-zA-Z_]\w*/g
            : /\/\/[^\n]*|\/\*[\s\S]*?(?:\*\/|$)|"""[\s\S]*?(?:"""|$)|<!--[\s\S]*?(?:-->|$)|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\x60(?:\\.|[^\x60\\])*\x60|\b(?:0x[\da-fA-F]+|\d+\.?\d*)\b|[a-zA-Z_]\w*/g
    if (lang === 'Markdown')
        re =
            /^ {0,3}(\x60{3}|~{3})[^\n]*\n[\s\S]*?(?:^ {0,3}\1[ \t]*$|(?![\s\S]))|^#{1,6} .*$|^[ \t]*>.*$|\x60[^\x60\n]*\x60|\*\*[^*\n]+\*\*|\[[^\[\]\n]+\]\([^\n)]+\)/gm
    let html = '',
        pos = 0,
        tokens = 0
    for (const m of value.matchAll(re)) {
        const t = m[0],
            at = m.index
        const style =
            lang === 'Markdown'
                ? t.startsWith('#')
                    ? 'key'
                    : 'str'
                : /^(\/\/|\/\*|#|<!--)/.test(t)
                  ? 'com'
                  : /^['"\x60]/.test(t)
                    ? 'str'
                    : /^\d/.test(t)
                      ? 'num'
                      : keywords.has(t)
                        ? 'key'
                        : /^[A-Z]/.test(t)
                          ? 'type'
                          : value[at + t.length] === '('
                            ? 'fn'
                            : ''
        if (!style) continue
        if (++tokens > 40000) return escape(value)
        html += escape(value.slice(pos, at)) + '<span class="' + style + '">' + escape(t) + '</span>'
        pos = at + t.length
    }
    return html + escape(value.slice(pos))
}

// A checkpoint every 256 lines avoids allocating one string for every row
// whenever the caret moves through a large buffer.
export function indexLines(text: string) {
    const starts = [0]
    let count = 1,
        offset = 0
    while ((offset = text.indexOf('\n', offset) + 1) > 0) {
        if (count % 256 === 0) starts.push(offset)
        count++
    }
    const atLine = (n: number) => {
        const line = Math.max(0, Math.min(count - 1, n - 1))
        let at = starts[Math.floor(line / 256)]
        for (let i = 0; i < line % 256; i++) at = text.indexOf('\n', at) + 1
        return at
    }
    const position = (at: number) => {
        let lo = 0,
            hi = starts.length
        while (lo + 1 < hi) {
            const mid = Math.floor((lo + hi) / 2)
            if (starts[mid] <= at) lo = mid
            else hi = mid
        }
        let line = lo * 256 + 1,
            from = starts[lo]
        while (from < at) {
            const next = text.indexOf('\n', from)
            if (next < 0 || next >= at) break
            from = next + 1
            line++
        }
        return { line, column: at - from + 1 }
    }
    return { count, atLine, position }
}
