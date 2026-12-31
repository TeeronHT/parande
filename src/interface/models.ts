import type { Catalog, CatalogAction, ModelInfo, Registration } from '../core/models.js'
import { $, el, icon } from './dom.js'
import { bytes } from './resources.js'

function button(text: string, run: () => void, id?: string) {
    const b = el('button', '', text)
    if (id) b.id = id
    b.onclick = run
    return b
}
function facts(rows: [string, string][]) {
    const dl = el('dl', 'modelFacts')
    for (const [key, val] of rows) dl.append(el('dt', '', key), el('dd', '', val))
    return dl
}
const unit = (n?: number) => (n == null ? 'Unknown' : n.toLocaleString())
const stateText = { current: 'Registered', changed: 'Changed', missing: 'Missing', unavailable: 'Unavailable' }
export function modelsView(updateTree: () => void) {
    const page = $('modelsPage'),
        content = $('modelContent'),
        api = window.parande
    const panes = Array.from(page.querySelectorAll<HTMLButtonElement>('[data-model-pane]'))
    let catalog: Catalog | undefined, info: ModelInfo | undefined, selected: string | undefined
    let pane = 'summary',
        opened = false,
        busy = false,
        epoch = 0,
        timer = 0
    let search = '',
        offset = 0
    const chosen = () => catalog?.models.find((r) => r.id === selected)
    const task = $('modelTask')
    api?.onModelProgress((event) => {
        if (!busy || !opened) return
        task.hidden = false
        $('modelProgress').textContent = event.stage + ' · ' + event.percent + '%'
        $<HTMLProgressElement>('modelMeter').value = event.percent
    })
    $('cancelModel').onclick = () => api?.cancelModels()
    const message = (text: string) => {
        $('modelError').textContent = text
        $('modelError').hidden = !text
    }
    async function run(action: CatalogAction, id?: string, quiet = false) {
        if (!api || busy || !opened) return
        const token = epoch
        busy = true
        if (!quiet) message('')
        page.classList.add('busy')
        page.setAttribute('aria-busy', 'true')
        try {
            const result = await api.models(action, id)
            if (token !== epoch) return
            if ('error' in result) {
                message(result.error)
                if (action === 'inspect') {
                    info = undefined
                    pane = 'summary'
                    draw()
                }
                if (action !== 'list') window.setTimeout(() => refresh(), 0)
                return
            }
            if (action === 'list' && JSON.stringify(result.catalog) === JSON.stringify(catalog)) return
            const previous = chosen()
            catalog = result.catalog
            if (
                result.id &&
                result.info &&
                catalog.models.some((m) => m.id === result.id && m.state === 'current')
            ) {
                selected = result.id
                info = result.info
                search = ''
                offset = 0
                if (action !== 'inspect' || pane === 'runtime') pane = 'summary'
            } else if (chosen()?.state !== 'current' || chosen()?.digest !== previous?.digest) {
                info = undefined
                if (!chosen()) selected = undefined
                if (pane === 'tensors') pane = 'summary'
            }
            if (action === 'runtime') pane = 'runtime'
            if (action === 'clear') pane = 'summary'
            draw()
            updateTree()
        } catch {
            if (token === epoch) message('The desktop registry is unavailable.')
        } finally {
            busy = false
            page.classList.remove('busy')
            page.removeAttribute('aria-busy')
            task.hidden = true
            if (opened && token !== epoch) refresh()
        }
    }
    function refresh() {
        if (!page.hidden && !document.hidden) void run('list', undefined, true)
    }
    function choose(r: Registration) {
        if (busy) return
        selected = r.id
        info = undefined
        pane = 'summary'
        message('')
        draw()
        updateTree()
        if (r.state === 'current') void run('inspect', r.id)
    }
    $('modelRefresh').onclick = () => void run('list')
    $('addModel').onclick = () => void run('add')
    function switchPane(next: string) {
        if (busy) return
        pane = next
        draw()
        updateTree()
    }
    for (const b of panes) b.onclick = () => switchPane(b.dataset.modelPane!)
    function section(title: string) {
        const root = el('section', 'modelSection')
        root.append(el('h3', '', title))
        content.append(root)
        return root
    }
    function actions(...buttons: HTMLButtonElement[]) {
        const bar = el('div', 'modelActions')
        bar.append(...buttons)
        return bar
    }
    function fingerprint(r: Registration) {
        const code = el('code', 'modelFingerprint', r.digest)
        const box = section('SHA-256')
        box.append(code)
    }
    function runtime() {
        const r = catalog?.runtime
        const panel = section('Local runtime')
        const pick = button(
            r ? 'Check or replace runtime' : 'Choose llama-server',
            () => void run('runtime'),
            'chooseRuntime',
        )
        panel.append(
            el(
                'p',
                '',
                'Select a trusted llama-server executable. Parande asks for approval before running checks. These checks do not start a deployment.',
            ),
        )
        if (!r) {
            panel.append(actions(pick))
            return
        }
        const ok = r.state === 'current'
        panel.append(
            facts([
                ['Executable', r.file],
                ['Identity', ok ? 'Checked · ' + r.info.version : stateText[r.state] + ' · approval required'],
                ['Size', bytes(r.bytes)],
            ]),
        )
        panel.append(
            actions(
                pick,
                button(
                    'Forget runtime',
                    () => {
                        if (confirm('Forget the runtime check? The executable will remain on disk.'))
                            void run('removeRuntime')
                    },
                    'forgetRuntime',
                ),
            ),
        )
        if (ok) {
            const flag = (yes: boolean) => (yes ? 'Advertised' : 'Unknown')
            const capabilities = section('Runtime capabilities')
            capabilities.append(
                facts([
                    ['GGUF', r.info.server ? 'llama-server · model support unverified' : 'Unknown'],
                    ['Devices', r.info.devices.join(', ') || 'Unknown'],
                    ['GPU offload', flag(r.info.offload)],
                    ['Context size', flag(r.info.context)],
                    ['Parallel requests', flag(r.info.parallel)],
                    ['Streaming', 'Unknown'],
                    ['Cancellation', 'Unknown'],
                    ['Token counts', 'Unknown'],
                    ['Transport', 'HTTP options advertised'],
                ]),
            )
            capabilities.append(
                el(
                    'p',
                    '',
                    'These are command-line capabilities. Request behavior and model compatibility require a running instance.',
                ),
            )
        }
        fingerprint(r)
    }
    function tensors(model: ModelInfo) {
        const box = section('Tensor directory')
        const filter = el('input')
        filter.id = 'tensorQuery'
        filter.type = 'search'
        filter.placeholder = 'Filter by tensor name or type'
        filter.value = search
        filter.setAttribute('aria-label', filter.placeholder)
        const count = el('span')
        const table = el('table', 'tensorTable')
        const header = table.createTHead().insertRow()
        for (const s of ['Name', 'Shape', 'Type', 'Size']) header.append(el('th', '', s))
        const body = table.createTBody()
        const prev = button('Previous', () => {
            offset -= 100
            render()
        })
        const next = button('Next', () => {
            offset += 100
            render()
        })
        const bar = el('div', 'modelActions')
        bar.append(filter, el('span', 'fill'), count, prev, next)
        function render() {
            const term = search.toLowerCase().trim()
            const rows = model.tensors.filter(
                (t) => !term || t.name.toLowerCase().includes(term) || t.type.toLowerCase().includes(term),
            )
            prev.disabled = offset === 0
            next.disabled = offset + 100 >= rows.length
            count.textContent = rows.length
                ? offset + 1 + '–' + Math.min(offset + 100, rows.length) + ' of ' + rows.length
                : 'No matches'
            body.replaceChildren()
            for (const t of rows.slice(offset, offset + 100)) {
                const tr = body.insertRow()
                for (const text of [t.name, t.dimensions.join(' × '), t.type, bytes(t.bytes)])
                    tr.insertCell().textContent = text
            }
        }
        filter.oninput = () => {
            search = filter.value
            offset = 0
            render()
        }
        box.append(bar, table)
        render()
    }
    function hardware(model?: ModelInfo) {
        if (!catalog) return
        const box = section('Local hardware')
        const host = catalog.platform === 'darwin' ? 'macOS' : catalog.platform === 'win32' ? 'Windows' : 'Linux'
        const rows: [string, string][] = [
            ['Machine', host + ' · ' + catalog.arch],
            ['Logical CPUs', unit(catalog.cores)],
            ['Physical memory', bytes(catalog.ram)],
        ]
        const rt = catalog.runtime
        if (rt?.state === 'current') rows.push(['Runtime devices', rt.info.devices.join(', ') || 'Unknown'])
        box.append(facts(rows))
        if (model && catalog.ram > 0) {
            const share = (100 * model.weightBytes) / catalog.ram
            const bar = el('progress')
            bar.max = catalog.ram
            bar.value = Math.min(model.weightBytes, bar.max)
            bar.setAttribute('aria-label', 'Stored weights relative to physical RAM')
            box.append(
                bar,
                el(
                    'p',
                    '',
                    bytes(model.weightBytes) +
                        ' of stored weights · ' +
                        (share < 0.1 ? '<0.1' : share.toFixed(1)) +
                        '% of RAM. ' +
                        (share >= 100 ? 'Weights alone reach or exceed physical RAM. ' : '') +
                        'Cache, working buffers and runtime memory are additional. Fit is unverified.',
                ),
            )
        }
    }
    function overview(r: Registration) {
        const box = section('Registration')
        box.append(
            facts([
                ['File', r.file],
                ['File size', bytes(r.bytes)],
                ['Status', stateText[r.state]],
            ]),
        )
        if (r.state !== 'current')
            box.append(
                el(
                    'p',
                    '',
                    r.state === 'changed'
                        ? 'The file changed. Rescan to register its current contents.'
                        : 'Locate the original by its fingerprint. A different model needs its own registration.',
                ),
            )
        const controls = actions()
        if (!info && r.state === 'current') controls.append(button('Inspect', () => choose(r)))
        controls.append(
            button(
                'Rescan',
                () => {
                    if (confirm('Read the file again and update its saved fingerprint?')) void run('rescan', r.id)
                },
                'rescanModel',
            ),
            button('Locate…', () => void run('locate', r.id), 'locateModel'),
            button(
                'Forget',
                () => {
                    if (confirm('Forget this registration? The model file will remain on disk.'))
                        void run('forget', r.id)
                },
                'forgetModel',
            ),
        )
        box.append(controls)
        if (info) {
            const arch = section('Model structure')
            arch.append(
                facts([
                    ['Architecture', info.architecture],
                    ['Format', 'GGUF v' + info.version],
                    ['Revision', info.revision || 'Unknown'],
                    ['Parameters', unit(info.parameters)],
                    ['Context', info.context ? unit(info.context) + ' tokens' : 'Unknown'],
                    ['Blocks', unit(info.blocks)],
                    ['Embedding width', unit(info.embedding)],
                    ['Attention heads', unit(info.heads)],
                    ['Key/value heads', unit(info.kvHeads)],
                ]),
            )
            section('Tensor encodings').append(
                facts(
                    Object.entries(info.types)
                        .sort((a, b) => b[1] - a[1])
                        .map(([type, n]) => [type, unit(n) + ' tensors']),
                ),
            )
            hardware(info)
        }
        fingerprint(r)
    }
    function library() {
        const list = section('Model files')
        if (!catalog?.models.length)
            list.append(
                el(
                    'p',
                    '',
                    'Choose an existing GGUF file to inspect its architecture and tensors. Files stay in place. No runtime is required.',
                ),
            )
        for (const r of catalog?.models ?? []) {
            const b = button('', () => choose(r))
            b.className = 'catalogItem'
            b.append(
                icon('models'),
                el('span', '', r.file),
                el('code', '', r.digest.slice(0, 10)),
                el('span', '', r.state === 'current' ? bytes(r.bytes) : stateText[r.state]),
            )
            list.append(b)
        }
        const runtime = section('Runtime')
        runtime.append(
            el(
                'p',
                '',
                catalog?.runtime
                    ? catalog.runtime.file + ' · ' + stateText[catalog.runtime.state]
                    : 'No runtime registered. You can add one independently of a model.',
            ),
            actions(button('Runtime settings', () => switchPane('runtime'))),
        )
        hardware()
        if (catalog?.models.length || catalog?.runtime) {
            const clear = button(
                'Clear registrations',
                () => {
                    if (confirm('Forget all models and runtime checks? Original files will remain on disk.'))
                        void run('clear')
                },
                'clearModels',
            )
            section('Local registry').append(actions(clear))
        }
    }
    function draw() {
        const r = chosen()
        const title = pane === 'runtime' ? 'Inference runtime' : info?.name || r?.file || 'Local models'
        $('modelTitle').textContent = $('modelTitle').title = title
        $('modelSub').textContent =
            pane === 'runtime'
                ? 'Local · llama.cpp'
                : info
                  ? [
                        info.architecture,
                        unit(info.parameters) + ' parameters',
                        bytes(info.weightBytes) + ' weights',
                    ].join('   ·   ')
                  : r
                    ? stateText[r.state]
                    : 'GGUF · Read only'
        for (const b of panes) {
            b.setAttribute('aria-pressed', String(b.dataset.modelPane === pane))
            if (b.dataset.modelPane === 'tensors') {
                b.disabled = !info
                b.textContent = info ? 'Tensors (' + info.tensors.length + ')' : 'Tensors'
            }
        }
        content.replaceChildren()
        content.scrollTop = 0
        if (pane === 'runtime') runtime()
        else if (pane === 'tensors' && info) tensors(info)
        else if (r) overview(r)
        else library()
    }
    function hide() {
        page.hidden = true
        clearInterval(timer)
    }
    return {
        get active() {
            return !page.hidden
        },
        get opened() {
            return opened
        },
        show() {
            opened = true
            page.hidden = false
            draw()
            refresh()
            clearInterval(timer)
            timer = window.setInterval(refresh, 5000)
        },
        hide,
        refresh,
        close() {
            hide()
            opened = false
            epoch++
            if (busy) api?.cancelModels()
            catalog = undefined
            info = undefined
            selected = undefined
            search = ''
            pane = 'summary'
            message('')
            task.hidden = true
            content.replaceChildren()
            $('modelTitle').textContent = $('modelTitle').title = $('modelSub').textContent = ''
        },
        focus() {
            if (info) switchPane('tensors')
            const filter = document.querySelector<HTMLInputElement>('#tensorQuery')
            if (filter) {
                filter.focus()
                filter.select()
            } else content.focus()
        },
        sidebar(root: HTMLElement) {
            function entry(title: string, active: boolean, symbol: string, fn: () => void) {
                const item = button('', fn)
                item.className = 'row modelRow' + (active ? ' active' : '')
                item.append(icon(symbol), el('span', 'name', title))
                root.append(item)
                return item
            }
            entry('All models', !selected && pane === 'summary', 'models', () => {
                if (!busy) {
                    selected = undefined
                    info = undefined
                    switchPane('summary')
                }
            })
            entry('Runtime', pane === 'runtime', 'term', () => switchPane('runtime'))
            root.append(el('div', 'row group', 'Registered · ' + (catalog?.models.length ?? 0)))
            for (const r of catalog?.models ?? []) {
                const item = entry(r.file, r.id === selected && pane !== 'runtime', 'file', () => choose(r))
                item.dataset.registration = r.id
                item.append(el('small', '', r.state === 'current' ? r.digest.slice(0, 7) : stateText[r.state]))
                item.title = r.file + ' · ' + r.digest
            }
            const add = entry('Add local model', false, 'plus', () => void run('add'))
            add.classList.add('addLocal')
        },
        tab(show: () => void, close: () => void) {
            const tab = el('div', 'tab' + (!page.hidden ? ' active' : ''))
            tab.title = 'Models'
            tab.onclick = show
            const x = button('', () => {})
            x.title = 'Close Models'
            x.append(icon('close'))
            x.onclick = (e) => {
                e.stopPropagation()
                close()
            }
            tab.onauxclick = (e) => {
                if (e.button === 1) close()
            }
            tab.append(icon('models'), el('span', '', 'Models'), x)
            return tab
        },
    }
}
