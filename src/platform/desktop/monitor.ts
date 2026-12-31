import { lstat, readFile, writeFile, rename } from 'node:fs/promises'
import type { Disk } from './files.js'
import type { Entry } from '../../core/types.js'

// Poll the selected paths rather than recursively watching entire roots.
// Inode changes also catch editors that save by replacing the original file.
export class Monitor {
    private last = new Map<string, string>()
    private timer?: NodeJS.Timeout
    private busy = false
    constructor(
        private disk: Disk,
        private report: (ids: string[]) => void,
    ) {}
    subscribe(ids: string[]) {
        if (!Array.isArray(ids)) return
        const next = new Set(ids.slice(0, 256))
        for (const id of this.last.keys()) if (!next.has(id)) this.last.delete(id)
        for (const id of next) if (!this.last.has(id)) this.last.set(id, '')
        if (!this.last.size) {
            this.close()
            return
        }
        if (!this.timer) this.timer = setInterval(() => void this.check(), 1000)
        void this.check()
    }
    async check() {
        if (this.busy) return
        this.busy = true
        const changed: string[] = []
        try {
            for (const [id, old] of Array.from(this.last)) {
                let stamp = 'missing'
                try {
                    const e = await this.disk.access(id)
                    const s = await lstat(e.path, { bigint: true })
                    stamp = [s.dev, s.ino, s.size, s.mtimeNs, s.ctimeNs].join('-')
                } catch {}
                if (!this.last.has(id)) continue
                if (old && old !== stamp) changed.push(id)
                this.last.set(id, stamp)
            }
        } finally {
            this.busy = false
        }
        if (changed.length) this.report(changed)
    }
    close() {
        if (this.timer) clearInterval(this.timer)
        this.timer = undefined
        this.last.clear()
    }
}

export class Recent {
    private chain = Promise.resolve()
    constructor(
        private disk: Disk,
        private path: string,
    ) {}
    run(action: string, id?: string) {
        const task = this.chain.then(async () => {
            let paths: string[] = []
            try {
                const list = JSON.parse(await readFile(this.path, 'utf8'))
                if (Array.isArray(list)) paths = list.filter((p) => typeof p === 'string').slice(0, 24)
            } catch {}
            if (action === 'list') {
                const entries: Entry[] = []
                for (const p of paths)
                    try {
                        entries.push(await this.disk.grant(p))
                    } catch {}
                return entries
            }
            if (action === 'add' && id) {
                const entry = await this.disk.access(id)
                paths = [entry.path, ...paths.filter((p) => p !== entry.path)].slice(0, 24)
            } else if (action === 'clear') paths = []
            else throw Error('Unknown recent file action.')
            await writeFile(this.path + '.tmp', JSON.stringify(paths), { mode: 0o600 })
            await rename(this.path + '.tmp', this.path)
            return []
        })
        this.chain = task.then(
            () => {},
            () => {},
        )
        return task
    }
}
