import { modelsView } from './models.js'
import { machineView } from './machines.js'
import { choose, navigation, beneath, fileActions } from './explorer.js'
import type { Change } from '../core/types.js'
import { documentFind } from './find.js'
import { importRTF } from '../notebook/rtf.js'
import { $, input, select, el, icon, buttons, menu, ask, drag, notify } from './dom.js'
import type { Entry, Files, Source } from '../core/types.js'
import { WebFiles } from '../platform/browser/files.js'
import { exportArchive, restoreArchive } from '../notebook/archive.js'
import { saveRecord, records, makeNote, titleOf, persist, type Note, type Draft } from '../notebook/store.js'
import { splitText, joinText } from '../editor/text.js'
import { view } from '../editor/view.js'
import { terminal } from '../terminal/panel.js'
import { defaults, search, sorted, type Indexed } from '../workspace/search.js'

const files: Files = window.parande ?? new WebFiles()
const notebook = new Map<string, Note>()
const roots: Entry[] = []
const children = new Map<string, Entry[]>()
const expanded = new Set(['notes', 'folders'])
const recovery = new Map<string, Draft>()
type Doc = {
    conflict?: string
    id: string
    name: string
    note?: Note
    file?: Entry
    source: Source
    base: ReturnType<typeof splitText>
    view: ReturnType<typeof view>
    dirty: boolean
    saving: boolean
    revision: number
    failed?: boolean
    task?: Promise<void>
    draft: string
}
const docs = new Map<string, Doc>()
const history: string[] = [],
    forward: string[] = [],
    closed: Pick<Doc, 'file' | 'note'>[] = []
let active: Doc | undefined, selected: Entry | undefined
let mode = 'explore'
let controller: AbortController | undefined
let zoom = Number(localStorage.getItem('zoom')) || 100
const tree = $('tree'),
    tabs = $('tabs')
buttons()
const machine = machineView()
const models = modelsView(
    () => {
        if (mode === 'models') renderTree()
    },
    (pid) => {
        showMachine()
        machine.worker(pid)
    },
)
const machineID = 'view:local-machine',
    modelsID = 'view:models'
let lastDoc: Doc | undefined
$('machines').hidden = $('models').hidden = !window.parande
$('machines').onclick = () => showMachine()
$('deploymentStatus').onclick = () => {
    showModels()
    models.console()
}
$('models').onclick = () => showModels()
function currentID() {
    return machine.active ? machineID : models.active ? modelsID : active?.id
}
function showTool(target: 'models' | 'machines', record: boolean) {
    const current = currentID()
    if (record && current && current !== (target === 'models' ? modelsID : machineID)) {
        history.push(current)
        forward.length = 0
    }
    if (active) {
        lastDoc = active
        active.view.root.hidden = true
        active = undefined
    }
    $('find').hidden = true
    $('documents').hidden = true
    if (target === 'models') {
        if (machine.active) machine.hide()
        models.show()
    } else {
        if (models.active) models.hide()
        machine.show()
    }
    setMode(target)
    tabBar()
}
function showModels(record = true) {
    showTool('models', record)
}
function showMachine(record = true) {
    showTool('machines', record)
}
function closeTool(target: 'models' | 'machines') {
    const view = target === 'models' ? models : machine
    const visible = view.active
    view.close()
    if (mode === target) setMode('explore')
    if (!visible) {
        tabBar()
        return
    }
    const previous = history.at(-1)
    if (models.opened && (previous === modelsID || !docs.size)) showModels(false)
    else if (machine.opened && (previous === machineID || !docs.size)) showMachine(false)
    else {
        $('documents').hidden = false
        activate(lastDoc && docs.has(lastDoc.id) ? lastDoc : Array.from(docs.values()).at(-1), false)
    }
}
function closeMachine() {
    closeTool('machines')
}
function closeModels() {
    if (models.canClose()) closeTool('models')
}
const { locate, find, dismiss } = documentFind(() => active)
const panel = terminal(
    () => selected?.id ?? active?.file?.id ?? roots.find((f) => f.folder)?.id,
    () => (machine.active ? machine.filter() : models.active ? models.focus() : active?.view.focus()),
)
$('platform').textContent = window.parande ? 'Local' : 'Browser'
$('toggleTerm').title = $('term').title = window.parande
    ? 'Toggle terminal (Control + backtick)'
    : 'Local terminal requires Parande Desktop'
function settings() {
    document.body.dataset.theme = select('theme').value
    document.body.style.setProperty('--tab', select('width').value)
    document.body.style.setProperty('--scale', String(zoom / 100))
    $('zoomReset').textContent = zoom + '%'
    active?.view.paint()
}
for (const id of ['theme', 'width', 'wrap', 'spaces', 'numbers', 'pairs', 'colors', 'restore']) {
    const e = input(id),
        stored = localStorage.getItem(id)
    if (e.type === 'checkbox') e.checked = stored === null ? id !== 'wrap' : stored === 'true'
    else if (stored) e.value = stored
    e.onchange = () => {
        localStorage.setItem(id, e.type === 'checkbox' ? String(e.checked) : e.value)
        settings()
    }
}
settings()
function scale(amount: number) {
    zoom = amount === 0 ? 100 : Math.min(175, Math.max(75, zoom + amount))
    localStorage.setItem('zoom', String(zoom))
    settings()
}
$('zoomReset').onclick = () => scale(0)
$('settings').onclick = () => $<HTMLDialogElement>('prefs').showModal()
drag('sizer', (e) =>
    document.body.style.setProperty('--side', Math.max(200, Math.min(480, e.clientX - 47)) + 'px'),
)
new ResizeObserver(() => active?.view.paint()).observe($('documents'))
function position() {
    if (machine.active || models.active) {
        $('status').textContent = models.active ? 'Local runtime' : 'Read only'
        $('language').textContent = models.active ? 'Models' : 'Machines'
        $('encoding').textContent = $('position').textContent = ''
        return
    }
    const d = active
    $('status').textContent = !d
        ? ''
        : d.saving
          ? 'Saving…'
          : d.conflict
            ? d.conflict
            : d.dirty
              ? 'Unsaved'
              : d.note
                ? 'Saved'
                : d.file
                  ? 'Saved'
                  : 'New file'
    $('language').textContent = d ? (d.note ? 'Note' : d.view.lang) : ''
    $('encoding').textContent = d && !d.note ? 'UTF-8' + (d.base.bom ? ' BOM' : '') + '   ' + d.base.label : ''
    const pos = $('position')
    if (!d) {
        pos.textContent = ''
        return
    }
    if (d.note) {
        const text = d.note.text.trim()
        pos.textContent = (text ? text.split(/\s+/u).length : 0) + ' words'
        if (d.view.root.contains(getSelection()?.anchorNode ?? null)) {
            select('size').value = document.queryCommandValue('fontSize') || '3'
            for (const button of document.querySelectorAll<HTMLElement>('[data-format]'))
                button.classList.toggle('on', document.queryCommandState(button.dataset.format!))
        }
    } else {
        const a = d.view.area
        const { line, column } = d.view.lineIndex().position(a.selectionStart)
        pos.textContent = 'Ln ' + line + ', Col ' + column
    }
}
document.addEventListener('selectionchange', position)
function tabBar() {
    watchWorkspace()
    localStorage.setItem(
        'tabs',
        JSON.stringify(
            input('restore').checked
                ? Array.from(docs.values())
                      .filter((d) => d.note)
                      .map((d) => d.id)
                : [],
        ),
    )
    tabs.replaceChildren()
    for (const d of docs.values()) {
        const t = el('div', 'tab' + (d === active ? ' active' : '') + (d.note ? ' note' : ''))
        t.title = d.file?.path ?? d.name
        t.append(icon(d.note ? 'note' : 'code'), el('span', '', d.name))
        const x = el('button', d.dirty ? 'dirty' : '')
        x.title = 'Close ' + d.name
        x.append(icon('close'))
        x.onclick = (e) => {
            e.stopPropagation()
            void closeDoc(d)
        }
        t.onclick = () => activate(d)
        t.onauxclick = (e) => {
            if (e.button === 1) void closeDoc(d)
        }
        t.append(x)
        tabs.append(t)
    }
    if (machine.opened) tabs.append(machine.tab(() => showMachine(), closeMachine))
    if (models.opened) tabs.append(models.tab(() => showModels(), closeModels))
    $('zoomReset').hidden = machine.active || models.active
    tabs.querySelector('.active')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    $('blank').hidden = !!active || machine.active || models.active
    $('format').hidden = !active?.note
    $('back').toggleAttribute('disabled', !history.length)
    $('forward').toggleAttribute('disabled', !forward.length)
    position()
}
tabs.onwheel = (e) => {
    tabs.scrollLeft += e.deltaY
}
function activate(d?: Doc, record = true) {
    if (machine.active || models.active) {
        if (record) {
            history.push(machine.active ? machineID : modelsID)
            forward.length = 0
        }
        if (machine.active) machine.hide()
        else models.hide()
        $('documents').hidden = false
        if (mode === 'machines' || mode === 'models') setMode('explore')
    }
    if (active && active !== d) {
        active.view.root.hidden = true
        if (record) {
            history.push(active.id)
            forward.length = 0
        }
    }
    $('find').hidden = true
    active = d
    selected = d?.file
    if (d) {
        d.view.root.hidden = false
        localStorage.setItem('last', d.id)
    }
    tabBar()
    d?.view.paint()
    d?.view.focus()
    if (!['search', 'quick'].includes(mode)) renderTree()
}
function navigate(back: boolean) {
    const from = back ? history : forward,
        to = back ? forward : history
    while (from.length) {
        const id = from.pop()!
        const current = currentID()
        if (
            (id === machineID && machine.opened && !machine.active) ||
            (id === modelsID && models.opened && !models.active)
        ) {
            if (current) to.push(current)
            if (id === machineID) showMachine(false)
            else showModels(false)
            return
        }
        const d = docs.get(id)
        if (d && d !== active) {
            if (current) to.push(current)
            activate(d, false)
            return
        }
    }
    tabBar()
}
$('back').onclick = () => navigate(true)
$('forward').onclick = () => navigate(false)
function raw(d: Doc) {
    return joinText(d.base, d.view.value())
}
function saveNote(note: Note) {
    return saveRecord(note, (prior, copy) => {
        notebook.set(prior.id, prior)
        notebook.set(copy.id, copy)
        const d = docs.get(prior.id)
        if (d) {
            docs.delete(prior.id)
            d.id = copy.id
            docs.set(copy.id, d)
            if (active === d) localStorage.setItem('last', copy.id)
        }
        notify('This note changed in another tab. Both versions were kept. Your tab is editing a new copy.')
        renderTree()
        tabBar()
    })
}
async function backup() {
    await Promise.all(Array.from(docs.values()).map((d) => d.task))
    if (Array.from(docs.values()).some((d) => d.note && (d.failed || d.saving)))
        throw Error('Save changes before exporting the notebook.')
    await exportArchive()
}
function restoreBackup() {
    restoreArchive((notes) => {
        for (const n of notes) notebook.set(n.id, n)
        expanded.add('notes')
        setMode('notes')
    })
}
function checkpoint(d: Doc) {
    const revision = ++d.revision
    const task = d.note
        ? saveNote(d.note)
        : persist(
              'drafts',
              d.dirty ? { id: d.draft, name: d.name, text: raw(d), path: d.file?.path ?? '' } : d.draft,
          )
    if (d.note) d.saving = true
    d.task = task
        .then(() => {
            if (d.revision !== revision) return
            d.failed = false
            if (d.note) {
                d.dirty = false
                d.saving = false
                tabBar()
            }
        })
        .catch((e) => {
            if (d.revision !== revision) return
            d.failed = true
            d.saving = false
            notify(e)
            position()
        })
}
function changed(d: Doc) {
    const was = d.dirty
    if (d.note) {
        d.note.text = d.view.value()
        d.note.html = d.view.root.innerHTML
        d.note.time = Date.now()
        d.dirty = true
        const title = titleOf(d.note)
        if (title !== d.name) {
            d.name = title
            tabBar()
            renderTree()
        }
    } else d.dirty = d.view.value() !== d.base.text || (!d.file && d.view.value().length > 0)
    checkpoint(d)
    if (was !== d.dirty) tabBar()
    if (!$('find').hidden) locate(0, false)
}
function attach(id: string, name: string, source: Source, note?: Note, file?: Entry, draft?: Draft) {
    if (docs.has(id)) {
        activate(docs.get(id))
        return docs.get(id)!
    }
    const base = splitText(source.text)
    const editor = view(name, base.text, note?.html, () => changed(d), position)
    const d: Doc = {
        id,
        name,
        source,
        base,
        view: editor,
        note,
        file,
        dirty: !!draft,
        saving: false,
        revision: 0,
        draft: draft?.id ?? crypto.randomUUID(),
    }
    docs.set(id, d)
    $('documents').append(editor.root)
    activate(d)
    return d
}
function openNote(n: Note) {
    if (n.folder || hidden(n)) return
    return attach(n.id, titleOf(n), { text: '', version: '' }, n)
}
function importNotes() {
    const picker = el('input')
    picker.type = 'file'
    picker.multiple = true
    picker.accept = '.rtf'
    picker.onchange = async () => {
        let count = 0,
            skipped = 0
        for (const f of Array.from(picker.files ?? [])) {
            try {
                if (f.size > 8 * 1024 * 1024) throw Error('Too large')
                const content = importRTF(new Uint8Array(await f.arrayBuffer()))
                const stem = f.name.replace(/\.rtf$/i, '').replace(/^[a-f0-9-]{36}(--)?/i, '')
                const note = { ...makeNote(stem), ...content }
                await saveNote(note)
                notebook.set(note.id, note)
                count++
                if (count === 1) openNote(note)
            } catch {
                skipped++
            }
        }
        expanded.add('notes')
        setMode('notes')
        notify(
            'Imported ' + count + ' notes. ' + skipped + ' skipped. Check formatting before using these copies.',
        )
    }
    picker.click()
}
$('newNote').oncontextmenu = (e) =>
    menu(e, {
        'New note': () => newNote(),
        'New file': newFile,
        'New notes folder…': () => folder(),
        'Import RTF notes…': importNotes,
        'Export notebook…': backup,
        'Import notebook…': restoreBackup,
    })
async function newNote(title = '', folder = false, parent?: string) {
    const n = makeNote(title, folder, parent)
    await saveNote(n)
    notebook.set(n.id, n)
    expanded.add('notes')
    if (parent) expanded.add(parent)
    setMode('explore')
    if (!folder) openNote(n)
    else expanded.add(n.id)
    renderTree()
}
async function openDisk(file: Entry) {
    remember(file)
    if (docs.has(file.id)) {
        activate(docs.get(file.id))
        return docs.get(file.id)!
    }
    const source = await files.read(file.id)
    return attach(file.id, file.name, source, undefined, file)
}
async function save(d = active, copy = false) {
    if (!d || d.saving) return
    if (d.note && !copy) {
        checkpoint(d)
        await d.task
        return
    }
    const text = d.note ? d.view.value() : raw(d)
    d.saving = true
    position()
    try {
        if (!d.file || copy) {
            const file = await files.saveAs(d.note ? 'note.txt' : d.name, text)
            if (!file) return
            if (docs.has(file.id)) {
                notify('This file is already open. Reopen it to see the saved copy.')
                return
            }
            if (!roots.some((f) => f.id === file.id)) roots.push(file)
            if (!d.file && !d.note && raw(d) === text) {
                await persist('drafts', d.draft)
                docs.delete(d.id)
                d.view.root.remove()
                active = undefined
            }
            await openDisk(file)
        } else {
            const version = await files.write(d.file.id, text, d.source.version)
            d.source = { version, text }
            d.base = splitText(text)
            d.dirty = d.view.value() !== d.base.text
            checkpoint(d)
        }
        renderTree()
    } catch (e) {
        notify(e)
    } finally {
        d.saving = false
        tabBar()
    }
}
async function closeDoc(d: Doc) {
    await d.task
    if (d.saving) {
        notify('A save is in progress.')
        return false
    }
    if (d.dirty && !confirm('Discard unsaved changes to ' + d.name + '? Cancel to keep editing.')) return false
    if (!d.note) await persist('drafts', d.draft)
    if (!d.dirty && (d.file || d.note)) {
        closed.push({ file: d.file, note: d.note })
        if (closed.length > 15) closed.shift()
    }
    docs.delete(d.id)
    if (lastDoc === d) lastDoc = undefined
    d.view.root.remove()
    if (active === d) {
        active = undefined
        if (!docs.size && models.opened) showModels(false)
        else if (!docs.size && machine.opened) showMachine(false)
        else activate(Array.from(docs.values()).at(-1))
    } else tabBar()
    return true
}
function reopen() {
    const d = closed.pop()
    if (d?.file) void openDisk(d.file)
    else if (d?.note) openNote(d.note)
}
function availableFolders() {
    const byID = new Map<string, Entry>()
    for (const f of [...roots, ...Array.from(children.values()).flat()]) if (f.folder) byID.set(f.id, f)
    return Array.from(byID.values())
}
let changing = false
async function changeEntry(request: Change) {
    if (!window.parande || changing) return
    const source = [...roots, ...Array.from(children.values()).flat()].find((e) => e.id === request.id)
    if (!source) return
    const affected = Array.from(docs.values()).filter((d) => d.file && beneath(d.file, source))
    if (request.kind !== 'duplicate' && affected.some((d) => d.dirty || d.saving)) {
        notify('Save changes in this item before moving or closing it.')
        return
    }
    changing = true
    for (const d of affected) d.view.area.readOnly = true
    try {
        const { updates, removed, created } = await window.parande.change(request)
        if (!updates.length && !removed.length && !created) return
        const map = new Map(updates.map((e) => [e.id, e]))
        const update = (e: Entry) => map.get(e.id) ?? e
        const kept = (e: Entry) => !removed.includes(e.id)
        roots.splice(0, roots.length, ...roots.filter(kept).map(update))
        for (const id of removed) {
            children.delete(id)
            expanded.delete(id)
        }
        for (const [id, items] of children) children.set(id, items.filter(kept).map(update))
        for (const d of docs.values())
            if (d.file) {
                if (!kept(d.file)) {
                    await closeDoc(d)
                    continue
                }
                const item = map.get(d.id)
                if (item) {
                    d.file = item
                    d.name = item.name
                    d.view.rename(item.name)
                }
            }
        for (let i = closed.length - 1; i >= 0; i--) {
            const e = closed[i].file
            if (e && !kept(e)) closed.splice(i, 1)
            else if (e) closed[i].file = update(e)
        }
        if (created && !created.parent) roots.push(created)
        if (selected) selected = kept(selected) ? update(selected) : undefined
        if (request.destination) {
            expanded.add(request.destination)
            children.set(request.destination, [])
        }
        if (active?.file && map.has(active.id)) remember(active.file)
        tabBar()
        await refreshFolders()
    } finally {
        for (const d of affected) d.view.area.readOnly = false
        changing = false
        watchWorkspace()
    }
}
async function refreshFolders(ids = Array.from(children.keys())) {
    for (const id of ids) {
        if (!expanded.has(id) || !children.has(id)) continue
        try {
            children.set(id, sorted(await files.list(id)))
        } catch {
            children.delete(id)
            expanded.delete(id)
        }
    }
    renderTree()
}
function remember(f: Entry) {
    window.parande?.recent('add', f.id).catch(() => {})
}
async function recent() {
    if (!window.parande) return
    const entries = await window.parande.recent('list')
    if (!entries.length) return notify('No recent files or folders.')
    choose('Open Recent', [
        ...entries.map((f) => ({ title: f.path, action: () => openEntries([f]) })),
        { title: 'Clear Recent Items', action: () => window.parande?.recent('clear') },
    ])
}
let openQueue = Promise.resolve()
window.parande?.onOpen((entries, errors) => {
    openQueue = openQueue
        .then(async () => {
            if (errors.length) notify('Could not open ' + errors.join(', '))
            await openEntries(entries)
        })
        .catch(notify)
})
async function openEntries(entries: Entry[]) {
    for (const f of entries) {
        try {
            if (f.folder) {
                if (!roots.some((root) => root.id === f.id)) roots.push(f)
                selected = f
                expanded.add(f.id)
                children.set(f.id, sorted(await files.list(f.id)))
                remember(f)
            } else {
                await openDisk(f)
                if (!roots.some((root) => beneath(f, root))) roots.push(f)
            }
        } catch (e) {
            notify(f.name + ' — ' + (e instanceof Error ? e.message : String(e)))
        }
    }
    expanded.add('folders')
    setMode('explore')
}
async function pick(folder: boolean) {
    await openEntries(await files.pick(folder))
}
$('recent').hidden = !window.parande
$('recent').onclick = recent
navigation()
$('openFile').onclick = $('emptyFile').onclick = () => pick(false)
$('openFolder').onclick = () => pick(true)
$('newNote').onclick = $('emptyNote').onclick = () => newNote()
$('exportNote').onclick = () => save(active, true)
let fileNo = 0
function newFile() {
    attach(crypto.randomUUID(), 'Untitled-' + ++fileNo + '.txt', { text: '', version: '' })
}
async function createIn(dir: Entry, folder: boolean) {
    const name = await ask(folder ? 'New folder' : 'New file')
    if (!name) return
    const f = await files.create(dir.id, name, folder)
    expanded.add(dir.id)
    children.set(dir.id, sorted(await files.list(dir.id)))
    if (!folder) await openDisk(f)
    renderTree()
}
function row(label: string, id: string, kind: string, depth: number, folder = false) {
    const button = el('div', 'row ' + kind + (active?.id === id ? ' active' : ''))
    button.style.paddingLeft = 8 + depth * 14 + 'px'
    button.title = label
    button.tabIndex = 0
    button.dataset.id = id
    button.setAttribute('role', 'button')
    if (folder) button.setAttribute('aria-expanded', String(expanded.has(id)))
    if (folder) {
        const arrow = icon('chev')
        arrow.classList.add('chevron')
        button.append(arrow)
        button.classList.toggle('open', expanded.has(id))
    }
    if (kind !== 'group') button.append(icon(folder ? (expanded.has(id) ? 'folderOpen' : 'folder') : kind))
    button.append(el('span', 'name', label))
    tree.append(button)
    return button
}
function toggle(id: string) {
    if (expanded.has(id)) expanded.delete(id)
    else expanded.add(id)
    renderTree()
}
function link(label: string, fn: () => unknown) {
    const b = el('button', 'link', label)
    b.onclick = fn
    tree.append(b)
}
function group(label: string, id: string, fn: () => void) {
    const node = row(label, id, 'group', 0, true)
    node.onclick = () => toggle(id)
    if (expanded.has(id)) fn()
    return node
}
function diskRow(f: Entry, depth: number) {
    const node = row(f.name, f.id, 'code', depth, f.folder)
    const controls = fileActions(node, f, changeEntry, availableFolders)
    node.title = f.path
    node.onclick = async () => {
        selected = f
        if (!f.folder) {
            await openDisk(f)
            return
        }
        if (!expanded.has(f.id)) children.set(f.id, sorted(await files.list(f.id)))
        toggle(f.id)
    }
    node.oncontextmenu = (e) => {
        selected = f
        const items: Record<string, () => unknown> = {}
        if (f.folder) {
            items['New file…'] = () => createIn(f, false)
            items['New folder…'] = () => createIn(f, true)
        } else items['Open'] = () => openDisk(f)
        Object.assign(items, controls)
        items['Copy path'] = () => navigator.clipboard.writeText(f.path)
        if (window.parande) items['New terminal here'] = () => panel.create()
        if (roots.includes(f))
            items['Remove from workspace'] = () => {
                roots.splice(roots.indexOf(f), 1)
                selected = undefined
                renderTree()
            }
        menu(e, items)
    }
    if (expanded.has(f.id)) for (const child of children.get(f.id) ?? []) diskRow(child, depth + 1)
}
function hidden(n: Note): boolean {
    const parent = n.parent ? notebook.get(n.parent) : undefined
    return !!n.trashed || !!(parent && hidden(parent))
}
async function trash(n: Note) {
    if (!n.trashed) {
        const next = [n]
        for (const x of next) {
            for (const child of notebook.values()) if (child.parent === x.id) next.push(child)
            const d = docs.get(x.id)
            if (d && !(await closeDoc(d))) return
        }
    }
    n.trashed = !n.trashed
    if (!n.trashed && n.parent && notebook.get(n.parent)?.trashed) delete n.parent
    await saveNote(n)
    renderTree()
}
async function folder(parent?: string) {
    const name = await ask('New notes folder')
    if (name) await newNote(name, true, parent)
}
function noteRows(parent?: string, depth = 1) {
    const notes = Array.from(notebook.values()).filter((n) => n.parent === parent && !n.trashed)
    notes.sort((a, b) => Number(b.folder) - Number(a.folder) || b.time - a.time)
    for (const n of notes) {
        const node = row(titleOf(n), n.id, 'note', depth, n.folder)
        node.onclick = () => (n.folder ? toggle(n.id) : openNote(n))
        node.oncontextmenu = (e) => {
            const actions: Record<string, () => unknown> = {}
            if (n.folder) {
                actions['New note'] = () => newNote('', false, n.id)
                actions['New folder…'] = () => folder(n.id)
            }
            actions['Rename…'] = async () => {
                const name = await ask('Rename', titleOf(n))
                if (!name) return
                n.title = name
                await saveNote(n)
                const d = docs.get(n.id)
                if (d) d.name = name
                tabBar()
                renderTree()
            }
            actions['Move to Trash'] = () => trash(n)
            menu(e, actions)
        }
        if (n.folder && expanded.has(n.id)) noteRows(n.id, depth + 1)
    }
}
function renderTree() {
    if (mode === 'search' || mode === 'quick') return
    const focused = tree.contains(document.activeElement)
        ? (document.activeElement as HTMLElement).dataset.id
        : undefined
    if (focused)
        queueMicrotask(() =>
            tree
                .querySelector<HTMLElement>('[data-id="' + CSS.escape(focused) + '"]')
                ?.focus({ preventScroll: true }),
        )
    watchWorkspace()
    tree.replaceChildren()
    if (mode === 'models') {
        models.sidebar(tree)
        return
    }
    if (mode === 'machines') {
        const n = row(machine.title, machineID, 'machine', 0, false)
        n.classList.toggle('active', machine.active && machine.resource === 'Overview')
        n.onclick = () => {
            machine.openResource('Overview')
            showMachine()
        }
        for (const resource of machine.sections) {
            const item = row(resource, machineID + '/' + resource, 'group', 1)
            item.classList.remove('group')
            item.classList.add('resourceLink')
            item.classList.toggle('active', machine.active && machine.resource === resource)
            item.dataset.resource = resource
            item.onclick = () => {
                machine.openResource(resource)
                showMachine()
            }
            item.onkeydown = (e) => {
                if (e.key === 'Enter' || e.key === ' ') {
                    e.preventDefault()
                    item.click()
                }
            }
        }
        tree.append(el('div', 'muted', 'Local · Read only'))
        return
    }
    if (mode === 'trash') {
        for (const n of notebook.values())
            if (n.trashed) {
                const node = row(titleOf(n), n.id, 'note', 1, n.folder)
                node.onclick = (e) => menu(e, { Restore: () => trash(n) })
            }
        if (!tree.children.length) tree.append(el('p', 'muted', 'Trash is empty.'))
        return
    }
    if (mode === 'explore')
        group('Folders', 'folders', () => {
            for (const f of roots) diskRow(f, 0)
            if (!roots.length) {
                link('Open folder…', () => pick(true))
                link('Open file…', () => pick(false))
            }
        }).oncontextmenu = (e) => menu(e, { 'Open folder…': () => pick(true), 'New file': newFile })
    group('Notes', 'notes', () => {
        noteRows()
        if (!Array.from(notebook.values()).some((n) => !hidden(n))) link('New note', () => newNote())
    }).oncontextmenu = (e) =>
        menu(e, {
            'New note': () => newNote(),
            'New folder…': () => folder(),
            'Import RTF notes…': importNotes,
            'Export notebook…': backup,
            'Import notebook…': restoreBackup,
        })
    if (recovery.size)
        group('Recovered files', 'recovery', () => {
            for (const draft of recovery.values()) {
                const node = row(draft.name, draft.id, 'code', 1)
                node.title = draft.path
                node.onclick = () => {
                    recovery.delete(draft.id)
                    attach(draft.id, draft.name, { text: draft.text, version: '' }, undefined, undefined, draft)
                    renderTree()
                }
            }
        })
}
$('refresh').onclick = () => refreshFolders()
function setMode(name: string) {
    mode = name
    controller?.abort()
    $('sidebar').hidden = false
    $('sideTitle').textContent = (
        {
            machines: 'Machines',
            models: 'Models',
            explore: 'Explorer',
            notes: 'Notes',
            search: 'Search',
            quick: 'Quick Open',
            trash: 'Trash',
        } as Record<string, string>
    )[name]
    for (const id of ['newNote', 'openFile', 'openFolder', 'refresh', 'recent'])
        $(id).hidden = mode === 'machines' || mode === 'models' || (id === 'recent' && !window.parande)
    const finding = mode === 'search' || mode === 'quick'
    for (const id of ['explore', 'search', 'notes', 'trash', 'machines', 'models'])
        $(id).classList.toggle('on', name === id || (finding && id === 'search'))
    $('workspaceRegex').hidden = mode !== 'search'
    $('searchBox').hidden = !finding
    if (finding) {
        input('query').value = ''
        input('query').placeholder = mode === 'quick' ? 'Go to file' : 'Search workspace'
        input('query').focus()
        void runSearch()
    } else renderTree()
}
for (const id of ['explore', 'notes', 'search', 'quick', 'trash']) $(id).onclick = () => setMode(id)
$('toggleSide').onclick = () => ($('sidebar').hidden = !$('sidebar').hidden)
input('exclude').value = localStorage.getItem('exclude') ?? defaults.join(', ')
input('exclude').onchange = () => {
    localStorage.setItem('exclude', input('exclude').value)
    void runSearch()
}
$('workspaceRegex').onclick = () => {
    $('workspaceRegex').setAttribute('aria-pressed', String($('workspaceRegex').classList.toggle('on')))
    void runSearch()
}
let timer = 0
input('query').oninput = () => {
    controller?.abort()
    clearTimeout(timer)
    timer = window.setTimeout(runSearch, 140)
}
input('query').onkeydown = (e) => {
    if (e.key === 'Enter') tree.querySelector('button')?.click()
    if (e.key === 'Escape') {
        setMode('explore')
        active?.view.focus()
    }
}
async function runSearch() {
    if (mode !== 'search' && mode !== 'quick') return
    controller?.abort()
    controller = new AbortController()
    const signal = controller.signal,
        q = input('query').value,
        quick = mode === 'quick'
    tree.replaceChildren()
    $('count').textContent = ''
    if (!q && !quick) return
    const items: Indexed[] = []
    for (const n of notebook.values())
        if (!n.folder && !hidden(n)) items.push({ id: n.id, name: titleOf(n), text: n.text })
    for (const d of docs.values())
        if (!d.note) items.push({ id: d.id, name: d.name, text: d.view.value(), file: d.file })
    $('count').textContent = 'Searching…'
    let result
    try {
        result = await search(files, roots, items, q, quick, signal, {
            exclude: input('exclude')
                .value.split(',')
                .map((x) => x.trim())
                .filter(Boolean),
            regex: !quick && $('workspaceRegex').classList.contains('on'),
        })
    } catch (e) {
        if (!signal.aborted) $('count').textContent = e instanceof Error ? e.message : String(e)
        return
    }
    if (signal.aborted) return
    $('count').textContent =
        result.hits.length +
        (result.limited ? '+' : '') +
        ' results' +
        (result.skipped ? ' · ' + result.skipped + ' skipped' : '')
    for (const hit of result.hits) {
        const b = el('button', 'hit', hit.item.name + (quick ? '' : ' · ' + hit.line))
        b.append(el('span', '', quick ? (hit.item.file?.path ?? 'Notes') : hit.sample))
        b.onclick = async () => {
            let d = docs.get(hit.item.id)
            if (d) activate(d)
            else if (hit.item.file) d = await openDisk(hit.item.file)
            else if (notebook.has(hit.item.id)) d = openNote(notebook.get(hit.item.id)!)
            if (!quick) d?.view.selectRange(hit.at, hit.end)
            else setMode('explore')
        }
        tree.append(b)
    }
}
function format(command: string, size?: string) {
    if (!active?.note) return
    const root = active.view.root
    root.focus()
    const s = getSelection()
    if (size && s?.isCollapsed && root.contains(s.anchorNode) && root.innerText) {
        s.modify('move', 'backward', 'lineboundary')
        s.modify('extend', 'forward', 'lineboundary')
    }
    document.execCommand(command, false, size)
    position()
}
for (const b of document.querySelectorAll<HTMLElement>('[data-format]')) {
    b.onmousedown = (e) => e.preventDefault()
    b.onclick = () => format(b.dataset.format!)
}
select('size').onchange = () => format('fontSize', select('size').value)
window.addEventListener('keydown', (e) => {
    if (document.querySelector('dialog[open]')) return
    const key = e.key.toLowerCase()
    if (e.key === 'Escape') {
        if (!$('menu').hidden) $('menu').hidden = true
        else if (!$('find').hidden) dismiss()
        else if (e.target === $('screen')) active?.view.focus()
        return
    }
    if (e.ctrlKey && e.code === 'Backquote') {
        e.preventDefault()
        if (e.shiftKey) void panel.create()
        else panel.toggle()
        return
    }
    if (key === 'enter' && !$('find').hidden && active?.view.target === e.target) {
        e.preventDefault()
        locate(e.shiftKey ? -1 : 1)
        return
    }
    if (!(e.metaKey || e.ctrlKey) || e.defaultPrevented) return
    if (e.target === $('screen') && e.ctrlKey && !e.shiftKey) return
    let action: (() => unknown) | undefined
    if (models.active && (key === 'w' || (key === 'f' && !e.shiftKey))) {
        e.preventDefault()
        if (key === 'w') closeModels()
        else models.focus()
        return
    }
    if (machine.active && key === 'f' && !e.shiftKey) {
        e.preventDefault()
        machine.filter()
        return
    }
    if (machine.active && key === 'w') {
        e.preventDefault()
        closeMachine()
        return
    }
    if (key === 'f') action = e.shiftKey ? () => setMode('search') : () => find(e.altKey)
    if (key === 'h' && e.ctrlKey) action = () => find(true)
    if (key === 'g')
        action = async () => {
            if (!$('find').hidden) {
                locate(e.shiftKey ? -1 : 1)
                return
            }
            const d = active
            if (!d || d.note) return
            const n = Number(await ask('Go to line'))
            if (!Number.isInteger(n) || n < 1) return
            const at = d.view.lineIndex().atLine(n)
            d.view.selectRange(at, at)
        }
    if (key === 'o') action = () => (e.altKey ? recent() : pick(e.shiftKey))
    if (key === 'n') action = e.shiftKey ? () => newNote() : newFile
    if (key === 'p') action = () => setMode('quick')
    if (key === 's') action = () => save(active, e.shiftKey)
    if (key === 'w' && active) action = () => closeDoc(active!)
    if (key === 't' && e.shiftKey) action = reopen
    if (key === 'b') action = () => (active?.note && !e.altKey ? format('bold') : $('toggleSide').click())
    if (key === ',') action = () => $('settings').click()
    if (['+', '=', '-', '0'].includes(key)) action = () => scale(key === '0' ? 0 : key === '-' ? -10 : 10)
    if (action) {
        e.preventDefault()
        action()
    }
})
let lastWatch = ''
function watchWorkspace() {
    const ids = Array.from(docs.values())
        .filter((d) => d.file)
        .map((d) => d.id)
    for (const id of children.keys()) if (expanded.has(id)) ids.push(id)
    const next = JSON.stringify(ids)
    if (next === lastWatch) return
    lastWatch = next
    window.parande?.monitor(ids)
}
async function inspect(d: Doc) {
    if (!d.file || d.saving || changing) return
    const revision = d.revision
    try {
        const source = await files.read(d.id)
        if (d.saving || changing || revision !== d.revision || !docs.has(d.id)) return
        if (source.version === d.source.version) {
            d.conflict = undefined
            position()
            return
        }
        if (d.dirty) {
            if (!d.conflict) notify(d.name + ' changed on disk. Use Save As to keep both versions.')
            d.conflict = 'Changed on disk'
            position()
            return
        }
        const a = d.view.area,
            at = a.selectionStart,
            end = a.selectionEnd,
            top = a.scrollTop,
            left = a.scrollLeft
        d.source = source
        d.base = splitText(source.text)
        d.conflict = undefined
        a.value = d.base.text
        a.setSelectionRange(at, end)
        a.scrollTop = top
        a.scrollLeft = left
        if (d === active) {
            d.view.paint()
            position()
            locate(0, false)
            notify('Reloaded ' + d.name + ' from disk.')
        }
    } catch {
        if (!d.conflict) notify('Cannot read ' + d.name + '. Save As keeps a copy.')
        d.conflict = 'File unavailable'
        position()
    }
}
window.parande?.onDisk(async (ids) => {
    if (changing) return
    for (const id of ids) {
        const d = docs.get(id)
        if (d) await inspect(d)
    }
    const dirs = ids.filter((id) => children.has(id))
    if (dirs.length) await refreshFolders(dirs)
})
window.addEventListener('focus', () => {
    if (active) void inspect(active)
    if (models.active) models.refresh()
})
if (!window.parande) {
    let checking = false
    setInterval(async () => {
        if (document.hidden || checking) return
        checking = true
        try {
            if (active?.file) await inspect(active)
            for (const [id, items] of children)
                if (expanded.has(id)) {
                    const fresh = sorted(await files.list(id))
                    if (items.length !== fresh.length || items.some((item, i) => item.id !== fresh[i].id)) {
                        children.set(id, fresh)
                        renderTree()
                    }
                }
        } catch {
            /* access may be revoked between picker grants */
        } finally {
            checking = false
        }
    }, 3000)
}
let closing = false
window.parande?.onClose(async () => {
    if (closing) return
    closing = true
    try {
        await Promise.all(Array.from(docs.values()).map((d) => d.task))
        if (Array.from(docs.values()).some((d) => d.saving || d.failed || (d.dirty && d.note))) {
            notify('Check pending note and file saves before quitting.')
            return
        }
        const dirty = Array.from(docs.values()).some((d) => d.dirty)
        if (
            (dirty || panel.running()) &&
            !confirm(
                [
                    dirty ? 'Unsaved files will stay in local recovery.' : '',
                    panel.running() ? 'Running shells will close.' : '',
                    'Quit Parande?',
                ]
                    .filter(Boolean)
                    .join('\n'),
            )
        )
            return
        const remember = input('restore').checked
        const saved = Array.from(docs.values())
            .filter((d) => d.file && !d.dirty)
            .map((d) => d.id)
        await window.parande!.remember(
            remember ? roots.map((r) => r.id) : [],
            remember ? saved : [],
            remember ? active?.file?.id : undefined,
        )
        window.parande!.approveClose()
    } finally {
        closing = false
    }
})
if (!window.parande)
    window.onbeforeunload = (e) => {
        if (Array.from(docs.values()).some((d) => d.dirty || d.saving)) {
            e.preventDefault()
            e.returnValue = true
        }
    }
async function init() {
    for (const n of await records<Note>('notes')) notebook.set(n.id, n)
    for (const draft of await records<Draft>('drafts')) recovery.set(draft.id, draft)
    expanded.add('recovery')
    const restore = input('restore').checked
    const last = localStorage.getItem('last')
    const noteTabs: string[] = restore ? JSON.parse(localStorage.getItem('tabs') ?? '[]') : []
    const notes = Array.from(notebook.values()).filter((n) => !hidden(n) && !n.folder)
    if (!notebook.size) await newNote()
    else {
        for (const id of noteTabs) {
            const n = notebook.get(id)
            if (n) openNote(n)
        }
        let restored: string | undefined
        if (window.parande && restore) {
            const state = await window.parande.restore()
            roots.push(...state.roots)
            for (const f of state.tabs) {
                try {
                    await openDisk(f)
                } catch {
                    notify('Unable to reopen ' + f.name)
                }
            }
            restored = state.active
        }
        if (!docs.size && notes.length) openNote(notes.sort((a, b) => b.time - a.time)[0])
        if (last && docs.has(last)) activate(docs.get(last), false)
        else if (restored && docs.has(restored)) activate(docs.get(restored), false)
        else if (!docs.size) activate()
    }
    renderTree()
}
void init()
