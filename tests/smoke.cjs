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
let reviews = 0
dialog.showOpenDialog = async (_win, options) => ({
    canceled: false,
    filePaths: [
        options.title?.includes('GGUF') ? localModel : options.title?.includes('llama-server') ? runtime : work,
    ],
})
dialog.showMessageBox = async (_win, options) => {
    if (options.title === 'Runtime approval') reviews++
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
            await wait('!!document.querySelector("textarea")')
            assert.equal(await run('document.querySelector("textarea").selectionStart'), 0)
            assert.equal(fs.readFileSync(source, 'utf8'), original)
            await run(
                'const area=document.querySelector("textarea");area.focus();area.setSelectionRange(0,0);document.execCommand("insertText",false,"// ")',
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
            assert.equal(await run('document.querySelector("textarea").value.startsWith("// ")'), true)
            if (process.platform !== 'win32') {
                fs.writeFileSync(path.join(work, 'extra note.md'), 'Open command fixture')
                await wait('document.querySelector("#screen").innerText.includes("ready>")')
                await run(
                    'window.parande.input(document.querySelector("#shells").value, "open \\"extra note.md\\" hello.ts\\r")',
                )
                await wait('document.querySelectorAll("textarea").length===2')
                await wait('document.activeElement===area')
                assert.equal(await run('document.querySelectorAll("textarea")[1].value'), 'Open command fixture')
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
            await click('[data-model-pane="summary"]')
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
            done()
        } catch (error) {
            done(error)
        }
    })
})
import(pathToFileURL(path.join(__dirname, '../build/src/platform/desktop/main.js')).href).catch(done)
