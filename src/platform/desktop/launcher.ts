import { mkdtempSync, writeFileSync, watch, rmSync, constants } from 'node:fs'
import { open, readdir, unlink } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { delimiter, join, resolve, isAbsolute } from 'node:path'

// A private request directory avoids interpreting arbitrary terminal output as
// control messages. POSIX path arguments can contain whitespace and newlines.
const script =
    [
        '#!/bin/sh',
        'set -eu',
        'if [ "$#" -gt 0 ] && [ "$1" = "--" ]; then shift; fi',
        'if [ "$#" -eq 0 ]; then set -- .; fi',
        'if [ "$#" -gt 64 ]; then echo "open accepts up to 64 paths" >&2; exit 2; fi',
        'umask 077',
        'request=$(/usr/bin/mktemp "$PARANDE_OPEN/request.XXXXXXXXXX")',
        'trap \' /bin/rm -f "$request" \' EXIT',
        'printf "%s\\000" "$PWD" "$@" > "$request"',
        '/bin/mv "$request" "$request.ready"',
    ].join('\n') + '\n'

const powershell = [
    'function global:open {',
    '$a = @($args); if (!$a.Count) { $a = @(".") }',
    'if ($a.Count -gt 64) { throw "open accepts up to 64 paths" }',
    '$f = Join-Path $env:PARANDE_OPEN ("request." + [guid]::NewGuid().ToString("N"))',
    '$list = @($PWD.Path) + $a + @("")',
    '[IO.File]::WriteAllText($f,($list -join [char]0),[Text.UTF8Encoding]::new($false))',
    '[IO.File]::Move($f,($f+".ready"))',
    '}',
].join('\n')

export class Launcher {
    private dir = mkdtempSync(join(tmpdir(), 'parande-open-'))
    private watcher
    private busy = false
    private again = false
    private closed = false
    constructor(private receive: (paths: string[]) => Promise<void>) {
        if (process.platform !== 'win32') writeFileSync(join(this.dir, 'open'), script, { mode: 0o700 })
        this.watcher = watch(this.dir, () => void this.scan())
        this.watcher.on('error', () => this.close())
    }
    environment() {
        return { PARANDE_OPEN: this.dir, PATH: this.dir + delimiter + (process.env.PATH || '/usr/bin:/bin') }
    }
    args() {
        return process.platform === 'win32' ? ['-NoLogo', '-NoExit', '-Command', powershell] : ['-i']
    }
    private async scan() {
        if (this.closed) return
        if (this.busy) {
            this.again = true
            return
        }
        this.busy = true
        try {
            do {
                this.again = false
                const requests = await readdir(this.dir)
                for (const name of requests) {
                    if (!/^request\.[a-zA-Z0-9]+\.ready$/.test(name)) continue
                    const path = join(this.dir, name)
                    try {
                        const file = await open(
                            path,
                            constants.O_RDONLY | (constants.O_NOFOLLOW || 0) | (constants.O_NONBLOCK || 0),
                        )
                        let data: Buffer
                        try {
                            const stat = await file.stat()
                            if (!stat.isFile() || stat.nlink !== 1 || stat.size > 262144) continue
                            data = await file.readFile()
                        } finally {
                            await file.close()
                        }
                        const [cwd, ...paths] = new TextDecoder('utf-8', { fatal: true }).decode(data).split('\0')
                        if (!isAbsolute(cwd) || paths.pop() !== '' || paths.length > 64 || paths.some((p) => !p))
                            continue
                        if (!this.closed) await this.receive(paths.map((p) => resolve(cwd, p)))
                    } catch {
                        /* An incomplete or invalid request must not stop future opens. */
                    } finally {
                        await unlink(path).catch(() => {})
                    }
                }
            } while (this.again && !this.closed)
        } catch {
            /* The app can quit while a request is in flight. */
        } finally {
            this.busy = false
        }
    }
    close() {
        this.closed = true
        this.watcher.close()
        rmSync(this.dir, { force: true, recursive: true })
    }
}
