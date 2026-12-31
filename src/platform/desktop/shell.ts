import type { Launcher } from './launcher.js'
import { createRequire } from 'node:module'
import { randomUUID } from 'node:crypto'
import { existsSync } from 'node:fs'
import { basename } from 'node:path'
import type { IPty } from 'node-pty'

function size(n: number, max: number) {
    if (!Number.isInteger(n)) throw Error('Invalid terminal size.')
    return Math.max(2, Math.min(n, max))
}

export class Shells {
    private sessions = new Map<string, IPty>()
    private outstanding = new Map<string, number>()
    received(id: string, n: number) {
        const pending = this.outstanding.get(id)
        if (!pending || !Number.isSafeInteger(n) || n <= 0 || n > pending) return
        this.outstanding.set(id, pending - n)
        if (pending >= 65536 && pending - n < 65536) this.sessions.get(id)?.resume()
    }
    constructor(
        private output: (id: string, data: string, exit?: number) => void,
        private launcher?: Launcher,
        private flow = false,
    ) {}
    start(cwd: string, cols: number, rows: number) {
        if (this.sessions.size >= 6) throw Error('Close a terminal first.')
        const shell =
            process.platform === 'win32'
                ? (process.env.SystemRoot || 'C:\\Windows') + '\\System32\\WindowsPowerShell\\v1.0\\powershell.exe'
                : existsSync('/bin/zsh')
                  ? '/bin/zsh'
                  : existsSync('/bin/bash')
                    ? '/bin/bash'
                    : '/bin/sh'
        const pty = createRequire(import.meta.url)('node-pty') as typeof import('node-pty')
        const id = randomUUID()
        const env = {
            ...process.env,
            ...this.launcher?.environment(),
            TERM: 'xterm-256color',
            TERM_PROGRAM: 'Parande',
            PWD: cwd,
            SHELL: shell,
        }
        for (const k of ['ELECTRON_RUN_AS_NODE', 'NODE_OPTIONS', 'OLDPWD', 'LINES', 'COLUMNS', 'TERM_SESSION_ID'])
            Reflect.deleteProperty(env, k)
        const term = pty.spawn(
            shell,
            this.launcher?.args() ?? (process.platform === 'win32' ? ['-NoLogo'] : ['-i']),
            {
                name: 'xterm-256color',
                cwd,
                cols: size(cols, 500),
                rows: size(rows, 200),
                env,
            },
        )
        this.sessions.set(id, term)
        let queue = '',
            timer: NodeJS.Timeout | undefined
        const flush = () => {
            if (timer) clearTimeout(timer)
            timer = undefined
            if (queue && this.flow && this.sessions.has(id)) {
                const n = (this.outstanding.get(id) ?? 0) + queue.length
                this.outstanding.set(id, n)
                if (n >= 262144) term.pause()
            }
            if (queue) this.output(id, queue)
            queue = ''
        }
        term.onData((chunk) => {
            queue += chunk
            if (queue.length >= 65536) flush()
            else timer ??= setTimeout(flush, 16)
        })
        term.onExit(({ exitCode }) => {
            this.sessions.delete(id)
            this.outstanding.delete(id)
            flush()
            this.output(id, '', exitCode)
        })
        return { id, shell: basename(shell) }
    }
    input(id: string, text: string) {
        if (typeof text === 'string' && text.length <= 65536) this.sessions.get(id)?.write(text)
    }
    resize(id: string, cols: number, rows: number) {
        this.sessions.get(id)?.resize(size(cols, 500), size(rows, 200))
    }
    stop(id: string) {
        const term = this.sessions.get(id)
        if (!term) return
        term.kill()
        if (process.platform !== 'win32')
            setTimeout(() => {
                if (this.sessions.get(id) === term) term.kill('SIGKILL')
            }, 1200).unref()
    }
    close() {
        for (const id of this.sessions.keys()) this.stop(id)
    }
}
