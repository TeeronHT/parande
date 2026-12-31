import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readFile, writeFile, rm, mkdir, rename, realpath } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Disk } from '../src/platform/desktop/files.js'
import { Recent, Monitor } from '../src/platform/desktop/monitor.js'
import { Launcher } from '../src/platform/desktop/launcher.js'
import { Shells } from '../src/platform/desktop/shell.js'

test('Directory operations preserve open descendant IDs, reject collisions and cycles, and invoke Trash', async (t) => {
    const path = await mkdtemp(join(tmpdir(), 'parande-'))
    t.after(() => rm(path, { force: true, recursive: true }))
    const disk = new Disk()
    const root = await disk.grant(path)
    const dir = await disk.create(root.id, 'notes', true)
    const sub = await disk.create(dir.id, 'sub', true)
    const other = await disk.create(root.id, 'other', true)
    const file = await disk.create(sub.id, 'file.ts', false)
    await writeFile(file.path, 'original')
    const trash = async (from: string) => rename(from, join(path, 'mockTrash'))
    await assert.rejects(disk.change({ kind: 'move', id: dir.id, destination: sub.id }, trash))
    await assert.rejects(disk.change({ kind: 'rename', id: dir.id, name: 'other' }, trash))
    await assert.rejects(disk.change({ kind: 'trash', id: root.id }, trash))
    await assert.rejects(disk.change({ kind: 'duplicate', id: file.id, name: '../bad' }, trash))
    const copy = await disk.change({ kind: 'duplicate', id: dir.id, name: 'copy' }, trash)
    assert.equal(await readFile(join(copy.created!.path, 'sub', 'file.ts'), 'utf8'), 'original')
    await disk.change({ kind: 'move', id: dir.id, destination: other.id }, trash)
    const updated = await disk.change({ kind: 'rename', id: file.id, name: 'new.md' }, trash)
    assert.equal(updated.updates[0].path, join(other.path, 'notes', 'sub', 'new.md'))
    assert.equal((await disk.read(file.id)).text, 'original')
    const changes = await disk.change({ kind: 'trash', id: dir.id }, trash)
    assert.equal(changes.removed.length, 3)
    await assert.rejects(disk.read(file.id))
    assert.equal(await readFile(join(path, 'mockTrash', 'sub', 'new.md'), 'utf8'), 'original')
})
test('Recent items persist across new grants, monitor detects replacement and deletion', async (t) => {
    const path = await mkdtemp(join(tmpdir(), 'parande-'))
    t.after(() => rm(path, { force: true, recursive: true }))
    const disk = new Disk(),
        history = new Recent(disk, join(path, 'recent.json'))
    const file = await disk.newFile(join(path, 'file.ts'), 'abc')
    await history.run('add', file.id)
    await history.run('add', file.id)
    const again = new Recent(new Disk(), join(path, 'recent.json'))
    assert.equal((await again.run('list')).length, 1)
    await history.run('clear')
    assert.deepEqual(await again.run('list'), [])
    const changed: string[] = []
    const monitor = new Monitor(disk, (ids) => changed.push(...ids))
    t.after(() => monitor.close())
    monitor.subscribe([file.id])
    await new Promise((r) => setTimeout(r, 100))
    await writeFile(join(path, 'replacement'), 'abc')
    await rename(join(path, 'replacement'), file.path)
    await monitor.check()
    await rm(file.path)
    await monitor.check()
    assert.deepEqual(changed, [file.id, file.id])
})
test(
    'Shell-local open handles cd, quoted filenames, glob expansion, absolute paths and directories',
    { skip: process.platform === 'win32', timeout: 10000 },
    async (t) => {
        const home = await realpath(await mkdtemp(join(tmpdir(), 'parande home-')))
        const sub = join(home, 'folder')
        await mkdir(sub)
        for (const name of ['one two.txt', 'alpha.ts', 'bravo.ts', 'a; literal'])
            await writeFile(join(sub, name), 'ok')
        await writeFile(join(home, '.zshrc'), 'PROMPT="ready> "')
        const env = { ...process.env }
        Object.assign(process.env, {
            HOME: home,
            ZDOTDIR: home,
            PS1: 'ready> ',
            PATH: '/bin:/usr/bin',
            HISTFILE: '/dev/null',
        })
        const paths: string[][] = []
        const launcher = new Launcher(async (request) => {
            paths.push(request)
        })
        let data = ''
        const shell = new Shells((_id, out) => (data += out), launcher)
        t.after(async () => {
            shell.close()
            launcher.close()
            process.env = env
            await rm(home, { recursive: true, force: true })
        })
        const { id } = shell.start(home, 90, 24)
        async function until(check: () => boolean) {
            for (let i = 0; i < 100; i++) {
                if (check()) return
                await new Promise((r) => setTimeout(r, 30))
            }
            assert.fail('Timed out waiting for the terminal command')
        }
        await until(() => data.includes('ready>'))
        shell.input(id, "cd folder && open 'one two.txt' *.ts 'a; literal' \"$HOME/.zshrc\"\r")
        await until(() => paths.length === 1)
        assert.deepEqual(paths[0], [
            join(sub, 'one two.txt'),
            join(sub, 'alpha.ts'),
            join(sub, 'bravo.ts'),
            join(sub, 'a; literal'),
            join(home, '.zshrc'),
        ])
        shell.input(id, 'open .\r')
        await until(() => paths.length === 2)
        assert.deepEqual(paths[1], [sub])
    },
)

import { Screen, keyData } from '../src/terminal/screen.js'
test('Wide cells, joined glyphs, modifiers and bounded scrollback', () => {
    const grid = new Screen()
    grid.consume('界e\u0301👩🏽\u200d')
    grid.consume('💻🇨🇦')
    assert.equal(grid.x, 7)
    assert.deepEqual(
        grid.lines[0].slice(0, 7).map((c) => c.text),
        ['界', '', 'é', '👩🏽‍💻', '', '🇨🇦', ''],
    )
    assert.equal(keyData('F12', false, false, false), '\x1b[24~')
    assert.equal(keyData('ArrowLeft', true, false, false), '\x1b[1;5D')
    grid.consume('message\r\n'.repeat(5000))
    assert.equal(grid.history.length, 1500)
})

test(
    'Unix PTY integration with Vim, less, job control and sustained output',
    { skip: process.env.PARANDE_PTY_TEST !== '1' || process.platform === 'win32', timeout: 30000 },
    async (t) => {
        const home = await mkdtemp(join(tmpdir(), 'parande-pty-'))
        const env = { ...process.env }
        await writeFile(join(home, '.zshrc'), 'PROMPT="ready> "')
        await writeFile(join(home, 'sample.txt'), 'example line\n'.repeat(300))
        Object.assign(process.env, {
            HOME: home,
            ZDOTDIR: home,
            PS1: 'ready> ',
            PATH: '/bin:/usr/bin',
            HISTFILE: '/dev/null',
            LESS: '',
            LC_ALL: 'C',
        })
        let data = ''
        const screen = new Screen((s) => shell.input(id, s))
        const shell = new Shells(
            (key, out) => {
                screen.consume(out)
                data = (data + out).slice(-20000)
                if (out) setTimeout(() => shell.received(key, out.length), 20)
            },
            undefined,
            true,
        )
        t.after(async () => {
            shell.close()
            process.env = env
            await rm(home, { recursive: true, force: true })
        })
        const { id } = shell.start(home, 80, 24)
        const send = (s: string) => shell.input(id, s)
        const pause = (ms: number) => new Promise((r) => setTimeout(r, ms))
        async function until(check: () => boolean) {
            for (let i = 0; i < 200; i++) {
                if (check()) return
                await pause(20)
            }
            assert.fail(JSON.stringify(data.slice(-180)))
        }
        await until(() => data.includes('ready>'))
        for (const [command, quit] of [
            ['vi -Nu NONE -n -i NONE sample.txt', ':q!\r'],
            ['less -+F sample.txt', 'q'],
        ]) {
            send(command + '\r')
            await until(
                () =>
                    screen.alternate &&
                    screen.lines.some((l) =>
                        l
                            .map((c) => c.text)
                            .join('')
                            .includes('example line'),
                    ),
            )
            send(quit)
            await until(() => !screen.alternate)
        }
        send('sleep 15\r')
        await pause(200)
        send('\x1a')
        await until(() => /suspended|stopped/i.test(data))
        send('fg\r')
        await pause(200)
        send('\x03')
        await pause(100)
        send("awk 'BEGIN {for(i=0;i<25000;i++) print i, \"sample output\"}'; printf 'FINISHED_%s\\n' OK\r")
        await until(() => data.includes('FINISHED_OK'))
        assert.equal(screen.history.length, 1500)
        assert.match(data, /24999 sample output/)
    },
)
