import { type Note, safeNote, importBatch, records } from './store.js'
import { notify, el } from '../interface/dom.js'

// Backups include trashed items and their original hierarchy. Restore always
// allocates new identities so importing twice never overwrites an active note.
export function unpack(data: string) {
    const backup = JSON.parse(data)
    if (backup?.format !== 'parande-notebook' || backup.version !== 1 || !Array.isArray(backup.notes))
        throw Error('Unsupported notebook format.')
    const parents = new Map<string, string | undefined>()
    const lookup = new Map<string, Note>()
    for (const item of backup.notes) {
        if (
            !item ||
            typeof item.id !== 'string' ||
            !item.id ||
            lookup.has(item.id) ||
            typeof item.folder !== 'boolean' ||
            typeof item.title !== 'string' ||
            typeof item.text !== 'string' ||
            typeof item.html !== 'string' ||
            !Number.isFinite(item.time) ||
            (item.parent !== undefined && typeof item.parent !== 'string') ||
            (item.trashed !== undefined && typeof item.trashed !== 'boolean')
        )
            throw Error('Invalid note record.')
        const n: Note = {
            id: crypto.randomUUID(),
            folder: item.folder,
            time: item.time,
            title: item.title,
            text: item.text,
            html: safeNote(item.html),
            trashed: item.trashed,
            version: crypto.randomUUID(),
        }
        parents.set(item.id, item.parent)
        lookup.set(item.id, n)
    }
    for (const item of backup.notes) {
        let p = item.parent
        for (let depth = 0; p !== undefined; depth++) {
            if (depth > 128 || !lookup.get(p)?.folder || p === item.id) throw Error('Invalid notebook hierarchy.')
            p = parents.get(p)
        }
        if (item.parent) lookup.get(item.id)!.parent = lookup.get(item.parent)!.id
    }
    return Array.from(lookup.values())
}
export function restoreArchive(refresh: (notes: Note[]) => void) {
    const file = el('input')
    file.type = 'file'
    file.accept = '.json'
    file.onchange = async () => {
        const data = file.files?.[0]
        if (!data) return
        if (data.size > 128 * 1024 * 1024) throw Error('This archive exceeds 128 MiB.')
        const notes = unpack(await data.text())
        if (!confirm('Import ' + notes.length + ' notebook items as new copies?')) return
        await importBatch(notes)
        refresh(notes)
        notify('Imported ' + notes.length + ' notebook items.')
    }
    file.click()
}
export async function exportArchive() {
    const notes = await records<Note>('notes')
    const data = JSON.stringify({ format: 'parande-notebook', version: 1, notes })
    if (new Blob([data]).size > 128 * 1024 * 1024) throw Error('This archive exceeds 128 MiB.')
    const name = 'parande-notebook-' + new Date().toISOString().slice(0, 10) + '.json'
    // Use the browser download manager in both hosts to avoid granting a path.
    const link = el('a')
    link.href = URL.createObjectURL(new Blob([data], { type: 'application/json' }))
    link.download = name
    link.click()
    setTimeout(() => URL.revokeObjectURL(link.href), 30000)
}
