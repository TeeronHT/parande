import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { macFrame, MacFrameError } from './mac.js'
import { windowsCommand, windowsFrame } from './windows.js'

// A single outstanding request. A failed or malformed response retires the
// helper for this subscription. Only a fixed program, minimal environment and inherited pipes are used.
export class CounterSession {
    private child?: ReturnType<typeof spawn>
    private pending?: { resolve: (s: string) => void; reject: () => void }
    private failed = false
    private reason?: string
    get failure() {
        return this.reason
    }
    private fail(reason: string) {
        this.reason ??= reason
        this.stop()
    }
    get pid() {
        return this.child?.pid
    }
    private start() {
        const command =
            process.platform === 'win32'
                ? windowsCommand()
                : {
                      file: fileURLToPath(new URL('./monitor', import.meta.url)),
                      args: [],
                      cwd: undefined,
                      env: { LC_ALL: 'C' },
                  }
        const child = (this.child = spawn(command.file, command.args, {
            cwd: command.cwd,
            windowsHide: true,
            stdio: ['pipe', 'pipe', 'ignore'],
            env: command.env,
        }))
        let size = 0,
            chunks: Buffer[] = []
        const fail = (reason: string) => {
            if (this.child === child) this.fail(reason)
        }
        child.on('error', () => fail('helper launch failed')).on('close', () => fail('helper exited'))
        child.stdin.on('error', () => fail('helper input failed'))
        child.stdout
            .on('error', () => fail('helper output failed'))
            .on('data', (data: Buffer) => {
                if (this.child !== child) return
                size += data.length
                if (!this.pending) return fail('unexpected helper output')
                if (size > 2097153) return fail('helper frame exceeds 2 MiB')
                chunks.push(data)
                const end = data.indexOf(10)
                if (end < 0) return
                if (end !== data.length - 1) return fail('invalid helper framing')
                this.pending.resolve(Buffer.concat(chunks).toString('utf8'))
                this.pending = undefined
                size = 0
                chunks = []
            })
    }
    async read(signal: AbortSignal) {
        signal.throwIfAborted()
        if (this.failed || this.pending) throw Error('Monitor unavailable')
        const stop = () => this.stop()
        const timeout = setTimeout(() => this.fail('helper timed out'), process.platform === 'win32' ? 3500 : 900)
        signal.addEventListener('abort', stop, { once: true })
        try {
            if (!this.child) this.start()
            const parse = process.platform === 'win32' ? windowsFrame : macFrame
            return parse(
                await new Promise<string>((resolve, reject) => {
                    this.pending = { resolve, reject: () => reject(Error('Monitor unavailable')) }
                    this.child!.stdin!.write('1')
                }),
            )
        } catch (e) {
            if (signal.aborted) signal.throwIfAborted()
            this.fail(e instanceof MacFrameError ? e.message : 'helper read failed')
            throw Error(this.reason)
        } finally {
            clearTimeout(timeout)
            signal.removeEventListener('abort', stop)
        }
    }
    stop() {
        this.failed = true
        this.pending?.reject()
        this.pending = undefined
        this.child?.kill()
        this.child = undefined
    }
}
