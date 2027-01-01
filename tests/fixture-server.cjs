// Local-only test process. Accept only the private socket provided by the supervisor.
const { createServer } = require('node:http')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { realpathSync } = require('node:fs')
const arg = (flag) => process.argv[process.argv.indexOf(flag) + 1]
const endpoint = arg('--host')
if (
    !process.argv.includes('--offline') ||
    !process.argv.includes('--no-webui') ||
    realpathSync(join(endpoint, '..')) !== process.cwd() ||
    !endpoint.endsWith('/server.sock')
)
    process.exit(2)
const key = readFileSync(arg('--api-key-file'), 'utf8').trim()
const model = arg('--alias')
createServer(async (req, res) => {
    if (req.headers.authorization !== 'Bearer ' + key) {
        res.writeHead(401)
        res.end()
        return
    }
    if (req.url === '/v1/models') {
        res.end(JSON.stringify({ data: [{ id: model }] }))
        return
    }
    let body = ''
    for await (const chunk of req) body += chunk
    const input = JSON.parse(body)
    if (input.model !== model) {
        res.writeHead(400)
        res.end()
        return
    }
    if (!input.stream) {
        res.end(JSON.stringify({ choices: [{ text: 'A' }], usage: { completion_tokens: 1 } }))
        return
    }
    res.writeHead(200, { 'Content-Type': 'text/event-stream' })
    res.write('data: {"choices":[{"text":"hello"}]}\n\n')
    if (input.prompt !== 'hold')
        res.end('data: {"choices":[{"text":" world","finish_reason":"stop"}]}\n\ndata: [DONE]\n\n')
}).listen(endpoint)
