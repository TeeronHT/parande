// Explicit, interactive local integration check. No downloads or saved inputs.
import { createInterface } from 'node:readline/promises'
import { mkdtemp, rm } from 'node:fs/promises'
import { resolve } from 'node:path'
import { homedir } from 'node:os'
import { setTimeout as delay } from 'node:timers/promises'
import { Deployment } from '../build/src/platform/desktop/deployment.js'
import { Models } from '../build/src/platform/desktop/models.js'

async function main() {
    if (!process.stdin.isTTY || !process.stdout.isTTY || process.platform === 'win32')
        throw Error('Use an interactive terminal on macOS or Linux.')
    const profile = await mkdtemp('/tmp/parande-smoke-')
    const rl = createInterface({ input: process.stdin, output: process.stdout })
    let interrupted = false
    const ask = async (q) => {
        if (interrupted) throw Error('Cancelled.')
        return (await rl.question(q)).trim()
    }
    const models = new Models(profile, {
        choose: async (runtime) => {
            const path = await ask(
                runtime ? 'Trusted llama-server executable path > ' : 'Single GGUF model path > ',
            )
            if (!path || /[\p{Cc}\p{Cf}]/u.test(path)) throw Error('Please supply a valid file path.')
            return resolve(path.startsWith('~/') ? homedir() + '/' + path.slice(2) : path)
        },
        approve: async (path, digest) => {
            console.log(path + '\nSHA-256  ' + digest)
            return (
                (await ask(
                    'Only trust known binaries. Execute version, help and device checks as your account? Type yes > ',
                )) === 'yes'
            )
        },
        progress: () => {},
    })
    const d = new Deployment(
        models,
        async (detail) => {
            console.log(detail)
            return (await ask('Start the server and run three synthetic prompts? Type yes > ')) === 'yes'
        },
        (s) => console.log(s.phase + ' · ' + s.detail),
    )
    const cancel = () => {
        interrupted = true
        rl.close()
        models.cancel()
        void d.stop()
    }
    rl.on('SIGINT', cancel)
    process.on('SIGINT', cancel)
    process.on('SIGTERM', cancel)
    try {
        const model = await models.run('add')
        const check = await models.run('runtime')
        if (interrupted || !check.catalog.runtime) throw Error('Cancelled.')
        const context = Math.min(2048, model.info.context ?? 2048)
        d.start(model.id, {
            threads: Math.min(4, check.catalog.cores),
            batch: Math.min(context, 256),
            layers: 0,
            context,
            slots: 1,
            idle: 5,
        })
        while (d.active && d.state.phase !== 'Ready') await delay(50)
        if (!d.active || interrupted) throw Error('Deployment unavailable.')
        const deployment = d.state.id
        for (const [i, prompt] of [
            'The capital of France is',
            'Count from 1 to 1000, one number at a time. 1, 2, 3,',
            'The largest ocean on Earth is',
        ].entries()) {
            const send = d.command({
                action: 'send',
                deployment,
                input: { prompt, maxTokens: i === 1 ? Math.min(512, context - 1) : 8, temperature: 0 },
            })
            if (!send.id) throw Error(send.error)
            let offset = 0
            for (;;) {
                const { frame } = d.command({ action: 'read', deployment, id: send.id, offset })
                if (!frame) throw Error('Lost the request.')
                offset += frame.text.length
                if (frame.ended !== undefined) {
                    if (frame.phase !== (i === 1 ? 'Cancelled' : 'Completed') || !offset)
                        throw Error(
                            'Unexpected request outcome or empty output. ' + frame.phase + ' ' + frame.detail,
                        )
                    console.log('Request ' + (i + 1) + ' · ' + frame.phase + (i === 1 ? ' locally' : ''))
                    break
                }
                if (i === 1 && offset > 0) d.command({ action: 'cancel', deployment, id: send.id })
                await delay(10)
            }
        }
        if ((await ask('Test the chat template, token budget and two synthetic turns? Type yes > ')) === 'yes') {
            const history = []
            for (const [prompt, preview] of [
                ['Reply with the word blue.', true],
                ['Reply with the word blue.', false],
                ['What color did you just say?', false],
            ]) {
                const response = d.command({
                    action: 'send',
                    deployment,
                    input: {
                        prompt,
                        temperature: 0,
                        maxTokens: 32,
                        chat: { system: '', history, preview, sliding: false, cache: false },
                    },
                })
                if (!response.id) throw Error(response.error)
                let output = ''
                for (;;) {
                    const { frame } = d.command({
                        action: 'read',
                        deployment,
                        id: response.id,
                        offset: output.length,
                    })
                    if (!frame) throw Error('Chat deployment stopped.')
                    output += frame.text
                    if (frame.ended !== undefined) {
                        if (
                            frame.phase !== 'Completed' ||
                            !output.trim() ||
                            !frame.budget ||
                            frame.budget.omitted ||
                            frame.budget.tokens + 32 > context
                        )
                            throw Error('Chat check failed. ' + frame.detail)
                        console.log(
                            (preview ? 'Preview' : 'Turn ' + (history.length + 1)) +
                                ' · ' +
                                frame.budget.tokens +
                                ' planned input tokens · ' +
                                output.length +
                                ' characters',
                        )
                        if (!preview) history.push({ user: prompt, assistant: output })
                        d.command({ action: 'release', deployment, id: response.id })
                        break
                    }
                    await delay(20)
                }
            }
        }
        await d.stop()
        if (d.state.phase !== 'Stopped') throw Error('Cleanup did not finish successfully.')
        console.log('Local inference check passed.')
    } finally {
        await d.stop()
        rl.close()
        await rm(profile, { recursive: true, force: true })
        process.off('SIGINT', cancel)
        process.off('SIGTERM', cancel)
    }
}
main().catch((e) => {
    console.error(e.message)
    process.exitCode = 1
})
