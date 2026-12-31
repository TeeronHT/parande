export type Note = {
    version?: string
    id: string
    title: string
    html: string
    text: string
    folder: boolean
    parent?: string
    trashed?: boolean
    time: number
}
export type Draft = { id: string; name: string; text: string; path: string }
const ready = new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open('parande-local', 1)
    request.onupgradeneeded = () => {
        for (const store of ['notes', 'drafts']) request.result.createObjectStore(store, { keyPath: 'id' })
    }
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
})
export async function records<T>(store: string): Promise<T[]> {
    const db = await ready
    return new Promise((resolve, reject) => {
        const request = db.transaction(store).objectStore(store).getAll()
        request.onerror = () => reject(request.error)
        request.onsuccess = () => resolve(request.result)
    })
}
export async function persist(store: string, item: Note | Draft | string) {
    const db = await ready
    return new Promise<void>((resolve, reject) => {
        const tx = db.transaction(store, 'readwrite')
        if (typeof item === 'string') tx.objectStore(store).delete(item)
        else tx.objectStore(store).put(item)
        tx.oncomplete = () => resolve()
        tx.onabort = () => reject(tx.error)
    })
}
export function makeNote(title = '', folder = false, parent?: string): Note {
    return { id: crypto.randomUUID(), title, html: '', text: '', folder, parent, time: Date.now() }
}
export function titleOf(note: Note) {
    return note.title || note.text.trim().split('\n')[0].slice(0, 70) || 'Untitled note'
}
// Rebuild only supported formatting. No pasted markup, links or event attributes.
export function safeNote(html: string) {
    const template = document.createElement('template')
    template.innerHTML = html
    function copy(node: Node, into: Node) {
        if (node.nodeType === 3) {
            into.appendChild(document.createTextNode(node.textContent ?? ''))
            return
        }
        if (!(node instanceof HTMLElement)) return
        const allowed = /^(B|I|U|STRONG|EM|P|DIV|BR|FONT|S|UL|OL|LI|SPAN)$/.test(node.tagName)
        const target = allowed ? into.appendChild(document.createElement(node.tagName)) : into
        if (node instanceof HTMLFontElement && /^[1-7]$/.test(node.size))
            (target as HTMLFontElement).size = node.size
        for (const child of node.childNodes) copy(child, target)
    }
    const out = document.createElement('div')
    for (const node of template.content.childNodes) copy(node, out)
    return out.innerHTML
}

// A per-record queue serializes rapid keystrokes in one tab. The comparison
// and write take place in one transaction, including across browser tabs.
const pending = new WeakMap<Note, Promise<void>>()
export function saveRecord(n: Note, onConflict: (prior: Note, copy: Note) => void) {
    const next = structuredClone(n)
    const previous = pending.get(n) ?? Promise.resolve()
    const task = previous
        .catch(() => {})
        .then(async () => {
            const db = await ready
            next.id = n.id
            next.version = crypto.randomUUID()
            return new Promise<void>((resolve, reject) => {
                const tx = db.transaction('notes', 'readwrite')
                const store = tx.objectStore('notes')
                const read = store.get(next.id)
                let prior: Note | undefined
                read.onsuccess = () => {
                    const existing = read.result as Note | undefined
                    if (existing && existing.version !== n.version) {
                        prior = existing
                        if (n.folder) {
                            tx.abort()
                            return
                        }
                        next.id = crypto.randomUUID()
                        delete next.parent
                        next.trashed = false
                        store.add(next)
                    } else store.put(next)
                }
                tx.oncomplete = () => {
                    n.version = next.version
                    if (prior) {
                        n.id = next.id
                        delete n.parent
                        n.trashed = false
                        onConflict(prior, n)
                    }
                    resolve()
                }
                tx.onabort = () => {
                    if (prior && n.folder) Object.assign(n, prior)
                    reject(tx.error ?? Error('Another tab updated this folder. Try again.'))
                }
            })
        })
    pending.set(n, task)
    return task
}
export async function importBatch(notes: Note[]) {
    const db = await ready
    return new Promise<void>((resolve, reject) => {
        const tx = db.transaction('notes', 'readwrite')
        for (const n of notes) tx.objectStore('notes').add(n)
        tx.oncomplete = () => resolve()
        tx.onabort = () => reject(tx.error)
    })
}
