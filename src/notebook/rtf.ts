import { escape } from '../editor/text.js'
import { checkText, limit } from '../core/types.js'

// Read the small subset emitted by the old notebook. Do not evaluate fields,
// load attachments or pass an RTF file to a rich content renderer.
export function importRTF(bytes: Uint8Array) {
    if (bytes.length > limit) throw Error('RTF exceeds 8 MiB.')
    const decoder = new TextDecoder('windows-1252')
    const source = decoder.decode(bytes)
    if (!source.startsWith('{\\rtf1')) throw Error('Expected an RTF note.')
    const fonts = new Map<number, string>()
    for (const m of source.matchAll(/\\f(\d+)(?:\\[a-z]+\d* *)* ([A-Za-z0-9 -]+);/g)) fonts.set(Number(m[1]), m[2])
    const sizes = [12, 14, 16, 20, 24, 32, 44]
    const initial = { bold: false, italic: false, underline: false, font: 0, pt: 16, skip: false, uc: 1 }
    let state = { ...initial }
    const stack: (typeof initial)[] = []
    let raw = '',
        html = '',
        part = '',
        fallback = 0,
        segments = 0,
        complete = false
    function flush() {
        if (!part) return
        if (++segments > 100000) throw Error('This RTF has too many formatting runs.')
        raw += part
        let chunk = escape(part)
        const face = fonts.get(state.font) ?? ''
        if (state.bold || /bold/i.test(face)) chunk = '<b>' + chunk + '</b>'
        if (state.italic || /italic|oblique/i.test(face)) chunk = '<i>' + chunk + '</i>'
        if (state.underline) chunk = '<u>' + chunk + '</u>'
        const size = sizes.reduce((best, v) => (Math.abs(v - state.pt) < Math.abs(best - state.pt) ? v : best), 16)
        if (size !== 16) chunk = '<font size="' + (sizes.indexOf(size) + 1) + '">' + chunk + '</font>'
        html += chunk
        part = ''
    }
    function add(value: string) {
        if (fallback) {
            fallback--
            return
        }
        if (!state.skip) part += value
    }
    const word = /([a-zA-Z]+)(-?\d+)? ?/y
    for (let i = 0; i < source.length; i++) {
        const c = source[i]
        if (complete) {
            if (c.trim()) throw Error('Unexpected data after RTF note.')
            continue
        }
        if (c === '{') {
            if (stack.length > 128) throw Error('Too many nested RTF groups.')
            flush()
            stack.push({ ...state })
            continue
        }
        if (c === '}') {
            if (!stack.length) throw Error('Invalid RTF group.')
            flush()
            state = stack.pop()!
            complete = !stack.length
            fallback = 0
            continue
        }
        if (c === '\n' || c === '\r') continue
        if (c !== '\\') {
            add(c)
            continue
        }
        const ch = source[++i]
        if (ch === '\n' || ch === '\r') {
            add('\n')
            continue
        }
        if (ch === '\\' || ch === '{' || ch === '}') {
            add(ch)
            continue
        }
        if (ch === "'") {
            const pair = source.slice(i + 1, i + 3)
            if (!/^[0-9a-f]{2}$/i.test(pair)) throw Error('Invalid encoded character.')
            add(decoder.decode(Uint8Array.of(parseInt(pair, 16))))
            i += 2
            continue
        }
        if (ch === '*') {
            flush()
            state.skip = true
            continue
        }
        if (ch === '~') {
            add('\u00a0')
            continue
        }
        word.lastIndex = i
        const token = word.exec(source)
        if (!token) continue
        i = word.lastIndex - 1
        const name = token[1],
            value = Number(token[2] ?? 1)
        if (/^(bin|pict|object|field|attachment|NeXTGraphic)$/.test(name))
            throw Error('Import only text notes without attachments or fields.')
        if (state.skip) continue
        if (/^(fonttbl|colortbl|stylesheet|info|listtable|listoverridetable|header|footer|filetbl)$/.test(name)) {
            flush()
            state.skip = true
            continue
        }
        switch (name) {
            case 'uc':
                state.uc = Math.max(0, Math.min(8, value))
                break
            case 'u':
                fallback = 0
                add(String.fromCharCode(value & 65535))
                fallback = state.uc
                break
            case 'line':
            case 'par':
                add('\n')
                break
            case 'tab':
                add('\t')
                break
            case 'emdash':
                add('—')
                break
            case 'endash':
                add('–')
                break
            case 'plain':
                flush()
                state = { ...initial }
                break
            case 'f':
                flush()
                state.font = value
                break
            case 'fs':
                flush()
                state.pt = value / 2
                break
            case 'b':
                flush()
                state.bold = value !== 0
                break
            case 'i':
                flush()
                state.italic = value !== 0
                break
            case 'ul':
            case 'ulnone':
                flush()
                state.underline = name === 'ul' && value !== 0
                break
        }
    }
    if (!complete || stack.length) throw Error('RTF note is incomplete.')
    checkText(raw)
    return { text: raw, html }
}
