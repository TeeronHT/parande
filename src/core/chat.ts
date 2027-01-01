import { ModelError } from './models.js'

export type Exchange = { user: string; assistant: string }
export type Chat = {
    system: string
    history: Exchange[]
    sliding: boolean
    preview: boolean
    cache: boolean
}
export type Message = { role: 'system' | 'user' | 'assistant'; content: string }
export type Budget = { tokens: number; omitted: number }
export function validateChat(c: Chat): Chat {
    if (
        !c ||
        typeof c.system !== 'string' ||
        c.system.length > 8192 ||
        !Array.isArray(c.history) ||
        c.history.length > 64 ||
        [c.sliding, c.preview, c.cache].some((v) => typeof v !== 'boolean')
    )
        throw new ModelError('Invalid chat settings or more than 64 exchanges.')
    let size = c.system.length
    const history = c.history.map((pair) => {
        if (
            !pair ||
            typeof pair.user !== 'string' ||
            typeof pair.assistant !== 'string' ||
            !pair.user.trim() ||
            !pair.assistant.trim() ||
            (size += pair.user.length + pair.assistant.length) > 262144
        )
            throw new ModelError('Invalid or excessive conversation. Select fewer turns.')
        return { user: pair.user, assistant: pair.assistant }
    })
    return { system: c.system, history, sliding: c.sliding, preview: c.preview, cache: c.cache }
}
export async function fitChat(
    c: Chat,
    prompt: string,
    capacity: number,
    measure: (messages: Message[]) => Promise<{ tokens: number; formatted: string }>,
) {
    async function attempt(omitted: number) {
        const messages: Message[] = []
        if (c.system.trim()) messages.push({ role: 'system', content: c.system })
        for (const pair of c.history.slice(omitted))
            messages.push({ role: 'user', content: pair.user }, { role: 'assistant', content: pair.assistant })
        messages.push({ role: 'user', content: prompt })
        const result = await measure(messages)
        if (!Number.isSafeInteger(result.tokens) || result.tokens < 1)
            throw new ModelError('Token count unavailable.')
        return { ...result, omitted, messages }
    }
    let low = 0,
        high = c.history.length
    const first = await attempt(0)
    if (first.tokens <= capacity) return first
    if (!c.sliding || !high)
        throw new ModelError(
            `Input needs ${first.tokens} tokens. ${capacity} available after reserving output. Reduce input or output.`,
        )
    let best = await attempt(high)
    if (best.tokens > capacity) throw new ModelError('System and current message exceed available context.')
    while (low + 1 < high) {
        const mid = Math.floor((low + high) / 2),
            candidate = await attempt(mid)
        if (candidate.tokens <= capacity) {
            best = candidate
            high = mid
        } else low = mid
    }
    return best
}
