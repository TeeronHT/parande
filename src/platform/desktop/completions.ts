import { validateChat, fitChat, type Budget } from '../../core/chat.js'
import { templateReader } from './template.js'
import { request, type RequestOptions, type ClientRequest } from 'node:http'
import { randomUUID } from 'node:crypto'
import { ModelError } from '../../core/models.js'
import {
    historyLimit,
    outputLimit,
    type Command,
    type Completion,
    type Measurement,
    type Reply,
} from '../../core/inference.js'

type Usage = Pick<
    Measurement,
    'inputTokens' | 'outputTokens' | 'finish' | 'cached' | 'promptMs' | 'decodeMs' | 'decoded'
>
type Emit = (text: string) => void
export type Generate = (
    input: Completion,
    emit: Emit,
    signal: AbortSignal,
    context?: number,
    budget?: (b: Budget) => void,
) => Promise<Usage>
const invalid = () => new ModelError('Invalid or incomplete response from the model.')
const count = (x: unknown) => (typeof x === 'number' && Number.isSafeInteger(x) && x >= 0 ? x : undefined)
// SSE events may straddle network chunks, UTF-8 characters and CRLF boundaries.
export async function parseStream(
    chunks: AsyncIterable<Uint8Array>,
    emit: Emit,
    limit: number,
    chat = false,
): Promise<Usage> {
    const decoder = new TextDecoder('utf-8', { fatal: true })
    const usage: Usage = {}
    let buffer = '',
        data = '',
        size = 0,
        events = 0,
        output = 0,
        received = false
    function dispatch() {
        const raw = data.trim()
        data = ''
        if (!raw) return false
        if (++events > 16384) throw invalid()
        if (raw === '[DONE]') {
            if (!received && usage.finish !== 'stop') throw invalid()
            return true
        }
        let parsed
        try {
            parsed = JSON.parse(raw)
        } catch {
            throw invalid()
        }
        if (!parsed || parsed.error || !Array.isArray(parsed.choices) || parsed.choices.length > 1) throw invalid()
        const timings = parsed.timings
        if (timings) {
            const valid = (x: number) => Number.isFinite(x) && x >= 0 && x <= 3600000
            if (valid(timings.prompt_ms)) usage.promptMs = timings.prompt_ms
            if (valid(timings.predicted_ms)) usage.decodeMs = timings.predicted_ms
            if ((count(timings.predicted_n) ?? Infinity) <= limit) usage.decoded = timings.predicted_n
        }
        if (parsed.usage) {
            usage.inputTokens = count(parsed.usage.prompt_tokens)
            usage.outputTokens = count(parsed.usage.completion_tokens)
            const cached = count(parsed.usage.prompt_tokens_details?.cached_tokens)
            if (cached != null && usage.inputTokens != null && cached <= usage.inputTokens) usage.cached = cached
            if ((usage.outputTokens ?? 0) > limit) throw invalid()
        }
        const choice = parsed.choices[0]
        if (!choice) {
            if (!parsed.usage) throw invalid()
            return false
        }
        if (choice.index != null && choice.index !== 0) throw invalid()
        if (chat) {
            const delta = choice.delta
            if (
                !delta ||
                typeof delta !== 'object' ||
                delta.tool_calls ||
                delta.function_call ||
                (delta.role && delta.role !== 'assistant')
            )
                throw invalid()
            choice.text = delta.content ?? ''
        }
        if (typeof choice.text !== 'string') throw invalid()
        if (choice.finish_reason != null) {
            if (!['stop', 'length', 'content_filter'].includes(choice.finish_reason)) throw invalid()
            usage.finish = choice.finish_reason
        }
        if (choice.text) {
            output += choice.text.length
            if (output > outputLimit) throw new ModelError('Response reached the local output limit.')
            received = true
            emit(choice.text)
        }
        return false
    }
    for await (const chunk of chunks) {
        size += chunk.byteLength
        if (size > 8 * 1024 ** 2) throw new ModelError('Response exceeded the stream limit.')
        buffer += decoder.decode(chunk, { stream: true })
        let start = 0
        for (;;) {
            const end = buffer.indexOf('\n', start)
            if (end < 0) break
            const line = buffer.slice(start, end).replace(/\r$/, '')
            start = end + 1
            if (line.length > 65536) throw invalid()
            if (!line) {
                if (dispatch()) return usage
            } else if (line.startsWith('data:')) {
                data += line.slice(5) + '\n'
                if (data.length > 65536) throw invalid()
            }
        }
        buffer = buffer.slice(start)
        if (buffer.length > 65536) throw invalid()
    }
    decoder.decode()
    throw invalid()
}
export function generator(
    socketPath: string,
    key: string,
    model: string,
    verify: () => Promise<void>,
    open: (options: RequestOptions) => ClientRequest = request,
): Generate {
    return async (input, emit, signal, context, budget) => {
        let messages
        if (input.chat) {
            if (!context) throw invalid()
            const result = await fitChat(
                input.chat,
                input.prompt,
                context - input.maxTokens,
                templateReader(socketPath, key, verify, open, signal),
            )
            budget?.({ tokens: result.tokens, omitted: result.omitted })
            if (input.chat.preview) {
                emit(result.formatted)
                return { inputTokens: result.tokens }
            }
            messages = result.messages
        }
        await verify()
        signal.throwIfAborted()
        const payload = JSON.stringify({
            model,
            ...(messages ? { messages } : { prompt: input.prompt }),
            max_tokens: input.maxTokens,
            temperature: input.temperature,
            seed: input.seed,
            stream: true,
            stream_options: { include_usage: true },
            cache_prompt: input.chat?.cache ?? false,
        })
        const req = open({
            socketPath,
            path: messages ? '/v1/chat/completions' : '/v1/completions',
            method: 'POST',
            agent: false,
            signal,
            headers: {
                'Content-Type': 'application/json',
                Authorization: 'Bearer ' + key,
                Accept: 'text/event-stream',
            },
        })
        try {
            const response = await new Promise<import('node:http').IncomingMessage>((ok, fail) => {
                req.once('error', fail)
                req.once('response', ok)
                req.end(payload)
            })
            if (response.statusCode !== 200)
                throw new ModelError(
                    response.statusCode === 400 || response.statusCode === 413
                        ? 'Request rejected. Check prompt length and context.'
                        : 'Runtime rejected the request.',
                )
            if (!/^text\/event-stream(?:;|$)/i.test(response.headers['content-type'] ?? '')) throw invalid()
            return await parseStream(response, emit, input.maxTokens, !!messages)
        } finally {
            req.destroy()
        }
    }
}

type Job = {
    metric: Measurement
    budget?: Budget
    input?: Completion
    text: string
    detail: string
    controller: AbortController
    timer: NodeJS.Timeout
}
function validated(value: unknown, context: number): Completion {
    const c = value as Completion
    if (
        !c ||
        typeof c.prompt !== 'string' ||
        !c.prompt.trim() ||
        Buffer.byteLength(c.prompt) > 32768 ||
        c.prompt.includes('\0')
    )
        throw new ModelError('Enter a prompt up to 32 KiB.')
    if (!Number.isInteger(c.maxTokens) || c.maxTokens < 1 || c.maxTokens > Math.min(context - 1, 4096))
        throw new ModelError('Output limit must fit the context and be at most 4096 tokens.')
    if (
        !Number.isFinite(c.temperature) ||
        c.temperature < 0 ||
        c.temperature > 2 ||
        (c.seed !== undefined && (!Number.isInteger(c.seed) || c.seed < 0 || c.seed > 2147483647))
    )
        throw new ModelError('Invalid temperature or seed.')
    return {
        ...(c.chat === undefined ? {} : { chat: validateChat(c.chat) }),
        prompt: c.prompt,
        maxTokens: c.maxTokens,
        temperature: c.temperature,
        seed: c.seed,
    }
}
export class Requests {
    private jobs = new Map<string, Job>()
    private live = new Set<Job>()
    private closed = false
    constructor(
        private deployment: string,
        private slots: number,
        private context: number,
        private generate: Generate,
        private activity: (running: number, waiting: number) => void,
        private timeout = 120000,
        private observe: (event: Measurement) => void = () => {},
    ) {}
    private waiting() {
        return [...this.jobs.values()].filter((j) => j.metric.phase === 'Waiting')
    }
    private record(j: Job) {
        this.observe({ ...j.metric })
    }
    private finish(j: Job, phase: Measurement['phase'], detail: string) {
        if (j.metric.ended !== undefined) return
        clearTimeout(j.timer)
        j.input = undefined
        j.metric.phase = phase
        j.metric.ended = performance.now()
        j.detail = detail
        j.controller.abort()
        this.record(j)
    }
    private pump() {
        if (this.closed) return
        const waiting = this.waiting()
        while (this.live.size < this.slots && waiting.length) {
            const job = waiting.shift()!
            this.live.add(job)
            void this.dispatch(job)
        }
        this.activity(this.live.size, waiting.length)
    }
    private async dispatch(job: Job) {
        const m = job.metric
        m.phase = 'Sent'
        m.sent = performance.now()
        this.record(job)
        const input = job.input!
        job.input = undefined
        try {
            const usage = await this.generate(
                input,
                (text) => {
                    if (!text || m.ended !== undefined) return
                    if (job.text.length + text.length > outputLimit) throw invalid()
                    job.text += text
                    m.last = performance.now()
                    if (m.first === undefined) {
                        m.first = m.last
                        m.phase = 'Streaming'
                        this.record(job)
                    }
                },
                job.controller.signal,
                this.context,
                (b) => {
                    if (m.ended != null) return
                    job.budget = b
                    m.planned = b.tokens
                    m.omitted = b.omitted
                    this.record(job)
                },
            )
            if (m.ended === undefined) {
                Object.assign(m, usage)
                this.finish(job, 'Completed', usage.finish === 'length' ? 'Output token limit reached.' : '')
            }
        } catch (e) {
            this.finish(
                job,
                'Failed',
                e instanceof ModelError ? e.message : 'Stream interrupted. Partial output may be incomplete.',
            )
        } finally {
            this.live.delete(job)
            this.pump()
        }
    }
    command(c: Command): Reply {
        if (this.closed || !c || c.deployment !== this.deployment)
            return { error: 'This deployment is no longer available.' }
        if (c.action === 'clear') {
            // Cancel every queued item before a running slot can admit more work.
            for (const j of this.jobs.values()) {
                this.finish(j, 'Cancelled', 'Cleared.')
                j.text = ''
            }
            this.jobs.clear()
            this.pump()
            return { ok: true }
        }
        if (c.action === 'send') {
            if (this.jobs.size >= historyLimit) return { error: 'Clear previous requests to continue.' }
            if (this.waiting().length >= 4) return { error: 'Queue full. Wait for a slot or cancel a request.' }
            let input
            try {
                input = validated(c.input, this.context)
            } catch (e) {
                return { error: e instanceof ModelError ? e.message : 'Invalid request.' }
            }
            const id = randomUUID()
            const job: Job = {
                input,
                text: '',
                detail: '',
                controller: new AbortController(),
                metric: {
                    deployment: this.deployment,
                    id,
                    queued: performance.now(),
                    phase: 'Waiting',
                    kind: input.chat ? (input.chat.preview ? 'Preview' : 'Chat') : 'Completion',
                    maxTokens: input.maxTokens,
                    cacheRequested: input.chat?.cache ?? false,
                },
                timer: setTimeout(() => {
                    this.finish(
                        job,
                        'Timed out',
                        job.metric.sent === undefined
                            ? 'Timed out in queue.'
                            : 'Local timeout. Server cancellation unconfirmed.',
                    )
                    this.pump()
                }, this.timeout),
            }
            this.jobs.set(id, job)
            this.record(job)
            this.pump()
            return { id }
        }
        const job = this.jobs.get(c.id)
        if (!job) return { error: 'Unknown request.' }
        if (
            c.action === 'read' &&
            Number.isSafeInteger(c.offset) &&
            c.offset >= 0 &&
            c.offset <= job.text.length
        ) {
            return {
                frame: {
                    ...job.metric,
                    ...(job.budget ? { budget: job.budget } : {}),
                    offset: c.offset,
                    text: job.text.slice(c.offset),
                    detail: job.detail,
                },
            }
        }
        if (c.action === 'cancel' || c.action === 'release') {
            this.finish(
                job,
                'Cancelled',
                job.metric.sent === undefined
                    ? 'Removed from queue.'
                    : 'Cancelled locally. Server cancellation unconfirmed.',
            )
            if (c.action === 'release') {
                this.jobs.delete(c.id)
                job.text = ''
            }
            if (this.live.size) this.pump()
            return { ok: true }
        }
        return { error: 'Invalid operation.' }
    }
    close(crashed = false) {
        this.closed = true
        for (const j of this.jobs.values()) {
            this.finish(j, crashed ? 'Failed' : 'Cancelled', crashed ? 'Runtime exited.' : 'Deployment stopped.')
            j.text = ''
        }
        this.jobs.clear()
    }
}
