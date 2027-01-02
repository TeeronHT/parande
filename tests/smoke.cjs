// Use a temporary profile, a temporary workspace and the app's normal preload.
const { app, dialog } = require('electron')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'parande-ui-'))
const work = path.join(root, 'example')
const source = path.join(work, 'hello.ts')
const original = '\ufeffconst greeting = "hello"\r\n// test\r\n'
fs.mkdirSync(work)
fs.writeFileSync(source, original)
app.setPath('appData', root)
app.setPath('userData', root)
process.env.HOME = root
process.env.ZDOTDIR = root
process.env.HISTFILE = path.join(root, 'history')
process.env.PS1 = 'ready> '
fs.writeFileSync(path.join(root, '.zshrc'), 'PROMPT="ready> "')
const localModel = path.join(root, 'sample.gguf')
const runtime = path.join(root, process.platform === 'win32' ? 'llama-server.exe' : 'llama-server')
let reviews = 0,
    launches = 0
dialog.showOpenDialog = async (_win, options) => ({
    canceled: false,
    filePaths: [
        options.title?.includes('GGUF') ? localModel : options.title?.includes('llama-server') ? runtime : work,
    ],
})
dialog.showMessageBox = async (_win, options) => {
    if (options.title === 'Local deployment' && ++launches > 1) return { response: 1 }
    if (options.title === 'Runtime approval' && ++reviews === 2) return { response: 1 }
    return { response: 0 }
}
let finished = false
function done(error) {
    if (finished) return
    finished = true
    if (error) console.error(error)
    else console.log('Desktop UI smoke tests passed')
    app.exit(error ? 1 : 0)
}
app.on('quit', () => {
    try {
        fs.rmSync(root, { recursive: true, force: true })
    } catch {}
})
setTimeout(() => done(Error('Timed out waiting for the UI')), 20000)
app.on('browser-window-created', (_, window) => {
    window.webContents.once('did-finish-load', async () => {
        const run = (code) => window.webContents.executeJavaScript(code, true)
        try {
            const wait = async (expr) => {
                for (let i = 0; i < 100; i++) {
                    if (await run(expr)) return
                    await new Promise((resolve) => setTimeout(resolve, 40))
                }
                throw Error(
                    expr + ' did not become true. ' + (await run('document.querySelector("#toast").textContent')),
                )
            }
            const click = (selector) => run('document.querySelector(' + JSON.stringify(selector) + ').click()')
            await wait('!!document.querySelector(".rich")')
            assert.equal(await run('typeof window.require'), 'undefined')
            assert.equal(await run('document.querySelector("#panel").hidden'), true)
            await run(
                'document.querySelector(".rich").focus();document.execCommand("insertText",false,"Local note")',
            )
            await run('document.execCommand("selectAll");document.execCommand("bold")')
            assert.equal(await run('document.querySelector(".rich b").innerText'), 'Local note')
            await run('document.execCommand("undo")')
            assert.equal(await run('document.querySelector(".rich").innerText'), 'Local note')
            await run('document.execCommand("selectAll");document.execCommand("bold")')
            await run('window.dispatchEvent(new KeyboardEvent("keydown",{key:"f",ctrlKey:true,altKey:true}))')
            await click('#regex')
            await run(
                'const needle=document.querySelector("#needle");needle.value="([a-z]+)";needle.dispatchEvent(new Event("input"))',
            )
            await wait('document.querySelector("#total").textContent==="1 / 2"')
            await run('document.querySelector("#replacement").value="[$1]"')
            await click('#all')
            await wait('document.querySelector(".rich").innerText==="[Local] [note]"')
            await click('#closeFind')
            await run('document.execCommand("undo")')
            assert.equal(await run('document.querySelector(".rich b").innerText'), 'Local note')
            await click('#openFolder')
            await wait('!!document.querySelector(".row.code:not(.open)")')
            await click('.row.code:not(.open)')
            await wait('!!document.querySelector("#documents textarea")')
            assert.equal(await run('document.querySelector("#documents textarea").selectionStart'), 0)
            assert.equal(fs.readFileSync(source, 'utf8'), original)
            await run(
                'const area=document.querySelector("#documents textarea");area.focus();area.setSelectionRange(0,0);document.execCommand("insertText",false,"// ")',
            )
            assert.equal(fs.readFileSync(source, 'utf8'), original)
            await run('window.dispatchEvent(new KeyboardEvent("keydown",{key:"s",ctrlKey:true}))')
            await wait('document.querySelector("#status").textContent==="Saved"')
            assert.equal(fs.readFileSync(source, 'utf8'), '\ufeff// ' + original.slice(1))
            const sidebar = await run('document.querySelector("aside").offsetHeight')
            await click('#term')
            await wait('!!document.querySelector("#shells option")')
            const fraction = () =>
                run('document.querySelector("#panel").offsetHeight/document.querySelector("#work").offsetHeight')
            assert.ok((await fraction()) <= 0.26)
            assert.equal(await run('document.querySelector("aside").offsetHeight'), sidebar)
            await run('document.querySelector("#panel").style.setProperty("--split","90%")')
            assert.ok((await fraction()) <= 0.505)
            await click('#hideTerm')
            await click('#toggleTerm')
            assert.equal(await run('document.querySelectorAll("#shells option").length'), 1)
            assert.equal(await run('document.querySelector("#documents textarea").value.startsWith("// ")'), true)
            if (process.platform !== 'win32') {
                fs.writeFileSync(path.join(work, 'extra note.md'), 'Open command fixture')
                await wait('document.querySelector("#screen").innerText.includes("ready>")')
                await run(
                    'window.parande.input(document.querySelector("#shells").value, "open \\"extra note.md\\" hello.ts\\r")',
                )
                await wait('document.querySelectorAll("#documents textarea").length===2')
                await wait('document.activeElement===area')
                assert.equal(
                    await run('document.querySelectorAll("#documents textarea")[1].value'),
                    'Open command fixture',
                )
                assert.equal(fs.readFileSync(source, 'utf8'), '\ufeff// ' + original.slice(1))
            }
            await run('area.focus();area.setSelectionRange(0,0);document.execCommand("insertText",false,"draft ")')
            const { fixture } = await import('../build/tests/gguf-fixture.js')
            const bytes = fixture({ name: '<img src=x onerror=alert(1)>', repeat: 130 })
            fs.writeFileSync(localModel, bytes)
            fs.writeFileSync(runtime, 'invalid executable', { mode: 0o700 })
            await click('#models')
            await wait('!document.getElementById("modelsPage").classList.contains("busy")')
            await click('#addModel')
            await wait('!!document.querySelector("#forgetModel")')
            assert.equal(
                await run('document.querySelector("#modelTitle").textContent'),
                '<img src=x onerror=alert(1)>',
            )
            assert.equal(await run('document.querySelector("#modelTitle img")'), null)
            assert.equal(reviews, 0)
            await click('[data-model-pane="tensors"]')
            assert.equal(await run('document.querySelectorAll(".tensorTable tbody tr").length'), 100)
            await run(
                'const filter=document.getElementById("tensorQuery");filter.value="output_norm";filter.dispatchEvent(new Event("input"))',
            )
            assert.equal(await run('document.querySelectorAll(".tensorTable tbody tr").length'), 1)
            await click('[data-model-pane="runtime"]')
            await click('#chooseRuntime')
            await wait('!document.getElementById("modelsPage").classList.contains("busy")')
            assert.equal(reviews, 1)
            assert.equal(await run('!!document.getElementById("forgetRuntime")'), false)
            if (process.platform !== 'win32') {
                fs.writeFileSync(
                    runtime,
                    '#!/bin/sh\nif [ "$1" = "--model" ]; then exec /bin/sleep 10; fi\necho "version: 123 --model --host UNIX socket --port --api-key-file --offline --alias --no-slots --no-webui --ctx-size --parallel --threads --batch-size --cache-type-k --cache-type-v --gpu-layers --no-mmproj"\n',
                )
                await click('#chooseRuntime')
                await wait('!!document.querySelector("#forgetRuntime")')
            }
            await click('[data-model-pane="summary"]')
            if (process.platform !== 'win32') {
                await run(
                    'const threads=document.querySelector(".planSettings input");threads.value="0";threads.dispatchEvent(new Event("input"))',
                )
                assert.equal(await run('document.querySelector("#runModel").disabled'), true)
                await run('threads.value="1024";threads.dispatchEvent(new Event("input"))')
                await click('#runModel')
                await wait('document.querySelector("#deploymentLabel").textContent.includes("declined")')
                // The private test worker waits in Loading. Stop it before the readiness probe.
                await click('#runModel')
                const loading = 'document.querySelector("#deploymentBar").dataset.phase==="Loading"'
                const stopped = 'document.querySelector("#deploymentBar").dataset.phase==="Stopped"'
                const current = 'document.querySelector("[data-deployment]").dataset.deployment'
                await wait(loading)
                const initial = await run(current)
                await click('#stopDeployment')
                await wait(stopped)
                const rows = await run('document.querySelectorAll("[data-deployment]").length')
                await click('#restartDeployment')
                await wait(loading)
                const restarted = await run(current)
                assert.notEqual(restarted, initial)
                assert.equal(await run('document.querySelectorAll("[data-deployment]").length'), rows)
                assert.equal(await run('document.querySelectorAll("[data-phase=Failed]").length'), 0)
                await click('#stopDeployment')
                await wait(stopped)
                assert.equal(launches, 3)
                await click('[data-model-pane="metrics"]')
                await wait(
                    '!document.querySelector(".runToolbar button").hidden && document.querySelector(".runToolbar strong").textContent.includes("Stopped")',
                )
                await click('.runToolbar button')
                await wait(
                    'document.querySelector(".runToolbar strong").textContent.includes(' +
                        JSON.stringify(initial.slice(0, 5)) +
                        ')',
                )
                await click('[data-model-pane="summary"]')
            }
            await run('window.machineTicks=0;window.parande.onMachine(()=>window.machineTicks++)')
            await click('#machines')
            await wait('window.machineTicks>=2 && document.querySelector("#cpuValue").textContent.includes("%")')
            assert.equal(await run('document.querySelector("#panel").hidden'), false)
            if (process.platform !== 'win32') {
                await wait('document.querySelector("#processRows tr")!==null')
                await run(
                    'document.querySelector("#processQuery").focus();document.execCommand("insertText",false,"' +
                        process.pid +
                        '")',
                )
                await wait(
                    'Array.from(document.querySelectorAll("#processRows tr")).some(r=>r.cells[1].textContent==="' +
                        process.pid +
                        '")',
                )
                await click('#processRows tr')
                await wait('!document.querySelector("#processDetails").hidden')
            }
            await click('#pauseSampling')
            await wait('document.querySelector("#liveState").textContent==="Paused"')
            await wait('!document.querySelector("#scrub").hidden')
            await run(
                'const cursor=document.getElementById("cursor");cursor.value=0;cursor.dispatchEvent(new Event("input"))',
            )
            const stamp = await run('document.querySelector("#cursorTime").textContent')
            await click('[data-span="60000"]')
            for (const resource of [
                'CPU',
                'Memory',
                'Storage',
                'Network',
                'Accelerators',
                'Events',
                'Processes',
            ]) {
                await click('[data-resource="' + resource + '"]')
                assert.equal(await run('document.querySelector("#resourceTitle").textContent'), resource)
                assert.equal(await run('document.querySelector("#cursorTime").textContent'), stamp)
                assert.ok(await run('document.querySelector("#resourceDetail").innerText.length>0'))
                assert.ok(await run('document.querySelector("#processList").hidden'))
            }
            await click('#definitions')
            await wait('document.getElementById("metricHelp").open')
            await click('#metricHelp button')
            await run(
                'const cadence=document.getElementById("samplingPeriod");cadence.value=2000;cadence.dispatchEvent(new Event("change"))',
            )
            await click('#pauseSampling')
            await wait('!document.getElementById("processList").hidden')
            await wait('document.getElementById("sourceInfo").textContent.includes("Refresh 2 s")')
            await click('#tabs .tab[title="Models"]')
            await wait(
                '!document.getElementById("modelsPage").hidden && document.getElementById("machinePage").hidden',
            )
            await click('#tabs .tab[title$="hello.ts"]')
            assert.equal(await run('area.value.startsWith("draft // ")'), true)
            await run('document.execCommand("undo")')
            assert.equal(await run('area.value.startsWith("// ")'), true)
            const ticks = await run('window.machineTicks')
            await new Promise((r) => setTimeout(r, 1200))
            assert.equal(await run('window.machineTicks'), ticks)
            await click('.machine-tab')
            await click('#tabs .tab.active button[title^="Close"]')
            assert.equal(await run('document.querySelector("#processRows").childElementCount'), 0)
            await click('#models')
            await wait('!document.getElementById("modelsPage").classList.contains("busy")')
            await run('window.confirm=()=>true;void 0')
            await click('#forgetModel')
            await wait('!document.querySelector("[data-registration]")')
            await click('button[title="Close Models"]')
            assert.deepEqual(fs.readFileSync(localModel), bytes)
            assert.equal(fs.readFileSync(source, 'utf8'), '\ufeff// ' + original.slice(1))
            // Exercise the real preload and console with a controlled generator.
            const { Requests } = await import('../build/src/platform/desktop/completions.js')
            const { ipcMain } = require('electron')
            const { setTimeout: delay } = require('node:timers/promises')
            const { RunTrace } = await import('../build/src/platform/desktop/traces.js')
            const trace = new RunTrace('fixture')
            trace.transition({ id: 'fixture', phase: 'Ready', pid: process.pid, detail: '' })
            const requests = new Requests(
                'fixture',
                1,
                2048,
                async (input, emit, signal) => {
                    emit('<img src=x onerror=alert(1)>')
                    if (input.prompt === 'cancel me') await delay(12000, undefined, { signal })
                    emit(' · 🙂')
                    return { inputTokens: 2, outputTokens: 3, finish: 'stop' }
                },
                () => {},
                120000,
                (m) => trace.record(m),
            )
            ipcMain.removeHandler('inferenceMetrics')
            ipcMain.handle('inferenceMetrics', (_, id) => (id === 'fixture' ? trace.snapshot() : null))
            ipcMain.removeHandler('inference')
            ipcMain.handle('inference', (_, c) => requests.command(c))
            window.webContents.send('deployment:state', {
                id: 'fixture',
                file: 'example.gguf',
                phase: 'Ready',
                pid: process.pid,
                detail: 'Fixture',
                started: Date.now(),
                launch: {
                    modelName: 'Example GGUF',
                    threads: 4,
                    layers: 0,
                    context: 2048,
                    slots: 1,
                    idle: 5,
                    batch: 256,
                    version: 'test',
                    runtimeDigest: 'abc',
                    modelDigest: 'def',
                },
            })
            await wait('!document.querySelector("#deploymentStatus").hidden')
            await click('#deploymentStatus')
            await wait('!document.querySelector("#consolePane").hidden')
            const send = async (value) => {
                await run('document.querySelector("#promptText").value=' + JSON.stringify(value))
                await click('#submitPrompt')
            }
            await send('first')
            await wait('document.querySelector("#requestState").textContent==="Completed"')
            assert.equal(await run('document.querySelector("#completionOutput img")===null'), true)
            assert.equal(
                await run('document.querySelector("#completionOutput").textContent'),
                '<img src=x onerror=alert(1)> · 🙂',
            )
            assert.equal(await run('document.activeElement.id'), 'promptText')
            await click('#retryPrompt')
            await wait(
                'document.querySelectorAll("#requestList button").length===2 && document.querySelector("#requestState").textContent==="Completed"',
            )
            await send('cancel me')
            await wait('document.querySelector("#requestState").textContent==="Streaming"')
            await click('#cancelPrompt')
            await wait('document.querySelector("#requestState").textContent.includes("Cancelled")')
            await send('third')
            await wait('document.querySelector("#requestState").textContent==="Completed"')
            await click('#deploymentProcess')
            await wait('document.querySelector("#chosenState").textContent.includes("PID ' + process.pid + ' ")')
            await click('#deploymentStatus')
            await wait('document.querySelector("#requestList").childElementCount===4')
            await click('#clearPrompts')
            assert.equal(await run('document.querySelector("#completionOutput").textContent'), '')
            assert.equal(await run('document.querySelector("#submittedText").textContent'), '')
            await click('[data-model-pane="chat"]')
            await run(
                'document.querySelector("#chatDraft").value="private test";document.querySelector("#chatDraft").dispatchEvent(new Event("input"))',
            )
            await click('#chatSend')
            await wait('document.querySelector("#chatNotice").textContent==="Completed"')
            assert.equal(await run('document.querySelector("#chatLog img")===null'), true)
            assert.equal(await run('Object.keys(localStorage).some(k=>k.startsWith("parande.chat."))'), false)
            await run('window.originalConfirm = window.confirm; window.confirm=()=>true;void 0')
            await click('[popovertarget="chatOptions"]')
            await wait('document.querySelector("#chatOptions").matches(":popover-open")')
            await click('#chatSave')
            assert.equal(await run('document.querySelector("#chatPrivacy").textContent'), 'Saved locally')
            assert.equal(
                await run(
                    'JSON.parse(localStorage.getItem(Object.keys(localStorage).find(k=>k.startsWith("parande.chat.")))).turns[0].user',
                ),
                'private test',
            )
            await click('#chatSave')
            assert.equal(await run('Object.keys(localStorage).some(k=>k.startsWith("parande.chat."))'), false)
            await run('window.confirm=window.originalConfirm;void 0')
            await click('[data-model-pane="metrics"]')
            await wait('!!document.querySelector("button.runRow")')
            await click('button.runRow')
            await wait('!!document.querySelector(".runDetail")')
            assert.equal(
                await run('document.getElementById("inferenceMetrics").textContent.includes("private test")'),
                false,
            )
            await click('.runToolbar button:nth-of-type(3)')
            assert.equal(
                await run('document.querySelector(".runToolbar button:nth-of-type(3)").textContent'),
                'Resume',
            )
            await click('[data-model-pane="chat"]')
            await click('#chatDuplicate')
            assert.equal(await run('document.querySelectorAll("#chatLog article").length'), 1)
            await click('#chatNew')
            assert.equal(await run('document.querySelectorAll("#chatLog article").length'), 0)
            requests.close()
            done()
        } catch (error) {
            done(error)
        }
    })
})
import(pathToFileURL(path.join(__dirname, '../build/src/platform/desktop/main.js')).href).catch(done)
