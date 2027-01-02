import { inferenceMetrics } from './inferenceMetrics.js'
import { chatView } from './chat.js'
import { inferenceConsole } from './console.js'
import { combined, plan, limits, type Settings, type DeploymentState } from '../core/deployment.js'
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
export function modelsView(updateTree: () => void, inspect: (pid: number) => void) {
    const page = $('modelsPage'),
        content = $('modelContent'),
        api = window.parande
    const metrics = api ? inferenceMetrics(api) : undefined
    const chat = api ? chatView(api, updateTree) : undefined
    const consoleView = api ? inferenceConsole(api) : undefined
    const drafts = new Map<string, Settings>()
    let current: DeploymentState = { phase: 'Stopped', detail: '' }
    let ticker = 0
    const running = () => !['Stopped', 'Failed'].includes(current.phase)
    const fleet = new Map<string, DeploymentState>()
    const folded = new Set<string>()
    const alive = () => [...fleet.values()].filter((d) => !['Stopped', 'Failed'].includes(d.phase))
    const launching = () => alive().length >= 4 || alive().some((d) => d.phase !== 'Ready')
    let refreshEstimate = () => {}
    function receive(state: DeploymentState) {
        if (!state.id) {
            if (!fleet.size) report(state)
            return
        }
        if (state.replaces && fleet.delete(state.replaces)) consoleView?.replace(state.replaces, state.id)
        const previous = fleet.get(state.id)
        fleet.set(state.id, state)
        if (!previous || current.id === state.id) report(state)
        if (previous?.phase !== state.phase) {
            while (fleet.size > 12) {
                const old = [...fleet.values()].find(
                    (d) => d.id !== current.id && ['Stopped', 'Failed'].includes(d.phase),
                )
                if (!old) break
                fleet.delete(old.id!)
                consoleView?.forget(old.id!)
            }
            refreshEstimate()
            updateTree()
        }
    }
    async function launch(model: string, runtime: string, settings: Settings) {
        if (!api) return
        try {
            message('')
            const result = await api.deployment('start', model, settings, runtime)
            if (!result.id) message(result.detail || 'Unable to launch.')
        } catch {
            message('Could not confirm launch. Check deployment status.')
        } finally {
            refreshEstimate()
        }
    }
    function report(state: DeploymentState) {
        const changed = current.phase !== state.phase
        current = state
        if (pane === 'metrics' && !page.hidden) metrics?.(true, current.id)
        if (changed && pane === 'runtime' && !page.hidden) draw()
        consoleView?.report(state)
        chat?.report(state)
        if (pane === 'console')
            $('modelTitle').textContent = state.launch?.modelName || state.file || 'Inference console'
        const worker = $('deploymentProcess')
        worker.hidden = !state.pid
        worker.textContent = state.pid ? 'PID ' + state.pid : ''
        worker.title = 'Inspect this process in Machines'
        worker.onclick = () => {
            if (state.pid) inspect(state.pid)
        }
        const active = running()
        const badge = $('deploymentStatus'),
            stop = $<HTMLButtonElement>('stopDeployment')
        $('deploymentBar').hidden = !state.id
        $('deploymentBar').dataset.phase = state.phase
        const restart = $('restartDeployment'),
            duplicate = $('duplicateDeployment')
        const l = state.launch
        restart.hidden = duplicate.hidden =
            !l?.modelId || !l.runtimeId || !['Ready', 'Stopped', 'Failed'].includes(state.phase)
        const repeat = (replace: boolean) => {
            if (!l?.modelId || !l.runtimeId) return
            if (replace && active && !confirm('Restart this deployment? Active requests will end.')) return
            if (replace && state.id && api) {
                message('')
                void api
                    .deployment('restart', state.id)
                    .then((result) => {
                        if (!result.id) message(result.detail || 'Unable to restart.')
                    })
                    .catch(() => message('Could not confirm restart.'))
                return
            }
            const { threads, slots, context, batch, idle, layers } = l
            void launch(l.modelId, l.runtimeId, { threads, slots, context, batch, idle, layers })
        }
        restart.onclick = () => repeat(true)
        duplicate.onclick = () => repeat(false)
        stop.hidden = !active
        stop.disabled = state.phase === 'Stopping'
        badge.hidden = !alive().length && !active && state.phase !== 'Failed'
        badge.textContent =
            alive().length > 1 || (!active && alive().length)
                ? alive().length + (alive().length === 1 ? ' deployment' : ' deployments')
                : 'Model · ' + state.phase
        $('deploymentLabel').title = [state.file, state.phase, state.detail].filter(Boolean).join(' · ')
        badge.title = [state.file, state.detail].filter(Boolean).join(' · ')
        function paint() {
            const elapsed =
                active && state.started ? Math.max(0, Math.floor((Date.now() - state.started) / 1000)) + 's' : ''
            $('deploymentLabel').textContent = [
                state.file ? state.id?.slice(0, 5) : '',
                state.file && state.phase !== 'Failed' ? state.file.replace(/\.gguf$/i, '') : '',
                state.phase,
                elapsed,
                state.phase === 'Ready' && (state.running || state.waiting)
                    ? (state.running ?? 0) + ' active · ' + (state.waiting ?? 0) + ' queued'
                    : '',
                state.phase === 'Ready' || state.detail === state.phase + '.' ? '' : state.detail,
            ]
                .filter(Boolean)
                .join(' · ')
        }
        clearInterval(ticker)
        paint()
        if (active) ticker = window.setInterval(paint, 1000)
        const start = document.querySelector<HTMLButtonElement>('#runModel')
        if (start) start.disabled = launching() || start.dataset.valid !== 'true'
    }
    api?.onDeployment(receive)
    api?.deployment('state').then(receive)
    $('stopDeployment').onclick = () => void api?.deployment('stop', current.id)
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
            if (['runtime', 'homebrew', 'useRuntime'].includes(action)) pane = 'runtime'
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
        if (
            busy &&
            !['console', 'chat', 'metrics'].includes(next) &&
            !['console', 'chat', 'metrics'].includes(pane)
        )
            return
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
    function actions(...buttons: HTMLElement[]) {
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
            r ? 'Add or recheck runtime' : 'Choose llama-server',
            () => void run('runtime'),
            'chooseRuntime',
        )
        panel.append(el('p', '', 'Choose a trusted llama-server. Checks run with your approval.'))
        if (catalog?.platform === 'darwin')
            panel.append(actions(button('Find Homebrew llama-server', () => void run('homebrew'))))
        for (const other of catalog?.runtimes ?? []) {
            if (other.id !== r?.id)
                panel.append(
                    actions(
                        el(
                            'code',
                            '',
                            other.info.version +
                                ' · ' +
                                other.digest.slice(0, 10) +
                                ' · ' +
                                stateText[other.state],
                        ),
                        button('Select', () => void run('useRuntime', other.id)),
                    ),
                )
        }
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
            const live = alive().some((d) => d.phase === 'Ready' && d.launch?.runtimeDigest === r.digest)
            const flag = (yes: boolean) => (yes ? 'Advertised' : 'Unknown')
            const capabilities = section('Runtime capabilities')
            capabilities.append(
                facts([
                    [
                        'GGUF',
                        live
                            ? 'One-token check passed'
                            : r.info.server
                              ? 'llama-server · model support unverified'
                              : 'Unknown',
                    ],
                    ['Devices', r.info.devices.join(', ') || 'Unknown'],
                    ['GPU offload', flag(r.info.offload)],
                    ['Context size', flag(r.info.context)],
                    ['Parallel requests', flag(r.info.parallel)],
                    ['Streaming', 'Checked per request'],
                    ['Cancellation', 'Local disconnect · server status unknown'],
                    ['Token counts', live ? 'Available for startup check · optional in streams' : 'Unknown'],
                    ['Transport', live ? 'Authenticated private Unix socket' : 'HTTP options advertised'],
                ]),
            )
            capabilities.append(
                el('p', '', 'Advertised options come from the runtime. Start a model to verify compatibility.'),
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
    function launchPanel(r: Registration, m: ModelInfo, c: Catalog) {
        const box = section('Run locally')
        if (!c.runtime || c.runtime.state !== 'current') {
            box.append(
                el('p', '', 'Check a trusted llama-server executable before launching.'),
                actions(button('Runtime settings', () => switchPane('runtime'))),
            )
            return
        }
        if (c.platform === 'win32') {
            box.append(el('p', '', 'Private launch requires macOS or Linux.'))
            return
        }
        const settings: Settings = drafts.get(r.digest) ?? {
            context: Math.min(m.context || 2048, 2048),
            slots: 1,
            threads: Math.min(8, c.cores),
            layers: 0,
            batch: 256,
            idle: 10,
        }
        if (drafts.size >= 128 && !drafts.has(r.digest)) drafts.delete(drafts.keys().next().value!)
        drafts.set(r.digest, settings)
        if (running()) box.append(el('p', '', 'Changes apply on the next launch.'))
        const labels = {
            context: 'Tokens per slot',
            slots: 'Parallel slots',
            threads: 'CPU threads',
            layers: 'GPU layers',
            batch: 'Batch size',
            idle: 'Idle minutes',
        }
        const details = el('details'),
            grid = el('div', 'planSettings')
        details.append(el('summary', '', 'Launch settings'), grid)
        const note = el('p'),
            start = button(
                'Run',
                () => {
                    if (!api || launching()) return
                    start.disabled = true
                    void launch(r.id, c.runtime!.id, { ...settings })
                },
                'runModel',
            )
        const summary = el('p')
        function preview() {
            start.dataset.valid = 'false'
            summary.textContent = ''
            try {
                const p = plan(settings, m, c.cores, c.ram)
                const all = combined(
                    p,
                    alive().flatMap((d) => (d.launch ? [d.launch] : [])),
                    c.ram,
                    c.cores,
                )
                start.dataset.valid = 'true'
                summary.textContent =
                    (p.layers ? p.layers + ' GPU layers' : 'CPU') +
                    ' · ' +
                    p.threads +
                    ' threads · ' +
                    p.total.toLocaleString() +
                    ' tokens total · ' +
                    p.slots +
                    (p.slots === 1 ? ' slot · ' : ' slots · ') +
                    p.idle +
                    ' min idle'
                note.textContent =
                    'Weights ' +
                    bytes(m.weightBytes) +
                    ' · FP16 KV cache ' +
                    (p.kv ? bytes(p.kv) : 'unknown') +
                    ' · Estimated ' +
                    bytes(p.low) +
                    ' – ' +
                    bytes(p.high) +
                    (p.kv ? '' : ' plus cache') +
                    ' · buffers and overhead ' +
                    p.overhead.map((n) => bytes(n)).join(' – ') +
                    ' · Combined ' +
                    bytes(all.low) +
                    ' – ' +
                    bytes(all.high) +
                    (all.unknown ? ' plus unknown cache' : '') +
                    ' / ' +
                    bytes(c.ram) +
                    ' RAM · ' +
                    all.threads +
                    ' threads. ' +
                    (all.risk ? 'Review placement and memory pressure.' : 'Estimates only.')
            } catch (e) {
                note.textContent = (e as Error).message
            }
            start.disabled = launching() || start.dataset.valid !== 'true'
        }
        for (const k of Object.keys(settings) as (keyof Settings)[]) {
            const label = el('label', '', labels[k]),
                input = el('input')
            input.type = 'number'
            input.min = String(limits[k][0])
            input.max = String(limits[k][1])
            input.value = String(settings[k])
            input.disabled = k === 'layers' && !c.runtime.info.offload
            input.oninput = () => {
                settings[k] = input.valueAsNumber
                preview()
            }
            label.append(input)
            grid.append(label)
        }
        refreshEstimate = preview
        preview()
        const key = 'parande.plans.v1.' + r.digest
        const name = el('input', 'presetInput')
        name.placeholder = 'Preset name'
        name.maxLength = 48
        name.setAttribute('aria-label', 'Preset name')
        const presets = el('select', 'presetInput')
        presets.setAttribute('aria-label', 'Launch preset')
        type Preset = { name: string; settings: Settings; runtime: string }
        let plans: Preset[] = []
        try {
            const list = JSON.parse(localStorage.getItem(key) ?? '[]')
            if (
                !Array.isArray(list) ||
                list.length > 32 ||
                list.some((v) => !v || typeof v.name !== 'string' || typeof v.runtime !== 'string' || !v.settings)
            )
                throw Error()
            plans = list
        } catch {
            message('Unreadable presets left untouched.')
            box.append(summary, details, note, actions(start))
            return
        }
        function renderPlans() {
            presets.replaceChildren(new Option('Load preset', ''))
            plans.forEach((p, i) => presets.add(new Option(p.name, String(i))))
        }
        function save(list: Preset[]) {
            try {
                localStorage.setItem(key, JSON.stringify(list))
                plans = list
                renderPlans()
                message('')
            } catch {
                message('Could not save presets.')
            }
        }
        renderPlans()
        presets.onchange = () => {
            if (!presets.value) return
            const p = plans[+presets.value]
            try {
                plan(p.settings, m, c.cores, c.ram)
            } catch {
                message('Preset exceeds model or host limits.')
                return
            }
            if (!c.runtimes?.some((d) => d.id === p.runtime && d.state === 'current')) {
                message('Check the runtime used by this preset.')
                return
            }
            Object.assign(settings, p.settings)
            name.value = p.name
            grid.querySelectorAll('input').forEach(
                (field, i) => (field.value = String(Object.values(settings)[i])),
            )
            preview()
            if (c.runtime?.id !== p.runtime) void run('useRuntime', p.runtime)
        }
        details.append(
            actions(
                presets,
                name,
                button('Save preset', () => {
                    const title = name.value.trim()
                    if (!title || start.dataset.valid !== 'true') {
                        message('Enter a preset name and valid settings.')
                        return
                    }
                    const rest = plans.filter((p) => p.name !== title)
                    if (rest.length === plans.length && rest.length >= 32) {
                        message('Remove an existing preset first.')
                        return
                    }
                    if (rest.length !== plans.length && !confirm('Replace this preset?')) return
                    save([...rest, { name: title, settings: { ...settings }, runtime: c.runtime!.id }])
                }),
                button('Remove', () => {
                    if (presets.value && confirm('Remove this preset?'))
                        save(plans.filter((_, i) => i !== +presets.value))
                }),
            ),
        )
        box.append(
            summary,
            details,
            note,
            actions(start, el('span', '', 'Private socket · ' + c.runtime.info.version)),
        )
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
            if (catalog) launchPanel(r, info, catalog)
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
            list.append(el('p', '', 'Open a GGUF file to inspect its architecture and tensors.'))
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
                    : 'No runtime registered.',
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
        refreshEstimate = () => {}
        const r = chosen()
        const isConsole = pane === 'console' || pane === 'chat' || pane === 'metrics'
        metrics?.(pane === 'metrics' && !page.hidden, current.id)
        if (pane !== 'chat') chat?.closeOptions()
        $('chatPane').hidden = pane !== 'chat'
        $('consolePane').hidden = pane !== 'console'
        content.hidden = isConsole
        $('modelRefresh').hidden = isConsole
        $('addModel').hidden = isConsole
        const title = isConsole
            ? current.launch?.modelName || current.file || 'Inference console'
            : pane === 'runtime'
              ? 'Inference runtime'
              : info?.name || r?.file || 'Local models'
        $('modelTitle').textContent = $('modelTitle').title = title
        $('modelSub').textContent = isConsole
            ? pane === 'chat'
                ? 'Conversation · Local'
                : 'Raw completion · Independent requests'
            : pane === 'runtime'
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
        if (isConsole) return
        if (pane === 'runtime') runtime()
        else if (pane === 'tensors' && info) tensors(info)
        else if (r) overview(r)
        else library()
    }
    function hide() {
        metrics?.(false)
        chat?.closeOptions()
        consoleView?.detach()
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
        canClose() {
            return (
                (!consoleView?.hasPending() && !chat?.pending()) ||
                confirm('Cancel pending requests and clear raw completions? Chats and deployments stay open.')
            )
        },
        console() {
            if (!running() && alive().length) report(alive().find((d) => d.phase === 'Ready') ?? alive()[0])
            switchPane('console')
            consoleView?.focus()
        },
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
            chat?.cancelAll()
            consoleView?.clear()
            message('')
            task.hidden = true
            content.replaceChildren()
            $('modelTitle').textContent = $('modelTitle').title = $('modelSub').textContent = ''
        },
        focus() {
            if (pane === 'metrics') {
                $('inferenceMetrics').focus()
                return
            }
            if (pane === 'chat') {
                chat?.focus()
                return
            }
            if (pane === 'console') {
                consoleView?.focus()
                return
            }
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
            function group(name: string, count: number) {
                const open = !folded.has(name)
                const header = button('', () => {
                    if (open) folded.add(name)
                    else folded.delete(name)
                    updateTree()
                })
                header.className = 'row group modelGroup' + (open ? ' open' : '')
                const arrow = icon('chev')
                arrow.classList.add('chevron')
                header.append(arrow, el('span', 'name', name), el('small', '', String(count)))
                header.setAttribute('aria-expanded', String(open))
                root.append(header)
                return open
            }
            if (group('Deployments', fleet.size)) {
                for (const d of [...fleet.values()].reverse()) {
                    const item = entry(
                        d.file?.replace(/\.gguf$/i, '') || 'Launch',
                        current.id === d.id && ['console', 'metrics'].includes(pane),
                        'term',
                        () => {
                            report(fleet.get(d.id!) ?? d)
                            message('')
                            switchPane(pane === 'chat' || pane === 'metrics' ? pane : 'console')
                        },
                    )
                    item.dataset.phase = d.phase
                    item.dataset.deployment = d.id!
                    item.classList.toggle('attached', current.id === d.id && pane === 'chat')

                    item.append(el('code', '', d.id!.slice(0, 5)), el('small', '', d.phase))
                    item.title = [d.file, d.id, d.detail].filter(Boolean).join(' · ')
                }
                if (!fleet.size) entry('Run from overview', false, 'plus', () => switchPane('summary'))
            }
            if (chat && group('Conversations', chat.threads.length)) {
                for (const t of chat.threads)
                    entry(t.title, pane === 'chat' && chat.active() === t, 'note', () => {
                        chat.choose(t)
                        switchPane('chat')
                        chat.focus()
                    })
            }
            if (group('Runtimes', catalog?.runtimes?.length ?? 0)) {
                for (const rt of catalog?.runtimes ?? [])
                    entry(
                        'llama-server ' + rt.info.version,
                        pane === 'runtime' && catalog?.runtime?.id === rt.id,
                        'term',
                        () => {
                            if (catalog?.runtime?.id === rt.id) switchPane('runtime')
                            else void run('useRuntime', rt.id)
                        },
                    ).append(el('small', '', rt.digest.slice(0, 7)))
                if (!catalog?.runtime) entry('Choose runtime', false, 'plus', () => switchPane('runtime'))
            }
            if (!group('Models', catalog?.models.length ?? 0)) return
            for (const r of catalog?.models ?? []) {
                const item = entry(
                    r.file,
                    r.id === selected && (pane === 'summary' || pane === 'tensors'),
                    'file',
                    () => choose(r),
                )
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
