import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../../core/types.js'
const listeners = new Set<Parameters<Bridge['onMachine']>[0]>()
ipcRenderer.on('machine:sample', (_, sample, serial) => {
    try {
        for (const listener of listeners) listener(sample)
    } finally {
        ipcRenderer.send('machine:consumed', serial)
    }
})
const api: Bridge = {
    inferenceMetrics: (id) => ipcRenderer.invoke('inferenceMetrics', id),
    inference: (command) => ipcRenderer.invoke('inference', command),
    deployment: (action, id, input, runtimeId) => ipcRenderer.invoke('deployment', action, id, input, runtimeId),
    onDeployment: (fn) => {
        ipcRenderer.on('deployment:state', (_, state) => fn(state))
    },
    models: (action, id) => ipcRenderer.invoke('models', action, id),
    cancelModels: () => ipcRenderer.send('models:cancel'),
    onModelProgress: (fn) => {
        ipcRenderer.on('models:progress', (_, event) => fn(event))
    },
    observeMachine: (enabled) => {
        if (enabled === false || enabled === 1000 || enabled === 2000 || enabled === 5000)
            ipcRenderer.send('machine:observe', enabled)
    },
    onMachine: (fn) => {
        listeners.add(fn)
    },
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
    onOpen: (fn) => {
        ipcRenderer.on('openPaths', (_, entries, errors) => fn(entries, errors))
    },
    monitor: (ids) => ipcRenderer.send('monitor', ids),
    onDisk: (fn) => {
        ipcRenderer.on('disk', (_, ids) => fn(ids))
    },
    recent: (action, id) => ipcRenderer.invoke('recent', action, id),
    change: (request) => ipcRenderer.invoke('change', request),
    onOutput: (fn) => {
        ipcRenderer.on('output', (_, id, text, exit) => {
            try {
                fn(id, text, exit)
            } finally {
                if (text.length) ipcRenderer.send('received', id, text.length)
            }
        })
    },
    remember: (roots, tabs, active) => ipcRenderer.invoke('remember', roots, tabs, active),
    restore: () => ipcRenderer.invoke('restore'),
    onClose: (fn) => {
        ipcRenderer.on('closing', () => fn())
    },
    approveClose: () => ipcRenderer.send('approved'),
}
contextBridge.exposeInMainWorld('parande', api)
