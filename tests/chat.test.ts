import test from 'node:test'
import assert from 'node:assert/strict'
import { duplexPair } from 'node:stream'
import { request } from 'node:http'
import { thread, branch, chatInput, restoreThread, markdown, type Turn } from '../src/core/conversation.js'
import { fitChat, validateChat } from '../src/core/chat.js'
import { generator, parseStream } from '../src/platform/desktop/completions.js'

const chat = {
    system: 'sys',
    history: [
        { user: 'first', assistant: 'a' },
        { user: 'second', assistant: 'b' },
    ],
    preview: false,
    cache: false,
    sliding: true,
}
test('Context selection reserves space, keeps pairs intact and never changes history', async () => {
    const measure = async (m: unknown[]) => ({ formatted: 'preview', tokens: m.length })
    const fit = await fitChat(chat, 'now', 4, measure)
    assert.deepEqual(
        fit.messages.map((m) => m.content),
        ['sys', 'second', 'b', 'now'],
    )
    assert.equal(fit.omitted, 1)
    assert.equal(chat.history.length, 2)
    await assert.rejects(fitChat({ ...chat, sliding: false }, 'now', 4, measure), /needs 6/)
    await assert.rejects(fitChat(chat, 'now', 1, measure), /exceed/)
    assert.throws(() => validateChat({ ...chat, history: Array(65).fill(chat.history[0]) }))
    assert.deepEqual(validateChat({ ...chat, history: [{ ...chat.history[0], ...{ tools: ['bad'] } }] }).history, [
        chat.history[0],
    ])
})
test('Branch and manual selection isolate cancelled, failed and excluded turns. Saved chat round trips', () => {
    const t = thread()
    t.turns = (['Cancelled', 'Failed', 'Completed', 'Completed'] as const).map((phase, i): Turn => ({
        user: String(i),
        assistant: 'ok',
        phase,
        model: 'm',
        stats: '',
        included: i === 2,
    }))
    t.policy = 'Manual'
    assert.deepEqual(chatInput(t, { maxTokens: 5, temperature: 0 }, false, false).chat?.history, [
        { user: '2', assistant: 'ok' },
    ])
    const b = branch(t, 2)
    b.turns[0].user = 'changed'
    assert.equal(b.draft, '2')
    assert.equal(t.turns[0].user, '0')
    assert.deepEqual(restoreThread(JSON.stringify(t), t.id), t)
    assert.throws(() => restoreThread(JSON.stringify(t), b.id))
    t.title = '```\n<img>'
    assert.match(markdown(t), /\x60{4}\n\x60{3}/)
})
test('Private chat preview never generates. Send uses constrained messages, authenticated socket and streamed deltas', async () => {
    const paths: string[] = []
    const run = generator(
        '/tmp/private',
        'key',
        'model',
        async () => {},
        (opts) => {
            assert.equal(opts.socketPath, '/tmp/private')
            const [client, peer] = duplexPair()
            let raw = ''
            peer.on('data', (b) => {
                raw += b.toString()
                if (!raw.includes('\r\n\r\n')) return
                assert.match(raw, /Authorization: Bearer key/)
                const body = JSON.parse(raw.split('\r\n\r\n')[1])
                const path = opts.path!
                paths.push(path)
                const stream = path === '/v1/chat/completions'
                if (stream) {
                    assert.equal(body.messages.length, 6)
                    assert.equal(body.prompt, undefined)
                    assert.equal(body.cache_prompt, false)
                }
                if (path === '/tokenize') assert.equal(body.parse_special, true)
                const data = stream
                    ? 'data: {"choices":[{"delta":{"role":"assistant"}}]}\n\ndata: {"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n'
                    : JSON.stringify(path === '/tokenize' ? { tokens: [1, 2] } : { prompt: 'template' })
                peer.end(
                    'HTTP/1.1 200 OK\r\nContent-Type: ' +
                        (stream ? 'text/event-stream' : 'application/json') +
                        '\r\nConnection: close\r\n\r\n' +
                        data,
                )
            })
            const { agent, socketPath, ...rest } = opts
            return request({ ...rest, createConnection: () => client })
        },
    )
    for (const preview of [true, false]) {
        let out = ''
        await run(
            { prompt: 'now', chat: { ...chat, preview }, maxTokens: 10, temperature: 0 },
            (x) => (out += x),
            AbortSignal.timeout(2000),
            20,
        )
        assert.equal(out, preview ? 'template' : 'Hi')
    }
    assert.deepEqual(paths, [
        '/apply-template',
        '/tokenize',
        '/apply-template',
        '/tokenize',
        '/v1/chat/completions',
    ])
    async function* bad() {
        yield Buffer.from('data: {"choices":[{"delta":{"tool_calls":[{}]}}]}\n\ndata: [DONE]\n\n')
    }
    await assert.rejects(parseStream(bad(), () => {}, 10, true))
})
