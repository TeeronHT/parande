import type { Entry, Change } from '../core/types.js'
import { ask, el, menu, notify, $ } from './dom.js'

export function choose(title: string, options: { title: string; action: () => unknown }[]) {
    const dialog = el('dialog', 'choices')
    dialog.append(el('h3', '', title))
    for (const item of options) {
        const b = el('button', '', item.title)
        b.onclick = () => {
            dialog.close()
            item.action()
        }
        dialog.append(b)
    }
    const cancel = el('button', '', 'Cancel')
    cancel.onclick = () => dialog.close()
    dialog.append(cancel)
    document.body.append(dialog)
    dialog.onclose = () => dialog.remove()
    dialog.showModal()
}

let dragging: Entry | undefined
export function fileActions(
    node: HTMLElement,
    f: Entry,
    change: (r: Change) => Promise<void>,
    destinations: () => Entry[],
) {
    const actions: Record<string, () => unknown> = {}
    if (!window.parande) return actions
    const manageable = !f.folder || !!f.parent
    const move = (target: Entry) => change({ kind: 'move', id: f.id, destination: target.id })
    if (manageable) {
        actions['Rename…'] = async () => {
            const name = await ask('Rename ' + f.name, f.name)
            if (name && name !== f.name) await change({ kind: 'rename', id: f.id, name })
        }
        actions['Duplicate…'] = async () => {
            const dot = f.folder ? -1 : f.name.lastIndexOf('.')
            const name = await ask(
                'Duplicate the saved version',
                dot > 0 ? f.name.slice(0, dot) + ' copy' + f.name.slice(dot) : f.name + ' copy',
            )
            if (name) await change({ kind: 'duplicate', id: f.id, name })
        }
        actions['Move to…'] = () => {
            const options = destinations()
                .filter((x) => x.folder && x.id !== f.id && x.id !== f.parent && !beneath(x, f))
                .map((x) => ({ title: x.path, action: () => move(x) }))
            if (!options.length) return notify('Open another folder in the Explorer first.')
            choose('Move ' + f.name, options)
        }
        actions['Move to Trash'] = () => change({ kind: 'trash', id: f.id })
        node.draggable = true
        node.ondragstart = (e) => {
            dragging = f
            e.dataTransfer!.effectAllowed = 'move'
            e.dataTransfer!.setData('application/x-parande-entry', f.id)
        }
        node.ondragend = () => {
            dragging = undefined
            document.querySelectorAll('.drop').forEach((n) => n.classList.remove('drop'))
        }
        node.onkeydown = (e) => {
            if (e.key === 'F2' || e.key === 'Delete' || (e.metaKey && e.key === 'Backspace')) {
                e.preventDefault()
                actions[e.key === 'F2' ? 'Rename…' : 'Move to Trash']()
            }
        }
    }
    if (f.folder) {
        node.ondragover = (e) => {
            if (!dragging || beneath(f, dragging) || dragging.parent === f.id) return
            e.preventDefault()
            node.classList.add('drop')
        }
        node.ondragleave = () => node.classList.remove('drop')
        node.ondrop = (e) => {
            e.preventDefault()
            node.classList.remove('drop')
            if (!dragging || dragging.id !== e.dataTransfer?.getData('application/x-parande-entry')) return
            const id = dragging.id
            dragging = undefined
            void change({ kind: 'move', id, destination: f.id })
        }
    }
    return actions
}

export function beneath(child: Entry, parent: Entry) {
    const sep = parent.path.startsWith('/') ? '/' : '\\'
    return (
        child.id === parent.id ||
        child.path.startsWith(parent.path.endsWith(sep) ? parent.path : parent.path + sep)
    )
}

export function navigation() {
    const tree = $('tree')
    tree.setAttribute('aria-label', 'Explorer entries')
    tree.onkeydown = (e) => {
        const n = (e.target as Element).closest<HTMLElement>('.row,button')
        if (!n) return
        const visible = Array.from(tree.querySelectorAll<HTMLElement>('.row,button'))
        const at = visible.indexOf(n)
        const dest: Record<string, number> = {
            ArrowDown: Math.min(visible.length - 1, at + 1),
            ArrowUp: Math.max(0, at - 1),
            Home: 0,
            End: visible.length - 1,
        }
        if (Object.hasOwn(dest, e.key)) {
            e.preventDefault()
            visible[dest[e.key]]?.focus()
        }
        if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
            e.preventDefault()
            const r = n.getBoundingClientRect()
            n.dispatchEvent(
                new MouseEvent('contextmenu', {
                    clientX: r.left + 30,
                    clientY: r.bottom,
                    bubbles: true,
                    cancelable: true,
                }),
            )
        }
        if (
            n.classList.contains('row') &&
            (e.key === 'Enter' ||
                e.key === ' ' ||
                (n.hasAttribute('aria-expanded') &&
                    ((e.key === 'ArrowRight' && !n.classList.contains('open')) ||
                        (e.key === 'ArrowLeft' && n.classList.contains('open')))))
        ) {
            e.preventDefault()
            n.click()
        }
    }
    $('menu').addEventListener('keydown', (e) => {
        if (!['ArrowDown', 'ArrowUp'].includes(e.key)) return
        e.preventDefault()
        const nodes = Array.from($('menu').querySelectorAll('button'))
        nodes[
            (nodes.indexOf(document.activeElement as HTMLButtonElement) +
                (e.key === 'ArrowDown' ? 1 : -1) +
                nodes.length) %
                nodes.length
        ]?.focus()
    })
}
