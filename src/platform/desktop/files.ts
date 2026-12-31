import { open, realpath, lstat, readdir, rename, unlink, mkdir, link, copyFile } from 'node:fs/promises'
import { constants as flags } from 'node:fs'
import { basename, dirname, join, resolve, relative, isAbsolute, sep } from 'node:path'
import { createHash, randomUUID } from 'node:crypto'
import { checkText, decode, filename, limit, type Entry, type Change, type Changed } from '../../core/types.js'

const digest = (raw: Uint8Array) => createHash('sha256').update(raw).digest('hex')
const conflict = 'This file changed on disk. Save a copy to keep both versions.'
const key = (path: string) => (process.platform === 'win32' ? path.toLowerCase() : path)

function inside(root: string, path: string) {
    const rel = relative(key(root), key(path))
    return rel === '' || (rel !== '..' && !rel.startsWith('..' + sep) && !isAbsolute(rel))
}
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
            if (!rel || (!rel.startsWith('..' + sep) && rel !== '..' && !isAbsolute(rel)))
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
    private changing = false
    async change(request: Change, trash: (path: string) => Promise<void>): Promise<Changed> {
        if (this.changing || this.writing.size) throw Error('Wait for pending filesystem operations.')
        this.changing = true
        try {
            const src = await this.access(request.id)
            const parent = dirname(src.path)
            if (parent === src.path || (src.folder && !src.parent))
                throw Error('Open the containing folder to manage this folder.')
            if (this.excluded.some((dir) => inside(src.path, dir)))
                throw Error('This folder contains private application data.')
            const affected = Array.from(this.granted.values()).filter((e) => inside(src.path, e.path))
            if (request.kind === 'trash') {
                await trash(src.path)
                for (const e of affected) {
                    this.granted.delete(e.id)
                    this.known.delete(key(e.path))
                }
                return { updates: [], removed: affected.map((e) => e.id) }
            }
            if (!['duplicate', 'move', 'rename'].includes(request.kind)) throw Error('Unknown operation.')
            const dir = request.kind === 'move' ? await this.access(request.destination!, true) : undefined
            const dest = join(dir?.path ?? parent, filename(request.kind === 'move' ? src.name : request.name!))
            if (inside(src.path, dest)) throw Error('Choose a different folder outside the source.')
            if (affected.some((e) => this.writing.has(e.id))) throw Error('Finish saving first.')
            const existing = await lstat(dest).catch((e) => {
                if (e.code === 'ENOENT') return undefined
                throw e
            })
            if (existing) throw Error('Destination already exists.')
            if (request.kind === 'duplicate') {
                // Exclusive creates prevent a copy from merging with an existing tree.
                const copy = async (from: string, to: string) => {
                    const s = await this.check(from)
                    if (s.isFile()) return copyFile(from, to, flags.COPYFILE_EXCL)
                    await mkdir(to, { mode: s.mode & 0o777 })
                    for (const name of await readdir(from)) await copy(join(from, name), join(to, name))
                }
                await copy(src.path, dest)
                return { updates: [], removed: [], created: await this.grant(dest, src.parent) }
            }
            if (!src.folder) {
                // link fails atomically if a competing writer has already created the target.
                await link(src.path, dest)
                try {
                    await unlink(src.path)
                } catch {
                    throw Error('Original kept. Check both paths before retrying.')
                }
            } else await rename(src.path, dest)
            const updates = affected.map((e) => {
                const path = join(dest, relative(src.path, e.path))
                const updated = {
                    ...e,
                    path,
                    name: basename(path),
                    parent: e.id === src.id ? (dir?.id ?? src.parent) : e.parent,
                }
                this.known.delete(key(e.path))
                this.known.set(key(path), e.id)
                this.granted.set(e.id, updated)
                return updated
            })
            return { updates, removed: [] }
        } finally {
            this.changing = false
        }
    }
    private writing = new Set<string>()
    async write(id: string, text: string, version: string) {
        if (this.changing || this.writing.has(id)) throw Error('Already saving.')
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
                const current = await this.check(path)
                if (
                    current.dev !== stat.dev ||
                    current.ino !== stat.ino ||
                    current.ctimeMs !== stat.ctimeMs ||
                    current.nlink !== 1
                )
                    throw Error(conflict)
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
        if (this.changing) throw Error('Wait for the move to finish.')
        const root = await this.access(id, true)
        const path = join(root.path, filename(name))
        if (folder) await mkdir(path)
        else await (await open(path, 'wx')).close()
        return this.grant(path, id)
    }
    async newFile(path: string, text: string) {
        checkText(text)
        const parent = await realpath(dirname(path))
        if (!(await this.check(parent)).isDirectory()) throw Error('Choose a folder.')
        path = join(parent, filename(basename(path)))
        if (this.excluded.some((dir) => inside(dir, path))) throw Error('Private application directory.')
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
