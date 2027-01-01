import { $, el, input, select } from './dom.js'
import {
    branch,
    thread,
    chatInput,
    restoreThread,
    markdown,
    timing,
    type Thread,
    type Turn,
} from '../core/conversation.js'
import type { DeploymentState } from '../core/deployment.js'
import type { Bridge } from '../core/types.js'
import { highlight, languages } from '../editor/text.js'

function button(label: string, fn: () => void) {
    const b = el('button', '', label)
    b.onclick = fn
    return b
}
function copy(value: string) {
    const b = button('Copy', async () => {
        try {
            await navigator.clipboard.writeText(value)
            b.textContent = 'Copied'
        } catch {
            b.textContent = 'Select and copy'
        }
    })
    return b
}
function render(body: HTMLElement, text: string) {
    // Only editor-generated spans are markup. Model HTML and links are always text.
    if (text.length > 32000 || text.split(/[*`]/).length > 1500) {
        body.textContent = text
        return
    }
    const chunks = text.split(/^```([a-zA-Z0-9+#.-]*)[ \t]*\r?$/gm)
    if (chunks.length > 128) {
        body.textContent = text
        return
    }
    for (let i = 0; i < chunks.length; i += 4) {
        for (const s of chunks[i].split(/(\*\*[^*\n]+\*\*|`[^`\n]+`)/g)) {
            if (s.startsWith('**') && s.endsWith('**') && s.length > 4)
                body.append(el('strong', '', s.slice(2, -2)))
            else if (s.startsWith('`') && s.endsWith('`') && s.length > 2)
                body.append(el('code', '', s.slice(1, -1)))
            else body.append(s)
        }
        if (i + 2 < chunks.length) {
            const lang = chunks[i + 1].toLowerCase(),
                code = chunks[i + 2].replace(/^\r?\n/, '')
            const bar = el('div', 'modelActions', lang || 'code'),
                pre = el('pre')
            bar.append(el('span', 'fill'), copy(code))
            const name = Object.hasOwn(languages, lang)
                ? languages[lang]
                : Object.values(languages).find((x) => x.toLowerCase() === lang)
            pre.innerHTML = highlight(code, name ?? 'Plain Text')
            body.append(bar, pre)
        }
    }
}
const prefix = 'parande.chat.v1.'
export function chatView(api: Bridge, tree: () => void) {
    const threads: Thread[] = [],
        saved = new Set<string>()
    const draft = $<HTMLTextAreaElement>('chatDraft'),
        system = $<HTMLTextAreaElement>('chatSystem'),
        log = $('chatLog'),
        policy = select('chatPolicy'),
        title = input('chatTitle'),
        notice = $('chatNotice')
    let state: DeploymentState = { phase: 'Stopped', detail: '' }
    const jobs = new Map<Thread, { deployment: string; id?: string; cancel: boolean; turn?: Turn }>()
    const destinations = new WeakMap<Thread, string>()
    const warnings = new Map<Thread, string>()
    let invalid = false
    try {
        for (const key of Object.keys(localStorage)
            .filter((k) => k.startsWith(prefix))
            .slice(0, 32)) {
            try {
                const t = restoreThread(localStorage.getItem(key)!, key.slice(prefix.length))
                threads.push(t)
                saved.add(t.id)
            } catch {
                invalid = true
            }
        }
    } catch {
        invalid = true
    }
    let current = thread()
    if (threads.length < 32) threads.unshift(current)
    else current = threads[0]
    const warn = (s: string) => {
        notice.textContent = s
    }
    function persist(t: Thread) {
        if (!saved.has(t.id)) return
        try {
            const live = jobs.get(t)?.turn
            localStorage.setItem(prefix + t.id, JSON.stringify({ ...t, turns: t.turns.filter((x) => x !== live) }))
            warnings.delete(t)
        } catch {
            warnings.set(t, 'Local save failed. Export before closing.')
            if (t === current) warn(warnings.get(t)!)
        }
    }
    function controls() {
        const busy = jobs.has(current)
        for (const id of ['chatSend', 'chatPreview'])
            $<HTMLButtonElement>(id).disabled = busy || state.phase !== 'Ready'
        $<HTMLButtonElement>('chatCancel').disabled = !busy
        for (const id of [
            'chatTokens',
            'chatDelete',
            'chatDuplicate',
            'chatJson',
            'chatMarkdown',
            'chatSave',
            'chatPolicy',
            'chatSystem',
            'chatCache',
        ])
            $<HTMLButtonElement>(id).disabled = busy
        $('chatSave').textContent = saved.has(current.id) ? 'Forget saved copy' : 'Save locally'
        $('chatPrivacy').textContent = saved.has(current.id) ? 'Saved locally' : 'Temporary'
        $('chatCapacity').textContent =
            state.phase === 'Ready'
                ? String(state.launch?.context ?? '—') + ' context per slot'
                : 'Select a ready deployment'
    }
    function draw() {
        log.replaceChildren()
        if (!current.turns.length)
            log.append(
                el(
                    'p',
                    'chatEmpty',
                    'Start a conversation. Only selected messages and your system instructions go to the local model.',
                ),
            )
        current.turns.forEach((x, i) => {
            const row = el('article'),
                bar = el('div', 'modelActions', 'You')
            bar.append(
                el('span', 'fill'),
                copy(x.user),
                button('Edit in branch', () => add(branch(current, i))),
            )
            if (current.policy === 'Manual' && x.phase === 'Completed') {
                const check = el('input')
                check.type = 'checkbox'
                check.checked = x.included
                check.disabled = jobs.has(current)
                check.onchange = () => {
                    x.included = check.checked
                    edited()
                }
                bar.append('Include', check)
            }
            const response = el('div', 'modelActions', x.model),
                body = el('div', 'chatText')
            if (x === jobs.get(current)?.turn) {
                body.id = 'chatStream'
                body.textContent = x.assistant
            } else {
                response.append(
                    el('span', 'fill'),
                    copy(x.assistant),
                    button('Regenerate', () => {
                        if (add(branch(current, i))) void submit(false)
                    }),
                )
                render(body, x.assistant)
            }
            const metrics = el('details', 'turnMetrics')
            metrics.append(el('summary', '', x.phase + ' · Request details'), el('small', '', x.stats || x.phase))
            row.append(bar, el('div', 'chatText', x.user), response, body, metrics)
            log.append(row)
        })
        log.scrollTop = log.scrollHeight
        controls()
    }
    input('chatTokens').oninput = () => {
        $('chatFormatted').textContent = ''
        warn('')
    }
    function edited() {
        $('chatFormatted').textContent = ''
        warn('')
        persist(current)
    }
    function choose(t: Thread) {
        closeOptions()
        current = t
        draft.value = t.draft
        system.value = t.system
        policy.value = t.policy
        title.value = t.title
        $('chatFormatted').textContent = ''
        warn(warnings.get(t) ?? (invalid ? 'Some saved chats could not be read and were left untouched.' : ''))
        draw()
        tree()
    }
    function add(t: Thread) {
        if (threads.length >= 32) {
            warn('Close or delete a conversation first.')
            return false
        }
        if (t.turns.length && destinations.has(current)) destinations.set(t, destinations.get(current)!)
        threads.unshift(t)
        choose(t)
        draft.focus()
        return true
    }
    draft.oninput = () => {
        current.draft = draft.value
        edited()
    }
    title.onchange = () => {
        current.title = title.value.trim() || 'New chat'
        title.value = current.title
        persist(current)
        tree()
    }
    system.oninput = () => {
        current.system = system.value
        edited()
    }
    policy.onchange = () => {
        current.policy = policy.value as Thread['policy']
        edited()
        draw()
    }
    $('chatNew').onclick = () => add(thread())
    $('chatDuplicate').onclick = () => add(branch(current))
    $('chatDelete').onclick = () => {
        if (!confirm('Delete this conversation and any local copy?')) return
        localStorage.removeItem(prefix + current.id)
        saved.delete(current.id)
        warnings.delete(current)
        threads.splice(threads.indexOf(current), 1)
        if (!threads.length) threads.push(thread())
        choose(threads[0])
    }
    $('chatSave').onclick = () => {
        if (saved.has(current.id)) {
            localStorage.removeItem(prefix + current.id)
            saved.delete(current.id)
            warnings.delete(current)
            warn('Local copy removed.')
        } else if (
            confirm(
                'Save this conversation, instructions and drafts in plain text in this application profile? Future edits will be saved automatically.',
            )
        ) {
            saved.add(current.id)
            persist(current)
            if (warnings.has(current)) saved.delete(current.id)
        }
        controls()
        tree()
    }
    for (const json of [true, false])
        $(json ? 'chatJson' : 'chatMarkdown').onclick = () => {
            const t = current
            void api
                .saveAs(
                    json ? 'conversation.json' : 'conversation.md',
                    json ? JSON.stringify({ ...t, draft: '' }, null, 2) : markdown(t),
                )
                .catch(() => warn('Export failed. Choose a new file.'))
        }
    async function submit(preview: boolean) {
        const t = current,
            deployment = state.id
        if (!deployment || state.phase !== 'Ready' || jobs.has(t)) return
        if (t.turns.length >= 64) {
            warn('Conversation limit reached. Start a new chat.')
            return
        }
        const model = state.launch?.modelName || 'Assistant'
        if (t.turns.reduce((sum, x) => sum + x.user.length + x.assistant.length, 0) > 1_000_000) {
            warn('Conversation size limit reached. Export or start another chat.')
            return
        }
        const value = chatInput(
            t,
            {
                maxTokens: input('chatTokens').valueAsNumber,
                temperature: input('chatTemp').valueAsNumber,
                seed: input('chatSeed').value ? input('chatSeed').valueAsNumber : undefined,
            },
            preview,
            input('chatCache').checked,
        )
        const destination = deployment
        if (
            destinations.get(t) !== destination &&
            value.chat?.history.length &&
            !confirm(
                'Send this conversation history to ' +
                    model +
                    ' on local deployment ' +
                    deployment.slice(0, 5) +
                    '?',
            )
        )
            return
        destinations.set(t, destination)
        const job: { deployment: string; id?: string; cancel: boolean; turn?: Turn } = {
            deployment,
            cancel: false,
        }
        jobs.set(t, job)
        controls()
        warn('Checking context…')
        $('chatFormatted').textContent = ''
        let output = '',
            status = ''
        try {
            const response = await api.inference({ action: 'send', deployment, input: value })
            if (!('id' in response)) {
                status = 'error' in response ? response.error : 'Submission failed.'
                return
            }
            const id = (job.id = response.id)
            if (job.cancel) await api.inference({ action: 'cancel', deployment, id })
            if (!preview) {
                job.turn = {
                    user: value.prompt,
                    assistant: '',
                    model,
                    phase: 'Waiting',
                    included: true,
                    stats: '',
                }
                t.turns.push(job.turn)
                if (t === current) draw()
            }
            while (true) {
                const result = await api.inference({ action: 'read', deployment, id, offset: output.length })
                if (!('frame' in result)) throw Error()
                const f = result.frame
                output += f.text
                if (job.turn) {
                    job.turn.assistant = output
                    job.turn.phase = f.phase
                    job.turn.stats = timing(f)
                }
                if (t === current) {
                    const follow = log.scrollHeight - log.clientHeight - log.scrollTop < 48
                    if (job.turn) {
                        const stream = $('chatStream')
                        stream.textContent = output
                        const summary = stream.nextElementSibling?.querySelector('summary')
                        if (summary) summary.textContent = f.phase
                    }
                    if (follow) log.scrollTop = log.scrollHeight
                    warn(
                        f.budget
                            ? `${f.budget.tokens} input · ${value.maxTokens} reserved · ${f.budget.omitted} older pairs omitted`
                            : f.phase,
                    )
                }
                if (f.ended != null) {
                    status = f.detail || f.phase
                    if (f.phase === 'Completed') {
                        if (preview && t === current && deployment === state.id && t.draft === value.prompt) {
                            $('chatFormatted').textContent = output
                            if ($('chatInspection').matches(':popover-open'))
                                $('chatFormatted').scrollIntoView({ block: 'nearest' })
                            status = `Template preview · ${f.inputTokens} input · ${value.maxTokens} reserved · ${f.budget?.omitted ?? 0} older pairs omitted`
                        } else if (!preview && t.draft === value.prompt) {
                            t.draft = ''
                            if (t === current) draft.value = ''
                        }
                    }
                    break
                }
                await new Promise((r) => setTimeout(r, 60))
            }
        } catch {
            status = 'Request interrupted. Partial output excluded from context.'
            if (job.turn) {
                job.turn.phase = 'Failed'
                job.turn.stats = status
            }
        } finally {
            if (job.id) void api.inference({ action: 'release', deployment, id: job.id }).catch(() => {})
            jobs.delete(t)
            if (!preview) persist(t)
            if (current === t) {
                warn(warnings.get(t) ?? status)
                if (!preview) draw()
                controls()
            }
            tree()
        }
    }
    $('chatSend').onclick = () => void submit(false)
    $('chatPreview').onclick = () => void submit(true)
    $('chatCancel').onclick = () => {
        const j = jobs.get(current)
        if (j) {
            j.cancel = true
            if (j.id)
                void api
                    .inference({ action: 'cancel', id: j.id, deployment: j.deployment })
                    .catch(() => warn('Cancellation unconfirmed.'))
        }
    }
    draft.onkeydown = (e) => {
        if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && !e.isComposing) {
            e.preventDefault()
            if (!e.repeat) void submit(false)
        }
    }
    draw()
    title.value = current.title
    draft.value = current.draft
    system.value = current.system
    policy.value = current.policy
    if (invalid) warn('Some saved chats could not be read and were left untouched.')
    function closeOptions() {
        for (const pop of document.querySelectorAll<HTMLElement>('#chatPane [popover]:popover-open'))
            pop.hidePopover()
    }
    $('chatOptions').addEventListener('click', closeOptions)
    return {
        closeOptions,
        threads,
        active: () => current,
        choose,
        focus: () => draft.focus(),
        report(next: DeploymentState) {
            if (state.id !== next.id) {
                warn(warnings.get(current) ?? '')
                $('chatFormatted').textContent = ''
                input('chatCache').checked = false
            }
            state = next
            controls()
        },
        cancelAll() {
            for (const j of jobs.values()) {
                j.cancel = true
                if (j.id)
                    void api.inference({ action: 'cancel', deployment: j.deployment, id: j.id }).catch(() => {})
            }
        },
        pending: () => jobs.size > 0,
    }
}
