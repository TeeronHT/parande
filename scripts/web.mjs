import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
const port = Number(process.env.PORT || 4173)
createServer(async (req, res) => {
    if (req.url === '/') {
        res.writeHead(302, { Location: '/interface/index.html' }).end()
        return
    }
    const route = req.url
    if (
        req.headers.host !== '127.0.0.1:' + port ||
        !/^\/(core|interface|editor|workspace|observability|terminal|notebook|platform\/browser)\/[\w-]+\.(html|css|js)$/.test(
            route,
        )
    ) {
        res.writeHead(404).end()
        return
    }
    try {
        const raw = await readFile('build/src' + route)
        res.writeHead(200, {
            'Content-Type':
                { js: 'text/javascript', css: 'text/css', html: 'text/html' }[route.split('.').pop()] +
                '; charset=utf-8',
            'Cache-Control': 'no-store',
            'X-Frame-Options': 'DENY',
            'X-Content-Type-Options': 'nosniff',
        }).end(raw)
    } catch {
        res.writeHead(404).end()
    }
}).listen(port, '127.0.0.1', () => console.log('Parande   http://127.0.0.1:' + port + '/'))
