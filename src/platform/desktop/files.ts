import { open, realpath, lstat, readdir, rename, unlink, mkdir } from 'node:fs/promises'
import { constants as flags } from 'node:fs'
import { basename, dirname, join, resolve, relative, sep } from 'node:path'
import { createHash, randomUUID } from 'node:crypto'
import { checkText, decode, filename, limit, type Entry } from '../../core/types.js'

const digest = (raw: Uint8Array) => createHash('sha256').update(raw).digest('hex')
const conflict = 'This file changed on disk. Save a copy to keep both versions.'
const key = (path: string) => (process.platform === 'win32' ? path.toLowerCase() : path)

// Only the main process can grant paths. The renderer gets opaque capabilities.
export class Disk {
    private granted = new Map<string, Entry>()
    private known = new Map<string, string>()
    constructor(private excluded: string[] = []) {}
    private async check(path: string) {
        const actual = await realpath(path)
        if (key(actual) !== key(resolve(path))) throw Error('A path changed or contains a symbolic link.')
        for (const base of this.excluded) {
            const rel = relative(base, actual)
            if (!rel || (!rel.startsWith('..' + sep) && rel !== '..' && !rel.includes(':')))
                throw Error('Private application directory.')
        }
        const info = await lstat(path)
        if (info.isSymbolicLink() || !(info.isFile() || info.isDirectory())) throw Error('Unsupported file type.')
        return info
    }
    async grant(path: string, parent?: string): Promise<Entry> {
        if ((await lstat(path)).isSymbolicLink()) throw Error('Open the original file instead of its link.')
        path = await realpath(path)
        const folder = (await this.check(path)).isDirectory()
        const id = this.known.get(key(path)) ?? randomUUID()
        const entry = {
            id,
            name: basename(path) || path,
            path,
            folder,
            parent: parent ?? this.granted.get(id)?.parent,
        }
        this.granted.set(id, entry)
        this.known.set(key(path), id)
        return entry
    }
    async access(id: string, folder?: boolean) {
        const item = this.granted.get(id)
        if (!item || (folder !== undefined && item.folder !== folder))
            throw Error('Choose a file or folder first.')
        if ((await this.check(item.path)).isDirectory() !== item.folder) throw Error('File type changed.')
        return item
    }
    async cwd(id: string) {
        const item = await this.access(id)
        return item.folder ? item.path : dirname(item.path)
    }
    async list(id: string) {
        const root = await this.access(id, true)
        const entries = await readdir(root.path, { withFileTypes: true })
        const out: Entry[] = []
        for (const e of entries) {
            if (!(e.isFile() || e.isDirectory()) || e.name === '.git') continue
            try {
                out.push(await this.grant(join(root.path, e.name), id))
            } catch {
                continue
            }
        }
        return out
    }
    async read(id: string) {
        const { path } = await this.access(id, false)
        const file = await open(path, flags.O_RDONLY | (flags.O_NOFOLLOW || 0) | (flags.O_NONBLOCK || 0))
        try {
            const stat = await file.stat()
            if (!stat.isFile() || stat.size > limit) throw Error('Expected a regular file up to 8 MiB.')
            const raw = Buffer.alloc(stat.size + 1)
            let n = 0
            while (n < raw.length) {
                const chunk = await file.read(raw, n, raw.length - n, null)
                if (!chunk.bytesRead) break
                n += chunk.bytesRead
            }
            if (n !== stat.size) throw Error(conflict)
            const bytes = raw.subarray(0, n)
            return { text: decode(bytes), version: digest(bytes) }
        } finally {
            await file.close()
        }
    }
    private writing = new Set<string>()
    async write(id: string, text: string, version: string) {
        if (this.writing.has(id)) throw Error('Already saving.')
        this.writing.add(id)
        try {
            checkText(text)
            const { path } = await this.access(id, false)
            const original = await this.read(id)
            if (original.version !== version) throw Error(conflict)
            if (original.text === text) return version
            const stat = await lstat(path)
            if (stat.nlink !== 1 || !(stat.mode & 0o222))
                throw Error('Read-only file or multiple hard links. Save a copy.')
            const temp = join(dirname(path), '.parande-' + randomUUID())
            const handle = await open(temp, 'wx', 0o600)
            try {
                try {
                    await handle.writeFile(text)
                    await handle.chmod(stat.mode & 0o777)
                    await handle.sync()
                } finally {
                    await handle.close()
                }
                if ((await this.read(id)).version !== version) throw Error(conflict)
                await rename(temp, path)
            } finally {
                await unlink(temp).catch(() => {})
            }
            return digest(Buffer.from(text))
        } finally {
            this.writing.delete(id)
        }
    }
    async create(id: string, name: string, folder: boolean) {
        const root = await this.access(id, true)
        const path = join(root.path, filename(name))
        if (folder) await mkdir(path)
        else await (await open(path, 'wx')).close()
        return this.grant(path, id)
    }
    async newFile(path: string, text: string) {
        checkText(text)
        const handle = await open(path, 'wx', 0o600)
        try {
            await handle.writeFile(text)
            await handle.sync()
        } finally {
            await handle.close()
        }
        return this.grant(path)
    }
}
