import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../../core/types.js'
const api: Bridge = {
    pick: (folder) => ipcRenderer.invoke('pick', folder),
    list: (id) => ipcRenderer.invoke('list', id),
    read: (id) => ipcRenderer.invoke('read', id),
    write: (id, text, version) => ipcRenderer.invoke('write', id, text, version),
    create: (id, name, folder) => ipcRenderer.invoke('create', id, name, folder),
    saveAs: (name, text) => ipcRenderer.invoke('saveAs', name, text),
    start: (id, cols, rows) => ipcRenderer.invoke('start', id, cols, rows),
    input: (id, text) => ipcRenderer.send('input', id, text),
    stop: (id) => ipcRenderer.send('stop', id),
    resize: (id, cols, rows) => ipcRenderer.send('resize', id, cols, rows),
    onOutput: (fn) => {
        ipcRenderer.on('output', (_, id, text, exit) => fn(id, text, exit))
    },
    remember: (roots, tabs, active) => ipcRenderer.invoke('remember', roots, tabs, active),
    restore: () => ipcRenderer.invoke('restore'),
    onClose: (fn) => {
        ipcRenderer.on('closing', () => fn())
    },
    approveClose: () => ipcRenderer.send('approved'),
}
contextBridge.exposeInMainWorld('parande', api)
