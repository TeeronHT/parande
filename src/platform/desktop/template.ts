import type { ClientRequest, RequestOptions, IncomingMessage } from 'node:http'
import { ModelError } from '../../core/models.js'
import type { Message } from '../../core/chat.js'

// Use only the same authenticated deployment socket as generation.
export function templateReader(
    socketPath: string,
    key: string,
    verify: () => Promise<void>,
    open: (opts: RequestOptions) => ClientRequest,
    signal: AbortSignal,
) {
    async function post(path: '/apply-template' | '/tokenize', body: unknown) {
        await verify()
        signal.throwIfAborted()
        const req = open({
            socketPath,
            path,
            method: 'POST',
            agent: false,
            signal,
            headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
        })
        try {
            const res = await new Promise<IncomingMessage>((resolve, reject) => {
                req.once('error', reject)
                req.once('response', resolve)
                req.end(JSON.stringify(body))
            })
            if (res.statusCode !== 200) throw Error()
            const parts: Buffer[] = []
            let size = 0
            for await (const part of res) {
                if ((size += part.length) > 4 * 1024 * 1024) throw Error()
                parts.push(part)
            }
            return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(parts)))
        } catch {
            throw new ModelError(
                'Chat template or tokenizer unavailable. Check model compatibility or use raw completion.',
            )
        } finally {
            req.destroy()
        }
    }
    return async (messages: Message[]) => {
        const formatted = (await post('/apply-template', { messages, add_generation_prompt: true }))?.prompt
        if (typeof formatted !== 'string' || !formatted || formatted.length > 262144)
            throw new ModelError('Invalid or excessive formatted prompt.')
        const ids = (await post('/tokenize', { content: formatted, add_special: true, parse_special: true }))
            ?.tokens
        if (!Array.isArray(ids) || !ids.every((x) => Number.isSafeInteger(x) && x >= 0))
            throw new ModelError('Invalid token count.')
        return { formatted, tokens: ids.length }
    }
}
