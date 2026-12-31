// Disposable Electron workload. Only aggregate costs leave this test.
const { app } = require('electron')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
const { setTimeout: wait } = require('node:timers/promises')
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'parande-cost-'))
app.setPath('appData', root)
app.setPath('userData', root)
process.env.HOME = root
const soak = process.argv.includes('--soak')
const cleanup = () => fs.rmSync(root, { recursive: true, force: true })
app.on('quit', cleanup)
const round = (n) => (n == null ? '—' : Math.round(n * 100) / 100)
function p95(values) {
    return values.length ? round([...values].sort((a, b) => a - b)[Math.ceil(values.length * 0.95) - 1]) : '—'
}
let count = 0,
    synthetic = 0,
    helper
const report = []
function counters() {
    const rows = app.getAppMetrics()
    const find = (type) => rows.find((m) => m.type === type)
    const memory = (type) => find(type)?.memory?.workingSetSize
    return {
        main: process.cpuUsage(),
        time: performance.now(),
        rendererCPU: find('Tab')?.cpu?.cumulativeCPUUsage,
        mainMB: process.memoryUsage.rss() / 1048576,
        rendererMB: memory('Tab') ? memory('Tab') / 1024 : null,
    }
}
async function start(window) {
    const wc = window.webContents
    const run = (code) => wc.executeJavaScript(code, true)
    const click = (selector) => run('document.querySelector(' + JSON.stringify(selector) + ').click()')
    async function until(expression) {
        for (let i = 0; i < 150; i++) {
            if (await run(expression)) return
            await wait(50)
        }
        throw Error('Monitor did not reach the expected test state')
    }
    await until('!!document.querySelector(".rich")')
    await run(`window.stats=[]; window.parande.onMachine(s=>{
        if(s)stats.push({duration:s.duration,skipped:s.dropped,rows:s.processes.length,bytes:new TextEncoder().encode(JSON.stringify(s)).length})
    })`)
    async function phase(name, seconds, action) {
        helper = undefined
        const before = count
        await run('window.stats=[]')
        const a = counters(),
            times = []
        for (let i = 0; i < seconds * 4; i++) {
            await wait(Math.max(0, a.time + 250 * (i + 1) - performance.now()))
            const start = performance.now()
            await run(action || 'document.body.offsetHeight')
            times.push(performance.now() - start)
        }
        const b = counters(),
            frames = await run('window.stats.splice(0)')
        const dt = b.time - a.time
        const cpu = process.cpuUsage(a.main)
        report.push({
            phase: name,
            reads: count - before,
            samples: frames.length,
            mainCPU: round((cpu.user + cpu.system) / 10 / dt),
            rendererCPU:
                a.rendererCPU != null && b.rendererCPU != null
                    ? round((100000 * (b.rendererCPU - a.rendererCPU)) / dt)
                    : '—',
            mainMiB: round(b.mainMB),
            rendererMiB: round(b.rendererMB),
            helperMiB: round(helper),
            readP95ms: p95(frames.map((f) => f.duration)),
            uiP95ms: p95(times),
            KiB: p95(frames.map((f) => f.bytes / 1024)),
            skipped: frames.reduce((n, f) => n + f.skipped, 0),
        })
        if (name === 'closed' || name === 'paused' || name === 'after close') {
            assert.equal(count, before)
            assert.equal(frames.length, 0)
        } else assert.ok(frames.length > 0)
    }
    const edit = `(()=>{
        const field=document.querySelector('.rich')
        field.focus()
        document.execCommand('insertText',false,'a')
        return field.offsetHeight
    })()`
    await phase('closed', 2, edit)
    await click('#machines')
    await until('stats.length>=2')
    for (let i = 0; i < (soak ? 30 : 1); i++) await phase(soak ? 'minute ' + (i + 1) : 'live', soak ? 60 : 5)
    await click('#pauseSampling')
    await wait(200)
    await phase('paused', 2)
    synthetic = 4600
    await click('#pauseSampling')
    await until('document.querySelector("#rowCount").textContent==="4096"')
    await phase(
        '4096 rows',
        4,
        `(()=>{
        const list=document.getElementById('processList')
        window.end=!window.end
        list.dispatchEvent(new KeyboardEvent("keydown",{key:window.end?"End":"Home"}))
        return list.scrollHeight
    })()`,
    )
    assert.ok(await run('document.querySelectorAll("#processRows tr").length<128'))
    assert.ok(await run('document.querySelector("#chosenState").textContent.includes("PID 1 ·")'))
    await run('document.getElementById("processList").dispatchEvent(new KeyboardEvent("keydown",{key:"End"}))')
    await until('document.querySelector("#processRows .selected")?.cells[1].textContent==="4096"')
    await run('document.querySelector("#processRows tr:last-child").click()')
    assert.ok(await run('document.querySelector("#chosenState").textContent.includes("PID 4096 ·")'))
    await click('#tabs .tab.active button[title^="Close"]')
    await wait(200)
    await phase('after close', 2, edit)
    assert.equal(await run('document.querySelector(".rich").innerText.trim().length'), 16)
    console.table(report)
    console.log(
        'Read and UI times are p95. UI measures renderer round trips. KiB is p95 JSON size. CPU is percent of one core.',
    )
    app.exit(0)
}
function fail(error) {
    console.error(error.message)
    app.exit(1)
}
setTimeout(() => fail(Error('Timed out')), soak ? 1920000 : 45000)
app.on('browser-window-created', (_, win) => win.webContents.once('did-finish-load', () => start(win).catch(fail)))
async function launch() {
    const { Sampling } = await import('../build/src/platform/desktop/sampling.js')
    const { collect } = await import('../build/src/platform/desktop/counters.js')
    const original = Sampling.prototype.subscribe
    // Inject at the sampler boundary in the test process only.
    Sampling.prototype.subscribe = function (period) {
        this.read = async (signal, session) => {
            count++
            const t = performance.now()
            const sample = await collect(signal, session)
            const memory = sample.rows.find((r) => r.pid === session.pid)?.resident
            helper = memory == null ? null : memory / 1048576
            if (synthetic) {
                sample.rows = Array.from({ length: synthetic }, (_, i) => ({
                    pid: i + 1,
                    start: String(i),
                    owner: null,
                    name: 'Worker ' + (i + 1),
                    ms: 0,
                    resident: 1024 * i,
                }))
                sample.coverage = 'complete'
                sample.duration = performance.now() - t
            }
            return sample
        }
        return original.call(this, period)
    }
    await import('../build/src/platform/desktop/main.js')
}
launch().catch(fail)
