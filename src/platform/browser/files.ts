import { type Entry, type Files, checkText, decode, filename, limit } from '../../core/types.js'
type FileRef = FileSystemFileHandle
type Folder = FileSystemDirectoryHandle & { values(): AsyncIterableIterator<FileSystemHandle> }
type Pickers = {
    showDirectoryPicker?: () => Promise<Folder>
    showOpenFilePicker?: (options: { multiple: boolean }) => Promise<FileRef[]>
    showSaveFilePicker?: (options: { suggestedName: string }) => Promise<FileRef>
}
const picker = window as Window & Pickers
function download(name: string, text: string) {
    const a = document.createElement('a')
    a.download = name
    a.href = URL.createObjectURL(new Blob([text], { type: 'text/plain' }))
    a.click()
    setTimeout(() => URL.revokeObjectURL(a.href), 3000)
}
export class WebFiles implements Files {
    private handles = new Map<string, FileSystemHandle | File>()
    private entries = new Map<string, Entry>()
    private async grant(handle: FileSystemHandle | File, parent?: string) {
        const path = (parent ? this.entries.get(parent)!.path + '/' : '') + handle.name
        for (const [id, e] of this.entries) {
            const old = this.handles.get(id)!
            if (
                e.name === handle.name &&
                !(old instanceof File) &&
                !(handle instanceof File) &&
                (await old.isSameEntry(handle))
            )
                return e
        }
        const id = crypto.randomUUID()
        const e = {
            id,
            path,
            name: handle.name,
            parent,
            folder: !(handle instanceof File) && handle.kind === 'directory',
        }
        this.handles.set(id, handle)
        this.entries.set(id, e)
        return e
    }
    async pick(folder: boolean) {
        if (folder) {
            if (!picker.showDirectoryPicker)
                throw Error('Folder access needs a Chromium browser or the desktop app.')
            return [await this.grant(await picker.showDirectoryPicker())]
        }
        if (picker.showOpenFilePicker)
            return Promise.all((await picker.showOpenFilePicker({ multiple: true })).map((h) => this.grant(h)))
        const input = document.createElement('input')
        input.type = 'file'
        input.multiple = true
        const files = await new Promise<File[]>((resolve) => {
            input.onchange = () => resolve(Array.from(input.files ?? []))
            input.oncancel = () => resolve([])
            input.click()
        })
        return Promise.all(files.map((f) => this.grant(f)))
    }
    async list(id: string) {
        const out: Entry[] = []
        for await (const h of (this.handles.get(id) as Folder).values()) {
            if (h.name !== '.git') out.push(await this.grant(h, id))
        }
        return out
    }
    async read(id: string) {
        const handle = this.handles.get(id) as FileRef | File
        const file = handle instanceof File ? handle : await handle.getFile()
        if (file.size > limit) throw Error('File exceeds 8 MiB.')
        const buf = await file.arrayBuffer()
        return {
            text: decode(new Uint8Array(buf)),
            version: Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', buf))).join('-'),
        }
    }
    async write(id: string, text: string, version: string) {
        checkText(text)
        const handle = this.handles.get(id) as FileRef | File
        if (handle instanceof File) throw Error('Use Save As to download a copy.')
        const old = await this.read(id)
        if (old.version !== version) throw Error('File changed on disk. Save a copy.')
        if (old.text === text) return version
        const writer = await handle.createWritable()
        try {
            await writer.write(text)
            if ((await this.read(id)).version !== version) throw Error('File changed during save.')
            await writer.close()
        } catch (error) {
            await writer.abort().catch(() => {})
            throw error
        }
        return (await this.read(id)).version
    }
    async create(parent: string, name: string, folder: boolean) {
        filename(name)
        const dir = this.handles.get(parent) as Folder
        if ((await this.list(parent)).some((e) => e.name === name)) throw Error('Name already exists.')
        return this.grant(
            folder
                ? await dir.getDirectoryHandle(name, { create: true })
                : await dir.getFileHandle(name, { create: true }),
            parent,
        )
    }
    async saveAs(name: string, text: string) {
        checkText(text)
        if (!picker.showSaveFilePicker) {
            download(name, text)
            return
        }
        const handle = await picker.showSaveFilePicker({ suggestedName: name })
        if ((await handle.getFile()).size) throw Error('Choose an empty or new file to save a copy.')
        const entry = await this.grant(handle)
        await this.write(entry.id, text, (await this.read(entry.id)).version)
        return entry
    }
}
