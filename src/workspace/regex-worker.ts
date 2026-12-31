import { regexScan } from './pattern.js'
self.onmessage = (event) => {
    const { text, query, options, limit } = event.data
    try {
        self.postMessage({ hits: regexScan(text, query, options, limit) })
    } catch (e) {
        self.postMessage({ error: e instanceof Error ? e.message : 'Invalid expression.' })
    }
}
