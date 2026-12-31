// A screen has no dependency on the shell process, DOM or notebook.
interface Style {
    fg?: string
    bg?: string
    bold?: boolean
    underline?: boolean
    inverse?: boolean
}
type Cell = { text: string; style: Style }
const colors = [
    '#212328',
    '#ef8280',
    '#99c794',
    '#e6c683',
    '#80ade5',
    '#c9a1e4',
    '#73c8ce',
    '#c7cbd2',
    '#888f9b',
    '#ff9595',
    '#b8df9a',
    '#fee497',
    '#a3ccff',
    '#e4bfff',
    '#a3ecea',
    '#ffffff',
]
function palette(n: number) {
    if (n < 16) return colors[n]
    const a = [0, 95, 135, 175, 215, 255],
        c = n - 16
    return n < 232
        ? 'rgb(' + [a[Math.floor(c / 36)], a[Math.floor(c / 6) % 6], a[c % 6]] + ')'
        : 'rgb(' + Array(3).fill(8 + 10 * (Math.min(255, n) - 232)) + ')'
}
export class Screen {
    x = 0
    y = 0
    rows = 24
    cols = 80
    style: Style = {}
    private saved = [0, 0]
    private wrap = false
    private top = 0
    private bottom = 23
    private state = 'plain'
    private params = ''
    private primary?: { lines: Cell[][]; x: number; y: number }
    lines = Array.from({ length: 24 }, () => this.blank())
    history: Cell[][] = []
    cursor = true
    application = false
    bracketed = false
    constructor(private reply: (s: string) => void = () => {}) {}
    get alternate() {
        return !!this.primary
    }
    private cell(text = ' ') {
        return { text, style: this.style }
    }
    private blank() {
        return Array<Cell>(this.cols).fill(this.cell())
    }
    private move(x: number, y: number) {
        this.x = Math.max(0, Math.min(this.cols - 1, x))
        this.y = Math.max(0, Math.min(this.rows - 1, y))
        this.wrap = false
    }
    resize(cols: number, rows: number) {
        cols = Math.min(500, Math.max(2, Math.floor(cols)))
        rows = Math.min(200, Math.max(2, Math.floor(rows)))
        if (cols === this.cols && rows === this.rows) return
        this.cols = cols
        this.rows = rows
        const resizeGrid = (g: { lines: Cell[][]; x: number; y: number }, save: boolean) => {
            while (g.y >= rows) {
                const first = g.lines.shift()!
                if (save) this.remember(first)
                g.y--
            }
            g.lines.length = Math.min(g.lines.length, rows)
            for (const line of g.lines) {
                line.length = Math.min(line.length, cols)
                while (line.length < cols) line.push(this.cell())
            }
            while (g.lines.length < rows) g.lines.push(this.blank())
            g.x = Math.min(g.x, cols - 1)
        }
        if (this.primary) resizeGrid(this.primary, true)
        resizeGrid(this, !this.primary)
        this.top = 0
        this.bottom = rows - 1
        this.wrap = false
    }
    private remember(line: Cell[]) {
        this.history.push(line)
        if (this.history.length > 1500) this.history.shift()
    }
    private scroll(reverse = false) {
        const [old] = this.lines.splice(reverse ? this.bottom : this.top, 1)
        if (!reverse && !this.primary && !this.top && this.bottom === this.rows - 1) this.remember(old)
        this.lines.splice(reverse ? this.top : this.bottom, 0, this.blank())
    }
    private feed() {
        if (this.y === this.bottom) this.scroll()
        else this.y = Math.min(this.rows - 1, this.y + 1)
        this.wrap = false
    }
    private put(ch: string) {
        const row = this.lines[this.y]
        let i = this.wrap ? this.x : this.x - 1
        if (row[i]?.text === '') i--
        const previous = row[i]
        if (
            /[\p{Mark}\p{Emoji_Modifier}\u200d]/u.test(ch) ||
            previous?.text.endsWith('\u200d') ||
            (/\p{Regional_Indicator}/u.test(ch) && /^\p{Regional_Indicator}$/u.test(previous?.text ?? ''))
        ) {
            if (previous && previous.text.length < 32) row[i] = { ...previous, text: previous.text + ch }
            return
        }
        const wide = /[\u2e80-\ua4cf\uac00-\ud7a3\uff01-\uff60]|\p{Emoji_Presentation}/u.test(ch)
        if (this.wrap || (wide && this.x === this.cols - 1)) {
            this.x = 0
            this.feed()
        }
        const line = this.lines[this.y]
        if (this.x && line[this.x].text === '') line[this.x - 1] = this.cell()
        const after = this.x + (wide ? 2 : 1)
        if (line[after]?.text === '') line[after] = this.cell()
        line[this.x] = this.cell(ch)
        if (wide) this.lines[this.y][++this.x] = this.cell('')
        if (this.x === this.cols - 1) this.wrap = true
        else this.x++
    }
    consume(data: string) {
        for (const ch of data) {
            if (this.state === 'osc' || this.state === 'end') {
                this.state =
                    ch === '\x07' || (this.state === 'end' && ch === '\\')
                        ? 'plain'
                        : ch === '\x1b'
                          ? 'end'
                          : 'osc'
                continue
            }
            if (ch === '\x1b') {
                this.state = 'esc'
                continue
            }
            if (this.state === 'csi') {
                if (/[@-~]/.test(ch)) {
                    this.control(ch)
                    this.state = 'plain'
                } else if (this.params.length < 100) this.params += ch
                continue
            }
            if (this.state === 'skip') {
                this.state = 'plain'
                continue
            }
            if (this.state === 'esc') {
                this.state = 'plain'
                if (ch === '[') {
                    this.state = 'csi'
                    this.params = ''
                } else if (']P^_X'.includes(ch)) this.state = 'osc'
                else if ('()#%'.includes(ch)) this.state = 'skip'
                else if (ch === '7') this.saved = [this.x, this.y]
                else if (ch === '8') this.move(this.saved[0], this.saved[1])
                else if (ch === 'D') this.feed()
                else if (ch === 'M') {
                    if (this.y === this.top) this.scroll(true)
                    else this.move(this.x, this.y - 1)
                } else if (ch === 'c') {
                    const fresh = new Screen(this.reply)
                    fresh.resize(this.cols, this.rows)
                    Object.assign(this, fresh)
                }
                continue
            }
            if (ch === '\r') this.move(0, this.y)
            else if (ch === '\n' || ch === '\v' || ch === '\f') this.feed()
            else if (ch === '\b') this.move(this.x - 1, this.y)
            else if (ch === '\t') this.move((Math.floor(this.x / 8) + 1) * 8, this.y)
            else if (ch >= ' ' && ch !== '\x7f') this.put(ch)
        }
    }
    private control(end: string) {
        if (!/^\??[0-9;]{0,96}$/.test(this.params)) return
        const args = this.params
            .replace('?', '')
            .split(';')
            .map((s) => Math.min(65535, Number(s)))
        const n = args[0] || 1,
            m = args[1] || 1,
            x = this.x,
            y = this.y,
            row = this.lines[y]
        if (this.params.startsWith('?')) {
            if (end !== 'h' && end !== 'l') return
            const on = end === 'h'
            for (const a of args) {
                if (a === 25) this.cursor = on
                if (a === 1) this.application = on
                if (a === 2004) this.bracketed = on
                if ([47, 1047, 1049].includes(a)) {
                    if (on && !this.primary) {
                        this.primary = { lines: this.lines, x, y }
                        this.lines = Array.from({ length: this.rows }, () => this.blank())
                        this.move(0, 0)
                    } else if (!on && this.primary) {
                        this.lines = this.primary.lines
                        this.move(this.primary.x, this.primary.y)
                        this.primary = undefined
                    }
                    this.top = 0
                    this.bottom = this.rows - 1
                }
            }
            return
        }
        switch (end) {
            case 'A':
                this.move(x, y - n)
                break
            case 'B':
                this.move(x, y + n)
                break
            case 'C':
                this.move(x + n, y)
                break
            case 'D':
                this.move(x - n, y)
                break
            case 'E':
                this.move(0, y + n)
                break
            case 'F':
                this.move(0, y - n)
                break
            case 'G':
                this.move(n - 1, y)
                break
            case 'd':
                this.move(x, n - 1)
                break
            case 'H':
            case 'f':
                this.move(m - 1, n - 1)
                break
            case 'r':
                if (n < (args[1] || this.rows)) {
                    this.top = Math.min(this.rows - 1, n - 1)
                    this.bottom = Math.min(this.rows, args[1] || this.rows) - 1
                    this.move(0, 0)
                }
                break
            case 's':
                this.saved = [x, y]
                break
            case 'u':
                this.move(this.saved[0], this.saved[1])
                break
            case 'n':
                if (n === 6) this.reply('\x1b[' + (y + 1) + ';' + (x + 1) + 'R')
                else if (n === 5) this.reply('\x1b[0n')
                break
            case 'X':
                row.fill(this.cell(), x, x + n)
                break
            case 'P':
            case '@': {
                const count = Math.min(n, this.cols - x),
                    blanks = Array(count).fill(this.cell())
                if (end === 'P') {
                    row.splice(x, count)
                    row.push(...blanks)
                } else {
                    row.splice(x, 0, ...blanks)
                    row.length = this.cols
                }
                break
            }
            case 'L':
            case 'M':
                if (y >= this.top && y <= this.bottom)
                    for (let i = 0; i < Math.min(n, this.bottom - y + 1); i++) {
                        this.lines.splice(end === 'L' ? this.bottom : y, 1)
                        this.lines.splice(end === 'L' ? y : this.bottom, 0, this.blank())
                    }
                break
            case 'S':
            case 'T':
                for (let i = 0; i < Math.min(n, this.rows); i++) this.scroll(end === 'T')
                break
            case 'J':
            case 'K':
                if (args[0] === 3) {
                    if (end === 'J' && !this.primary) this.history = []
                    break
                }
                row.fill(this.cell(), args[0] === 0 ? x : 0, args[0] === 1 ? x + 1 : this.cols)
                if (end === 'J')
                    for (let i = 0; i < this.rows; i++) {
                        if ((i < y && args[0] !== 0) || (i > y && args[0] !== 1)) this.lines[i] = this.blank()
                    }
                break
            case 'm': {
                let s = { ...this.style }
                for (let i = 0; i < args.length; i++) {
                    const v = args[i]
                    if (!v) s = {}
                    if (v === 1 || v === 22) s.bold = v === 1
                    if (v === 4 || v === 24) s.underline = v === 4
                    if (v === 7 || v === 27) s.inverse = v === 7
                    if (v === 39) delete s.fg
                    if (v === 49) delete s.bg
                    if ((v >= 30 && v <= 37) || (v >= 90 && v <= 97)) s.fg = palette((v % 10) + (v >= 90 ? 8 : 0))
                    if ((v >= 40 && v <= 47) || (v >= 100 && v <= 107))
                        s.bg = palette((v % 10) + (v >= 100 ? 8 : 0))
                    if (v === 38 || v === 48) {
                        const prop = v === 38 ? 'fg' : 'bg'
                        if (args[i + 1] === 5 && args.length > i + 2) {
                            s[prop] = palette(args[i + 2])
                            i += 2
                        } else if (args[i + 1] === 2 && args.length > i + 4) {
                            s[prop] = 'rgb(' + args.slice(i + 2, i + 5).join(',') + ')'
                            i += 4
                        }
                    }
                }
                this.style = s
            }
        }
    }
}
export function keyData(key: string, ctrl: boolean, shift: boolean, application: boolean, alt = false) {
    const arrows: Record<string, string> = {
        ArrowLeft: 'D',
        ArrowRight: 'C',
        ArrowUp: 'A',
        ArrowDown: 'B',
        Home: 'H',
        End: 'F',
    }
    if (ctrl && key.length === 1 && /^[a-z@\[\\\]^_ ]$/i.test(key))
        return String.fromCharCode(key.toUpperCase().charCodeAt(0) & 31)
    const modifier = 1 + Number(shift) + 2 * Number(alt) + 4 * Number(ctrl)
    if (Object.hasOwn(arrows, key) && modifier > 1) return '\x1b[1;' + modifier + arrows[key]
    if (/^F([1-9]|1[0-2])$/.test(key)) {
        const n = Number(key.slice(1))
        if (n <= 4) return (modifier === 1 ? '\x1bO' : '\x1b[1;' + modifier) + 'PQRS'[n - 1]
        return '\x1b[' + [15, 17, 18, 19, 20, 21, 23, 24][n - 5] + (modifier === 1 ? '' : ';' + modifier) + '~'
    }
    if (Object.hasOwn(arrows, key)) return (application ? '\x1bO' : '\x1b[') + arrows[key]
    const keys: Record<string, string> = {
        Enter: '\r',
        Tab: shift ? '\x1b[Z' : '\t',
        Escape: '\x1b',
        Backspace: '\x7f',
        Delete: '\x1b[3~',
        PageUp: '\x1b[5~',
        PageDown: '\x1b[6~',
    }
    return Object.hasOwn(keys, key) ? keys[key] : Array.from(key).length === 1 ? key : ''
}
export function pasteData(text: string, bracketed: boolean) {
    if (text.length > 65000 || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/.test(text))
        throw Error('Invalid paste or paste too large.')
    const value = text.replace(/\r\n?/g, '\n')
    return bracketed ? '\x1b[200~' + value + '\x1b[201~' : value.replaceAll('\n', '\r')
}
