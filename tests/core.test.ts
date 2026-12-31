import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm, readFile, writeFile, chmod, stat, symlink, link, mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { splitText, joinText, highlight, language, matches } from '../src/editor/text.js'
import { decode, checkText, filename } from '../src/core/types.js'
import { search } from '../src/workspace/search.js'
import { Screen, keyData, pasteData } from '../src/terminal/screen.js'
import { Disk } from '../src/platform/desktop/files.js'
import { Shells } from '../src/platform/desktop/shell.js'

test('Preserve BOM, UTF-8, trailing spaces, tabs and all newline styles', () => {
    for (const raw of ['', '\ufeffé 🐦\r\nline 2\r\n', 'a\rb\r', 'a\nb\n', '\ufeffa\r\nb\nc\rd\t  ']) {
        const base = splitText(decode(Buffer.from(raw)))
        assert.equal(joinText(base, base.text), raw)
        assert.equal(joinText(base, base.text.replace('a', 'NEW')), raw.replace('a', 'NEW'))
    }
    assert.throws(() => decode(Uint8Array.of(255)))
    assert.throws(() => checkText('\ud800'))
    assert.throws(() => checkText('a\0b'))
    for (const n of ['', '..', 'a/b', '..\\a', 'x\0']) assert.throws(() => filename(n))
})
test('Lexing is presentation only. Search uses literal UTF-16 matches', () => {
    const source = 'let n = "<img onerror=alert(1)>" // hello'
    const out = highlight(source, 'Swift')
    assert.ok(!out.includes('<img') && out.includes('class="key"') && out.includes('class="com"'))
    assert.equal(language('notes.md'), 'Markdown')
    assert.deepEqual(matches('🐦 Abc ab aB', 'ab', false, true), [7, 10])
    assert.deepEqual(matches('... [ab] .', '[ab]'), [4])
    assert.deepEqual(matches('Ab ab bb', 'ab', true), [3])
})
test('Disk scope, conflict rejection, no-op save, permissions and aliases', async (t) => {
    const dir = await mkdtemp(join(tmpdir(), 'parande test '))
    t.after(() => rm(dir, { recursive: true, force: true }))
    const file = join(dir, 'a.swift')
    const raw = '\ufeffa  \r\n🐦\t\r\n'
    await writeFile(file, raw)
    await chmod(file, 0o755)
    const disk = new Disk()
    const root = await disk.grant(dir)
    const entry = await disk.grant(file)
    const original = await disk.read(entry.id)
    assert.equal(original.text, raw)
    await assert.rejects(disk.read(file))
    await assert.rejects(disk.create(root.id, '../escape', false))
    await assert.rejects(disk.create(root.id, 'a.swift', false))
    await assert.rejects(disk.newFile(file, ''))
    const info = await stat(file)
    await disk.write(entry.id, original.text, original.version)
    assert.equal((await stat(file)).ino, info.ino)
    await disk.write(entry.id, raw + 'x', original.version)
    assert.equal((await stat(file)).mode & 0o777, info.mode & 0o777)
    await assert.rejects(disk.write(entry.id, 'old', original.version))
    assert.equal(await readFile(file, 'utf8'), raw + 'x')
    await link(file, join(dir, 'linked'))
    await assert.rejects(disk.write(entry.id, 'changed', (await disk.read(entry.id)).version))
    if (process.platform !== 'win32') {
        await rm(file)
        await symlink(join(dir, 'linked'), file)
        await assert.rejects(disk.read(entry.id))
        await assert.rejects(disk.grant(file))
    }
})
test('Workspace prefers unsaved content and excludes generated directories', async (t) => {
    const dir = await mkdtemp(join(tmpdir(), 'parande-'))
    t.after(() => rm(dir, { recursive: true, force: true }))
    await mkdir(join(dir, 'node_modules'))
    await writeFile(join(dir, 'node_modules', 'library.js'), 'needle')
    await writeFile(join(dir, 'first.ts'), 'not saved')
    await writeFile(join(dir, 'other.md'), 'Title\r\nneedle')
    const disk = new Disk()
    const root = await disk.grant(dir)
    const first = await disk.grant(join(dir, 'first.ts'))
    const find = (signal: AbortSignal) =>
        search(disk, [root], [{ id: first.id, name: first.name, text: 'Needle' }], 'needle', false, signal)
    const result = await find(new AbortController().signal)
    assert.deepEqual(
        result.hits.map((h) => h.line),
        [1, 2],
    )
    assert.equal((await find(AbortSignal.abort())).hits.length, 0)
})
test('Terminal handles fragmented escapes, limited history, alternate buffer and clipboard rejection', () => {
    const screen = new Screen()
    screen.resize(16, 4)
    for (const ch of '\x1b[31mred\x1b[0m\x1b]52;c;fake\x07!') screen.consume(ch)
    const line = () =>
        screen.lines[0]
            .map((cell) => cell.text)
            .join('')
            .trim()
    assert.equal(line(), 'red!')
    assert.ok(screen.lines[0][0].style.fg)
    screen.consume('\x1b[?1049hother')
    assert.equal(line(), 'other')
    screen.resize(19, 6)
    screen.consume('\x1b[?1049l')
    assert.equal(line(), 'red!')
    screen.consume('next\r\n'.repeat(1800))
    assert.equal(screen.history.length, 1500)
    assert.equal(keyData('c', true, false, false), '\x03')
    assert.equal(pasteData('a\r\nb', true), '\x1b[200~a\nb\x1b[201~')
    assert.throws(() => pasteData('\x1b[201~', true))
    for (let i = 0; i < 2500; i++) {
        if (i % 9 === 0) screen.resize(i % 48, i % 24)
        screen.consume('\x1b[' + i + ';2' + 'ABCDJHLM@PSurms'[i % 15] + '🐦')
        assert.ok(screen.x >= 0 && screen.y >= 0 && screen.x < screen.cols && screen.y < screen.rows)
        assert.ok(screen.lines.length === screen.rows && screen.lines.every((l) => l.length === screen.cols))
    }
})
test(
    'Interactive PTY in an isolated working directory',
    { skip: process.platform === 'win32', timeout: 15000 },
    async (t) => {
        const dir = await mkdtemp(join(tmpdir(), 'parande ; demo '))
        t.after(() => rm(dir, { recursive: true, force: true }))
        let out = '',
            status: number | undefined
        const shells = new Shells((_id, text, exit) => {
            out += text
            if (exit != null) status = exit
        })
        const env = { ...process.env }
        await writeFile(join(dir, '.zshrc'), '')
        Object.assign(process.env, {
            HOME: dir,
            ZDOTDIR: dir,
            HISTFILE: '/dev/null',
            PATH: '/usr/bin:/bin',
            PS1: '> ',
        })
        delete process.env.ENV
        delete process.env.BASH_ENV
        t.after(() => {
            shells.close()
            process.env = env
        })
        const { id } = shells.start(dir, 80, 24)
        const wait = async (fn: () => boolean) => {
            for (let i = 0; i < 175; i++) {
                if (fn()) return
                await new Promise((r) => setTimeout(r, 20))
            }
            assert.fail('Shell timeout: ' + out.slice(-300))
        }
        shells.input(id, 'pwd; test -t 0 && stty size\r')
        await wait(() => out.includes('24 80') && out.includes('parande ; demo'))
        shells.resize(id, 98, 32)
        shells.input(id, "stty size; printf 'JOB_%s\\n' READY; sleep 8\r")
        await wait(() => out.includes('32 98') && out.includes('JOB_READY'))
        shells.input(id, '\x03')
        await new Promise((r) => setTimeout(r, 100))
        shells.input(id, "printf 'END_%s\\n' OK; exit 7\r")
        await wait(() => status !== undefined)
        assert.equal(status, 7)
        assert.ok(out.includes('END_OK'))
    },
)

import { importRTF } from '../src/notebook/rtf.js'
test('RTF import keeps basic styles, Unicode, line breaks and inert markup', () => {
    const data = Buffer.from(
        '{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}{\\f1 Helvetica-Bold;}}\\f1\\fs40 Heading\\f0\\fs32\\par caf\\u233? <img>}',
    )
    const note = importRTF(data)
    assert.equal(note.text, 'Heading\ncafé <img>')
    assert.ok(note.html.includes('<b>Heading</b>') && !note.html.includes('<img>'))
    for (const bad of ['not RTF', '{\\rtf1 damaged', '{\\rtf1{\\pict data}}'])
        assert.throws(() => importRTF(Buffer.from(bad)))
})

import { indexLines } from '../src/editor/text.js'
import { regexScan, substitution } from '../src/workspace/pattern.js'
test('Sparse line checkpoints agree at newlines, block boundaries and EOF', () => {
    const sample = '🐦\n\nrow\n'.repeat(9000)
    const index = indexLines(sample)
    assert.equal(index.count, 27001)
    for (const line of [1, 2, 3, 255, 256, 257, 1024, 27001]) {
        const at = index.atLine(line)
        assert.deepEqual(index.position(at), { line, column: 1 })
        if (at) assert.equal(index.position(at - 1).line, line - 1)
    }
    assert.equal(index.atLine(50000), sample.length)
})
test('Multiline highlighting keeps the source intact', () => {
    for (const [lang, text] of [
        ['Markdown', '~~~ts\n# hello\n~~~'],
        ['Python', "'''let\n# comment\n'''"],
        ['Swift', '"""\n// hello\n"""'],
    ])
        assert.equal(highlight(text, lang), '<span class="str">' + text + '</span>')
})
test('Regex matches, captures, whole words, invalid patterns and zero-width bounds', () => {
    const hits = regexScan('🐦 abc12 ABC13 0abc17', '(abc)(\\d+)', { whole: true }, 10)
    assert.equal(hits.length, 2)
    assert.equal(hits[0].at, 3)
    assert.equal(substitution(hits[1], '$$$2-$1-$&'), '$13-ABC-ABC13')
    assert.equal(regexScan('a\nb\nc', '^', {}, 2).length, 2)
    assert.throws(() => regexScan('', '[', {}, 2))
})
test('Cocoa-style font tables, Unicode fallback, escaped newlines and metadata', () => {
    const note = importRTF(
        Buffer.from(
            '{\\rtf1\\ansi\\ansicpg1252\\cocoartf2761{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;\\f1\\fswiss\\fcharset0 Helvetica-Bold;}' +
                '{\\colortbl;\\red255\\green255\\blue255;}{\\*\\expandedcolortbl;;}\\pard\\f1\\fs40 Heading\\\n\\f0\\fs32 caf\\u233?\\tab \\ul value\\ulnone}',
        ),
    )
    assert.equal(note.text, 'Heading\ncafé\tvalue')
    assert.match(note.html, /<b>Heading/)
    assert.match(note.html, /<u>value<\/u>/)
})
