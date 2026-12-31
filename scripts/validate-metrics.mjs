// A short local cross-check. Only this disposable Node process is reported.
import { setTimeout as wait } from 'node:timers/promises'
import { collect } from '../build/src/platform/desktop/counters.js'
import { CounterSession } from '../build/src/platform/desktop/session.js'
import { project } from '../build/src/observability/metrics.js'

const session = new CounterSession()
const signal = new AbortController().signal
const mib = (n) => (n == null ? '—' : (n / 1048576).toFixed(1) + ' MiB')
async function measure() {
    const snapshot = await collect(signal, session)
    if (process.platform === 'darwin' && snapshot.source !== 'macOS native') {
        throw Error(
            'Native monitor unavailable (' +
                (session.failure ?? 'no frame') +
                '). Process source: ' +
                snapshot.source +
                '.',
        )
    }
    const usage = process.cpuUsage()
    const rss = process.memoryUsage.rss()
    const me = snapshot.rows.find((row) => row.pid === process.pid)
    if (!me?.resident) throw Error('This platform did not return a resident size for the validation process.')
    return { snapshot, rss, cpu: (usage.user + usage.system) / 1000, me }
}
try {
    const first = await measure()
    console.log('Source', first.snapshot.source, '·', first.snapshot.os, first.snapshot.arch)
    await wait(1000)
    const idle = await measure()
    const block = Buffer.alloc(32 * 1024 * 1024, 0x5a)
    const end = performance.now() + 900
    let offset = 0
    while (performance.now() < end) {
        offset = (offset + 4096) % block.length
        block[offset] ^= 1
    }
    const busy = await measure()
    for (const [label, a, b] of [
        ['Idle', first, idle],
        ['Busy', idle, busy],
    ]) {
        const sample = project('local', b.snapshot, a.snapshot)
        const row = sample.processes.find((p) => p.pid === process.pid)
        if (!row || row.cpu == null || a.snapshot.source !== b.snapshot.source)
            throw Error('Interrupted sample. Repeat the check.')
        const cpuMs = b.me.ms - a.me.ms
        const ref = b.cpu - a.cpu
        console.log(
            label,
            '· CPU',
            row.cpu.toFixed(1) + '%',
            '· CPU time',
            Math.round(cpuMs),
            'ms · Node',
            Math.round(ref),
            'ms',
        )
        console.log('RSS', mib(row.resident), '· Node RSS', mib(b.rss), '· footprint', mib(row.footprint))
        if (
            Math.abs(row.resident - b.rss) > Math.max(5 * 1048576, b.rss * 0.05) ||
            Math.abs(cpuMs - ref) > Math.max(60, ref * 0.12)
        ) {
            console.error('Investigate the CPU time or RSS difference before relying on these readings.')
            process.exitCode = 1
        }
    }
    if (process.platform === 'darwin' && !busy.me.footprint)
        throw Error('Physical footprint unavailable for this process.')
    console.log('Observed RSS change after touching 32 MiB', mib(busy.me.resident - idle.me.resident))
    if (block[offset] === 255) throw Error('Unexpected memory pattern')
} finally {
    session.stop()
}
