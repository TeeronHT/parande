import { isPeriod, type Period } from '../../core/machine.js'
import { Fleet } from './fleet.js'
import { Models } from './models.js'
import { ModelError } from '../../core/models.js'
import { Sampling } from './sampling.js'
import {
    app,
    shell,
    BrowserWindow,
    dialog,
    ipcMain,
    Menu,
    session,
    type IpcMainEvent,
    type IpcMainInvokeEvent,
} from 'electron'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { homedir } from 'node:os'
import { Launcher } from './launcher.js'
import { Monitor, Recent } from './monitor.js'
import { Disk } from './files.js'
import { Shells } from './shell.js'
import { readFile, writeFile, rename } from 'node:fs/promises'
import { filename } from '../../core/types.js'

const root = join(app.getPath('appData'), 'Parande Desktop')
app.setPath('userData', root)
if (!app.requestSingleInstanceLock()) app.quit()
else
    app.whenReady().then(() => {
        const page = pathToFileURL(join(import.meta.dirname, '../../interface/index.html')).href
        const disk = new Disk([root, join(app.getPath('appData'), 'Parande', 'notebook')])
        const win = new BrowserWindow({
            title: 'Parande',
            width: 1190,
            height: 780,
            minWidth: 640,
            minHeight: 440,
            backgroundColor: '#18191b',
            autoHideMenuBar: true,
            webPreferences: {
                preload: join(import.meta.dirname, 'preload.cjs'),
                contextIsolation: true,
                sandbox: true,
                nodeIntegration: false,
            },
        })
        const wc = win.webContents
        const launcher = new Launcher(async (paths) => {
            const entries = [],
                errors = []
            for (const path of paths) {
                try {
                    entries.push(await disk.grant(path))
                } catch {
                    errors.push(path)
                }
            }
            if (!wc.isDestroyed()) wc.send('openPaths', entries, errors)
        })
        const monitor = new Monitor(disk, (ids) => {
            if (!wc.isDestroyed()) wc.send('disk', ids)
        })
        const recent = new Recent(disk, join(root, 'recent.json'))
        const shells = new Shells(
            (id, data, exit) => {
                if (!wc.isDestroyed()) wc.send('output', id, data, exit)
            },
            launcher,
            true,
        )
        session.defaultSession.setPermissionRequestHandler((_wc, _p, respond) => respond(false))
        wc.setWindowOpenHandler(() => ({ action: 'deny' }))
        wc.on('will-navigate', (event) => event.preventDefault())
        wc.on('will-attach-webview', (event) => event.preventDefault())
        if (process.platform === 'darwin')
            Menu.setApplicationMenu(
                Menu.buildFromTemplate([{ role: 'appMenu' }, { role: 'editMenu' }, { role: 'windowMenu' }]),
            )
        else Menu.setApplicationMenu(null)
        const trusted = (event: IpcMainEvent | IpcMainInvokeEvent) =>
            event.sender === wc && event.senderFrame === wc.mainFrame && event.senderFrame.url === page
        function handle(name: string, fn: (...args: any[]) => unknown) {
            ipcMain.handle(name, (event, ...args) => {
                if (!trusted(event)) throw Error('Invalid sender.')
                return fn(...args)
            })
        }
        // Keep only one unacknowledged frame. A slow renderer should leave
        // gaps in the timeline instead of queuing copies of the process list.
        let serial = 0,
            awaiting = 0
        let tracking = false
        const sampling = new Sampling(
            (sample, started) => {
                if (tracking) service.sample(sample, started)
                if (observing && !awaiting && !wc.isDestroyed()) {
                    awaiting = ++serial
                    wc.send('machine:sample', sample, awaiting)
                }
            },
            undefined,
            () => tracking || !awaiting,
        )
        ipcMain.on('machine:consumed', (event, id) => {
            if (trusted(event) && awaiting === id) awaiting = 0
        })
        let observing: Period | false = false
        const updateSampling = () =>
            sampling.subscribe(
                !wc.isDestroyed() && !win.isDestroyed() && win.isVisible() && !win.isMinimized()
                    ? observing || (tracking ? 1000 : false)
                    : false,
            )
        const endSampling = () => {
            observing = false
            awaiting = 0
            sampling.stop()
        }
        ipcMain.on('machine:observe', (event, ...args) => {
            if (!trusted(event) || args.length !== 1 || (args[0] !== false && !isPeriod(args[0]))) return
            observing = args[0]
            updateSampling()
        })
        win.on('hide', () => sampling.stop())
        win.on('minimize', () => sampling.stop())
        win.on('show', updateSampling)
        win.on('restore', updateSampling)
        wc.on('render-process-gone', endSampling)
        wc.on('destroyed', endSampling)
        wc.on('did-start-loading', endSampling)
        win.on('closed', () => sampling.stop())
        const models = new Models(root, {
            async choose(runtime) {
                const result = await dialog.showOpenDialog(win, {
                    title: runtime ? 'Choose a trusted llama-server executable' : 'Choose a local GGUF model',
                    properties: ['openFile', 'noResolveAliases'],
                    filters: runtime ? [] : [{ name: 'GGUF model', extensions: ['gguf'] }],
                })
                return result.canceled ? undefined : result.filePaths[0]
            },
            async approve(path, digest) {
                const { response } = await dialog.showMessageBox(win, {
                    type: 'warning',
                    title: 'Runtime approval',
                    message: 'Run checks on this llama-server executable?',
                    detail: [
                        path,
                        'SHA-256  ' + digest,
                        'Only approve a binary you trust. These checks execute code with your account permissions. Parande will request version, help and available devices. No model path is supplied.',
                    ].join('\n\n'),
                    buttons: ['Cancel', 'Approve checks'],
                    defaultId: 0,
                    cancelId: 0,
                    noLink: true,
                })
                return response === 1
            },
            progress: (event) => {
                if (!wc.isDestroyed() && wc.getURL() === page) wc.send('models:progress', event)
            },
        })
        let quitting = false
        const service = new Fleet(
            models,
            async (detail, risk) => {
                const result = await dialog.showMessageBox(win, {
                    title: 'Local deployment',
                    type: 'warning',
                    message: risk ? 'Review memory risk and start this runtime?' : 'Start this local model?',
                    detail,
                    buttons: ['Cancel', risk ? 'Accept risk and run' : 'Run'],
                    defaultId: 0,
                    cancelId: 0,
                    noLink: true,
                })
                return result.response === 1
            },
            (state) => {
                if (tracking !== service.tracking) {
                    tracking = service.tracking
                    updateSampling()
                }
                if (!wc.isDestroyed() && wc.getURL() === page) wc.send('deployment:state', state)
            },
        )
        handle('inferenceMetrics', (id) =>
            typeof id === 'string' && id.length === 36 ? service.metrics(id) : null,
        )
        handle('inference', (command) => service.command(command))
        handle('deployment', async (action, id, input, runtime) => {
            if (action === 'start' && !quitting && !approved) return service.start(id, input, runtime)
            if (action === 'restart' && !quitting && !approved) return service.restart(id)
            if (action === 'stop' && typeof id === 'string') await service.stop(id)
            return service.state
        })
        wc.on('render-process-gone', () => void service.stop())
        wc.on('did-start-loading', () => void service.stop())
        handle('models', async (...args) => {
            const [action, id] = args
            if (
                service.active &&
                !['inspect', 'list', 'add', 'runtime', 'homebrew', 'useRuntime'].includes(action)
            )
                return { error: 'Stop active deployments before removing or changing files.' }
            if (
                args.length !== 2 ||
                typeof action !== 'string' ||
                (id !== undefined && (typeof id !== 'string' || id.length !== 36))
            )
                return { error: 'Invalid model request.' }
            try {
                return await models.run(action as import('../../core/models.js').CatalogAction, id)
            } catch (e) {
                return { error: e instanceof ModelError ? e.message : 'Model operation failed.' }
            }
        })
        ipcMain.on('models:cancel', (event) => {
            if (trusted(event)) models.cancel()
        })
        wc.on('render-process-gone', () => models.cancel())
        wc.on('did-start-loading', () => models.cancel())
        win.on('closed', () => models.cancel())
        handle('pick', async (folder) => {
            const result = await dialog.showOpenDialog(win, {
                properties: folder ? ['openDirectory'] : ['openFile', 'multiSelections'],
            })
            return Promise.all(result.filePaths.map((path) => disk.grant(path)))
        })
        handle('saveAs', async (name, text) => {
            const out = await dialog.showSaveDialog(win, {
                title: 'Save to a new file',
                defaultPath: filename(name),
            })
            if (!out.canceled && out.filePath) return disk.newFile(out.filePath, text)
        })
        // Persist only previously authorized entries, never paths supplied by a page.
        const last = join(root, 'workspace.json')
        handle('remember', async (roots: string[], tabs: string[], active?: string) => {
            const paths = async (ids: string[]) => {
                const result: string[] = []
                for (const id of ids.slice(0, 64)) {
                    try {
                        result.push((await disk.access(id)).path)
                    } catch {
                        continue
                    }
                }
                return result
            }
            const state = {
                roots: await paths(roots),
                tabs: await paths(tabs),
                active: active ? (await paths([active]))[0] : undefined,
            }
            await writeFile(last + '.tmp', JSON.stringify(state), { mode: 0o600 })
            await rename(last + '.tmp', last)
        })
        handle('restore', async () => {
            const empty = { roots: [], tabs: [] }
            try {
                const saved = JSON.parse(await readFile(last, 'utf8'))
                const entries = async (paths: string[]) => {
                    const result = []
                    for (const path of paths.slice(0, 64)) {
                        try {
                            result.push(await disk.grant(path))
                        } catch {
                            continue
                        }
                    }
                    return result
                }
                const roots = await entries(saved.roots),
                    tabs = await entries(saved.tabs)
                return { roots, tabs, active: tabs.find((t) => t.path === saved.active)?.id }
            } catch {
                return empty
            }
        })
        ipcMain.on('monitor', (e, ids) => {
            if (trusted(e)) monitor.subscribe(ids)
        })
        handle('recent', (action, id) => recent.run(action, id))
        handle('change', async (request) => {
            const item = await disk.access(request.id)
            if (request.kind === 'trash') {
                const answer = await dialog.showMessageBox(win, {
                    type: 'warning',
                    message: 'Move ' + item.name + ' to Trash?',
                    detail: item.path,
                    buttons: ['Cancel', 'Move to Trash'],
                    cancelId: 0,
                    defaultId: 0,
                })
                if (answer.response !== 1) return { updates: [], removed: [] }
            }
            const result = await disk.change(request, (path) => shell.trashItem(path))
            return result
        })
        handle('list', disk.list.bind(disk))
        handle('read', disk.read.bind(disk))
        handle('write', disk.write.bind(disk))
        handle('create', disk.create.bind(disk))
        handle('start', async (id, cols, rows) => shells.start(id ? await disk.cwd(id) : homedir(), cols, rows))
        let approved = false
        ipcMain.on('received', (e, id, n) => {
            if (trusted(e)) shells.received(id, n)
        })
        ipcMain.on('input', (e, id, data) => {
            if (trusted(e)) shells.input(id, data)
        })
        ipcMain.on('resize', (e, id, cols, rows) => {
            if (trusted(e))
                try {
                    shells.resize(id, cols, rows)
                } catch {}
        })
        ipcMain.on('stop', (e, id) => {
            if (trusted(e)) shells.stop(id)
        })
        ipcMain.on('approved', (e) => {
            if (trusted(e)) {
                approved = true
                win.close()
            }
        })
        win.on('close', (event) => {
            if (service.active && (approved || wc.isCrashed() || wc.isLoading() || wc.getURL() !== page)) {
                event.preventDefault()
                if (quitting) return
                if (
                    !wc.isCrashed() &&
                    dialog.showMessageBoxSync(win, {
                        type: 'warning',
                        message: 'Stop all local deployments and quit?',
                        detail: service.description,
                        buttons: ['Cancel', 'Stop and quit'],
                        defaultId: 0,
                        cancelId: 0,
                    }) !== 1
                ) {
                    approved = false
                    return
                }
                quitting = true
                void service.stop().then(() => {
                    if (!win.isDestroyed()) win.close()
                })
                return
            }
            if (!approved && !wc.isCrashed() && wc.getURL() === page && !wc.isLoading()) {
                event.preventDefault()
                wc.send('closing')
            }
        })
        wc.on('render-process-gone', () => shells.close())
        win.on('closed', () => {
            shells.close()
            monitor.close()
            launcher.close()
            void service.stop().then(() => app.quit())
        })
        app.on('second-instance', () => {
            win.restore()
            win.focus()
        })
        void win.loadURL(page)
    })
