import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { macFrame } from './mac.js'
import { windowsCommand, windowsFrame } from './windows.js'

// A single outstanding request. A failed or malformed response retires the
// helper for this subscription. Only a fixed program, minimal environment and inherited pipes are used.
export class CounterSession {
    private child?: ReturnType<typeof spawn>
    private pending?: { resolve: (s: string) => void; reject: () => void }
    private failed = false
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
        const fail = () => {
            if (this.child === child) this.stop()
        }
        child.on('error', fail).on('close', fail)
        child.stdin.on('error', fail)
        child.stdout.on('error', fail).on('data', (data: Buffer) => {
            if (this.child !== child) return
            size += data.length
            if (!this.pending || size > 2097153) return fail()
            chunks.push(data)
            const end = data.indexOf(10)
            if (end < 0) return
            if (end !== data.length - 1) return fail()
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
        const timeout = setTimeout(stop, process.platform === 'win32' ? 3500 : 900)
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
            this.stop()
            throw e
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
