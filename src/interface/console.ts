import type { Bridge } from '../core/types.js'
import type { DeploymentState } from '../core/deployment.js'
import { historyLimit, type Completion, type Frame } from '../core/inference.js'
import { $, el, input } from './dom.js'
type Item = { input: Completion; frame: Frame; output: string; button: HTMLButtonElement }
const ms = (n?: number) => (n == null || !Number.isFinite(n) ? '—' : Math.round(n) + ' ms')
export function inferenceConsole(api: Bridge) {
    const root = $('consolePane'),
        history = $('requestList'),
        output = $('completionOutput')
    const send = $<HTMLButtonElement>('submitPrompt'),
        cancel = $<HTMLButtonElement>('cancelPrompt'),
        retry = $<HTMLButtonElement>('retryPrompt')
    let prompt = $<HTMLTextAreaElement>('promptText')
    const items: Item[] = []
    let active: Item | undefined,
        state: DeploymentState = { phase: 'Stopped', detail: '' },
        epoch = 0,
        pending = false
    const warning = (text = '') => {
        $('consoleWarning').textContent = text
    }
    function controls() {
        const live = state.phase === 'Ready'
        send.disabled = !live || pending
        retry.disabled = !live || pending || !active || active.frame.ended == null
        cancel.disabled = !live || !active || active.frame.ended != null
    }
    function paint(select = false) {
        const f = active?.frame
        controls()
        const follow = select || output.scrollHeight - output.clientHeight - output.scrollTop < 32
        if (output.textContent !== (active?.output ?? '')) output.textContent = active?.output ?? ''
        if (follow) output.scrollTop = output.scrollHeight
        $('requestState').textContent = f
            ? [f.phase, f.detail].filter(Boolean).join(' · ')
            : state.phase === 'Ready'
              ? 'Ready for a raw text prompt'
              : 'Start a model from Overview to send a prompt.'
        $('requestTiming').textContent = f
            ? [
                  'Wait ' + ms(f.sent == null ? undefined : f.sent - f.queued),
                  'First text ' + ms(f.first == null ? undefined : f.first - f.queued),
                  'Total ' + ms(f.ended == null ? undefined : f.ended - f.queued),
                  'Tokens in / out  ' + (f.inputTokens ?? '—') + ' / ' + (f.outputTokens ?? '—'),
              ].join('   ·   ')
            : ''
        $('requestIdentity').textContent = f ? 'Request ' + f.id : ''
        $('submittedText').textContent = active?.input.prompt ?? ''
        $('submitted').hidden = !active
    }
    function choose(row: Item) {
        active = row
        for (const item of items) item.button.setAttribute('aria-pressed', String(row === item))
        paint(true)
    }
    function update(row: Item) {
        row.button.textContent = String(items.indexOf(row) + 1).padStart(2, '0') + '  ' + row.frame.phase
        if (row === active) paint()
    }
    async function poll(row: Item) {
        // Each request has at most one outstanding read. The desktop host bounds the retained output.
        while (items.includes(row) && row.frame.ended === undefined) {
            const f = row.frame
            const reply = await api
                .inference({ action: 'read', deployment: f.deployment, id: f.id, offset: row.output.length })
                .catch(() => undefined)
            if (!items.includes(row) || row.frame.ended !== undefined) return
            if (!reply || !('frame' in reply)) {
                row.frame.phase = 'Failed'
                row.frame.detail = 'Request unavailable. Check deployment status.'
                row.frame.ended = NaN
            } else {
                row.output += reply.frame.text
                row.frame = reply.frame
            }
            update(row)
            if (row.frame.ended === undefined) await new Promise((r) => setTimeout(r, 60))
        }
    }
    async function submit(previous?: Completion) {
        if (pending || state.phase !== 'Ready' || !state.id) return
        const deployment = state.id,
            token = epoch
        if (items.length >= historyLimit) {
            warning('Clear the console to start a new set of requests.')
            return
        }
        const seed = input('promptSeed')
        const value = previous ?? {
            prompt: prompt.value,
            maxTokens: input('promptTokens').valueAsNumber,
            temperature: input('promptTemp').valueAsNumber,
            seed: seed.value === '' ? undefined : seed.valueAsNumber,
        }
        pending = true
        controls()
        warning()
        const result = await api.inference({ action: 'send', deployment, input: value }).catch(() => undefined)
        if (epoch !== token || deployment !== state.id) {
            if (result && 'id' in result) void api.inference({ action: 'release', deployment, id: result.id })
            return
        }
        pending = false
        controls()
        if (!result || !('id' in result)) {
            warning(
                result && 'error' in result
                    ? result.error
                    : 'Could not confirm submission. Check before retrying.',
            )
            return
        }
        const button = el('button')
        const item: Item = {
            button,
            input: value,
            frame: { deployment, id: result.id, offset: 0, phase: 'Waiting', queued: 0, text: '', detail: '' },
            output: '',
        }
        button.onclick = () => choose(item)
        items.push(item)
        history.append(button)
        choose(item)
        update(item)
        history.scrollLeft = history.scrollWidth
        if (!previous && prompt.value === value.prompt) prompt.value = ''
        if (!root.hidden && !$('modelsPage').hidden) prompt.focus({ preventScroll: true })
        void poll(item)
    }
    function bind() {
        prompt.onkeydown = (e) => {
            if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && !e.isComposing) {
                e.preventDefault()
                if (!e.repeat) void submit()
            }
        }
    }
    bind()
    function detach() {
        const replacement = prompt.cloneNode() as HTMLTextAreaElement
        replacement.value = prompt.value
        prompt.replaceWith(replacement)
        prompt = replacement
        bind()
    }
    function clear() {
        epoch++
        pending = false
        if (state.id)
            void api
                .inference({ action: 'clear', deployment: state.id })
                .catch(() => warning('Desktop unavailable. Stop the deployment before retrying.'))
        items.length = 0
        active = undefined
        history.replaceChildren()
        prompt.value = ''
        detach()
        warning()
        paint()
    }
    send.onclick = () => void submit()
    cancel.onclick = () => {
        if (active)
            void api
                .inference({ action: 'cancel', deployment: active.frame.deployment, id: active.frame.id })
                .catch(() => warning('Cancellation could not be confirmed.'))
    }
    retry.onclick = () => {
        if (active) void submit(active.input)
    }
    $('clearPrompts').onclick = () => {
        if (
            (!pending && !items.some((i) => i.frame.ended == null)) ||
            confirm('Cancel outstanding requests and clear this console?')
        ) {
            clear()
            prompt.focus()
        }
    }
    return {
        hasPending: () => pending || items.some((i) => i.frame.ended == null),
        clear,
        detach,
        focus: () => prompt.focus(),
        report(next: DeploymentState) {
            const changed = state.id !== next.id
            if (changed && state.id) {
                // Preserve unsent edits while dropping the previous model's request history.
                const draft = prompt.value
                clear()
                prompt.value = draft
            }
            if (next.phase === 'Ready' && state.phase !== 'Ready' && next.launch)
                input('promptTokens').value = String(Math.min(256, next.launch.context - 1))
            state = next
            const plan = next.launch
            $('activePlan').textContent = plan
                ? [
                      plan.version,
                      plan.threads + ' threads',
                      plan.layers + ' GPU layers',
                      plan.context + ' tokens × ' + plan.slots,
                      'Batch ' + plan.batch,
                      'FP16 cache',
                      plan.idle + ' min idle',
                  ].join(' · ')
                : 'No active plan'
            $('planIdentity').textContent = plan
                ? 'Deployment ' +
                  next.id +
                  '\nModel SHA-256 ' +
                  plan.modelDigest +
                  '\nRuntime SHA-256 ' +
                  plan.runtimeDigest
                : ''
            if (['Stopped', 'Failed'].includes(next.phase)) {
                for (const item of items)
                    if (item.frame.ended == null) {
                        item.frame.phase = next.phase === 'Failed' ? 'Failed' : 'Cancelled'
                        item.frame.detail = 'Deployment ended.'
                        item.frame.ended = NaN
                        update(item)
                    }
            }
            paint()
        },
    }
}
