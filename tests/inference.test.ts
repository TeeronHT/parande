import test from 'node:test'
import assert from 'node:assert/strict'
import { duplexPair } from 'node:stream'
import { request } from 'node:http'
import { setTimeout as delay } from 'node:timers/promises'
import { Requests, generator, parseStream, type Generate } from '../src/platform/desktop/completions.js'
import { outputLimit, type Measurement, type Completion } from '../src/core/inference.js'

const input: Completion = { prompt: 'private input', temperature: 0.5, maxTokens: 32, seed: 1 }
const event = (v: unknown) => 'data: ' + JSON.stringify(v) + '\r\n\r\n'
const delta = (text: string) => event({ choices: [{ index: 0, text }] })
const end = 'data: [DONE]\n\n'
const stream =
    ': keepalive\n\n' +
    delta('') +
    delta('<b>') +
    delta('漢🙂') +
    event({ choices: [{ text: '', finish_reason: 'stop' }] }) +
    event({ choices: [], usage: { prompt_tokens: 3, completion_tokens: 2 } }) +
    end
async function* pieces(text: string, width = 1) {
    const bytes = Buffer.from(text)
    for (let pos = 0; pos < bytes.length; pos += width) yield bytes.subarray(pos, pos + width)
}
test('Fragmented UTF-8, CRLF, heartbeats, empty deltas, final usage and terminal marker', async () => {
    for (const width of [1, 2, 7, 1000]) {
        let output = ''
        const metrics = await parseStream(pieces(stream, width), (s) => (output += s), 10)
        assert.equal(output, '<b>漢🙂')
        assert.deepEqual(metrics, { inputTokens: 3, outputTokens: 2, finish: 'stop' })
    }
})
test('Truncated, malformed, excessive and invalid UTF-8 streams fail without leaking payloads', async () => {
    for (const text of [
        delta('x'),
        end,
        'data: bad\n\n',
        event({ error: 'private input' }),
        delta('x'.repeat(66000)),
        event({ choices: [], usage: { completion_tokens: 60 } }) + end,
    ]) {
        await assert.rejects(
            parseStream(pieces(text, 4096), () => {}, 32),
            (e) => !String(e).includes('private input'),
        )
    }
    async function* invalid() {
        yield Buffer.from([255])
    }
    await assert.rejects(parseStream(invalid(), () => {}, 32))
})
test('HTTP client uses a fixed route and private header, and closes disconnected streams', async () => {
    // Exercise Node's real HTTP parser over a connected pair without opening a listener.
    for (const status of [200, 400, 307, 502]) {
        let captured = ''
        const run = generator(
            '/private/server.sock',
            'secret',
            'alias',
            async () => {},
            (opts) => {
                assert.equal(opts.socketPath, '/private/server.sock')
                assert.equal(opts.agent, false)
                const [client, peer] = duplexPair()
                peer.on('data', (chunk) => {
                    captured += chunk.toString()
                    if (captured.includes('private input'))
                        peer.end(
                            'HTTP/1.1 ' +
                                status +
                                ' Test\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n' +
                                stream,
                        )
                })
                const { agent, socketPath, ...rest } = opts
                return request({ ...rest, createConnection: () => client })
            },
        )
        let out = ''
        const result = run(input, (s) => (out += s), AbortSignal.timeout(1000))
        if (status === 200) {
            assert.equal((await result).outputTokens, 2)
            assert.equal(out, '<b>漢🙂')
        } else await assert.rejects(result, /reject/)
        assert.match(captured, /^POST \/v1\/completions HTTP/)
        assert.match(captured, /Authorization: Bearer secret/)
        const body = JSON.parse(captured.split('\r\n\r\n')[1])
        assert.deepEqual(body, {
            model: 'alias',
            prompt: input.prompt,
            temperature: 0.5,
            seed: 1,
            max_tokens: 32,
            stream: true,
            stream_options: { include_usage: true },
            cache_prompt: false,
        })
    }
})
function submit(queue: Requests, value = input) {
    const reply = queue.command({ action: 'send', deployment: 'local', input: value })
    assert.ok('id' in reply)
    return reply.id
}
function read(queue: Requests, id: string, offset = 0) {
    const reply = queue.command({ action: 'read', deployment: 'local', id, offset })
    assert.ok('frame' in reply)
    return reply.frame
}
test('Bound concurrency, FIFO, cancellation before and after dispatch, timing and data minimization', async () => {
    const observations: Measurement[] = [],
        seen: string[] = []
    const run: Generate = async (c, emit, signal) => {
        seen.push(c.prompt)
        emit('private output')
        if (c.prompt === input.prompt) await delay(10000, undefined, { signal })
        return { outputTokens: 2 }
    }
    const q = new Requests(
        'local',
        1,
        256,
        run,
        () => {},
        2000,
        (m) => observations.push(m),
    )
    try {
        const first = submit(q)
        const waiting = Array.from({ length: 4 }, (_, i) => submit(q, { ...input, prompt: 'item' + i }))
        assert.ok('error' in q.command({ action: 'send', deployment: 'local', input }))
        assert.equal(read(q, waiting[0]).phase, 'Waiting')
        assert.equal(read(q, first, 8).text, 'output')
        assert.equal(read(q, first).phase, 'Streaming')
        for (const id of [waiting[0], first]) q.command({ action: 'cancel', deployment: 'local', id })
        await delay(5)
        assert.equal(read(q, waiting[0]).sent, undefined)
        assert.match(read(q, first).detail, /unconfirmed/)
        assert.deepEqual(seen, [input.prompt, 'item1', 'item2', 'item3'])
        const last = read(q, waiting[3])
        assert.equal(last.phase, 'Completed')
        assert.ok(
            last.queued <= last.sent! &&
                last.sent! <= last.first! &&
                last.first! <= last.last! &&
                last.last! <= last.ended!,
        )
        assert.equal(last.outputTokens, 2)
        assert.doesNotMatch(JSON.stringify(observations), /private|item/)
    } finally {
        q.close()
    }
})
test('Timeout releases a slot, invalid input and stale deployments fail, no automatic retry', async () => {
    let count = 0
    const q = new Requests(
        'local',
        1,
        256,
        async (_, emit, s) => {
            count++
            if (count === 1) await delay(10000, undefined, { signal: s })
            emit('a'.repeat(outputLimit + 1))
            return {}
        },
        () => {},
        25,
    )
    for (const diff of [
        { maxTokens: 257 },
        { maxTokens: 1.2 },
        { prompt: ' ' },
        { prompt: '漢'.repeat(16000) },
        { temperature: Infinity },
        { seed: -1 },
    ])
        assert.ok('error' in q.command({ action: 'send', deployment: 'local', input: { ...input, ...diff } }))
    assert.ok('error' in q.command({ action: 'send', deployment: 'old', input }))
    const first = submit(q)
    await delay(60)
    assert.equal(read(q, first).phase, 'Timed out')
    const second = submit(q)
    await delay(1)
    assert.equal(read(q, second).phase, 'Failed')
    assert.equal(count, 2)
    q.command({ action: 'release', deployment: 'local', id: second })
    assert.ok('error' in q.command({ action: 'read', deployment: 'local', id: second, offset: 0 }))
    q.close()
    assert.ok('error' in q.command({ action: 'send', deployment: 'local', input }))
})
test('Clear is atomic with waiting jobs, and does not start a cancelled prompt', async () => {
    let started = 0
    const q = new Requests(
        'local',
        1,
        256,
        async (_, __, signal) => {
            started++
            await delay(10000, undefined, { signal })
            return {}
        },
        () => {},
    )
    const first = submit(q)
    submit(q)
    submit(q)
    q.command({ action: 'clear', deployment: 'local' })
    await delay(5)
    assert.equal(started, 1)
    assert.ok('error' in q.command({ action: 'read', deployment: 'local', id: first, offset: 0 }))
    q.close()
})

test('Optional server timings and cache counts are bounded and never inferred', async () => {
    const metrics = (cached_tokens: number, predicted_ms: number) =>
        parseStream(
            pieces(
                delta('hi') +
                    event({
                        choices: [],
                        usage: {
                            prompt_tokens: 8,
                            completion_tokens: 2,
                            prompt_tokens_details: { cached_tokens },
                        },
                        timings: { prompt_ms: 30, predicted_ms, predicted_n: 2 },
                    }) +
                    end,
            ),
            () => {},
            4,
        )
    assert.deepEqual(await metrics(5, 20), {
        inputTokens: 8,
        outputTokens: 2,
        cached: 5,
        promptMs: 30,
        decodeMs: 20,
        decoded: 2,
    })
    const invalid = await metrics(9, -10)
    assert.equal(invalid.cached, undefined)
    assert.equal(invalid.decodeMs, undefined)
})
