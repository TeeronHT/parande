import type { Completion, Frame } from './inference.js'
import type { Exchange } from './chat.js'
export type Turn = Exchange & { phase: Frame['phase']; model: string; included: boolean; stats: string }
export type Thread = {
    id: string
    title: string
    system: string
    draft: string
    policy: 'Strict' | 'Sliding' | 'Manual'
    turns: Turn[]
}
export function thread(): Thread {
    return { id: crypto.randomUUID(), title: 'New chat', system: '', draft: '', policy: 'Sliding', turns: [] }
}
export function branch(t: Thread, index = t.turns.length): Thread {
    return {
        ...t,
        id: crypto.randomUUID(),
        title: (t.title + ' · copy').slice(0, 80),
        turns: structuredClone(t.turns.slice(0, index)),
        draft: t.turns[index]?.user ?? t.draft,
    }
}
export function chatInput(
    t: Thread,
    options: Pick<Completion, 'maxTokens' | 'temperature' | 'seed'>,
    preview: boolean,
    cache: boolean,
): Completion {
    const history = t.turns
        .filter((x) => x.phase === 'Completed' && x.assistant.trim() && (t.policy !== 'Manual' || x.included))
        .map(({ user, assistant }) => ({ user, assistant }))
    return {
        ...options,
        prompt: t.draft,
        chat: { system: t.system, history, sliding: t.policy === 'Sliding', preview, cache },
    }
}
export function restoreThread(text: string, id: string): Thread {
    const t: Thread = JSON.parse(text)
    if (
        !t ||
        t.id !== id ||
        !/^[a-f0-9-]{36}$/.test(id) ||
        ![t.title, t.system, t.draft].every((v) => typeof v === 'string') ||
        !['Strict', 'Sliding', 'Manual'].includes(t.policy) ||
        !Array.isArray(t.turns) ||
        t.turns.length > 64 ||
        !t.turns.every(
            (x) =>
                x &&
                [x.user, x.assistant, x.model, x.stats].every((v) => typeof v === 'string') &&
                typeof x.included === 'boolean' &&
                ['Completed', 'Cancelled', 'Failed', 'Timed out'].includes(x.phase),
        )
    )
        throw Error()
    return t
}
export function timing(f: Frame) {
    const ms = (n?: number) => (n == null ? '—' : Math.round(n) + ' ms')
    const duration = f.sent != null && f.ended != null ? f.ended - f.sent : 0
    return [
        f.phase,
        f.detail,
        f.budget ? `${f.budget.tokens} planned · ${f.budget.omitted} older pairs omitted` : '',
        'Wait ' + ms(f.sent == null ? undefined : f.sent - f.queued),
        'First text ' + ms(f.first == null || f.sent == null ? undefined : f.first - f.sent),
        'Total ' + ms(f.ended == null ? undefined : f.ended - f.queued),
        `Tokens ${f.inputTokens ?? '—'} in / ${f.outputTokens ?? '—'} out`,
        duration && f.outputTokens
            ? ((1000 * f.outputTokens) / duration).toFixed(1) + ' output tok/s incl. prompt'
            : '',
    ]
        .filter(Boolean)
        .join(' · ')
}
export function markdown(t: Thread) {
    // Fence all untrusted text, including titles, so exported HTML and images stay inert.
    const block = (s: string) => {
        let width = 3
        for (const run of s.matchAll(/`+/g)) width = Math.max(width, run[0].length + 1)
        const fence = '`'.repeat(width)
        return fence + '\n' + s + '\n' + fence
    }
    return [
        '# Conversation',
        block(t.title),
        ...(t.system ? ['## System', block(t.system)] : []),
        ...t.turns.flatMap((x) => ['## You', block(x.user), '## Assistant · ' + x.phase, block(x.assistant)]),
    ].join('\n\n')
}
