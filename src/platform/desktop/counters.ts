import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { cpus, totalmem, freemem, release } from 'node:os'
import { readdir, readFile } from 'node:fs/promises'
import type { Counter, Snapshot } from '../../observability/metrics.js'
const execute = promisify(execFile)
const limit = 4096
type Table = Pick<Snapshot, 'rows' | 'coverage'>
const unavailable: Table = { rows: [], coverage: 'unavailable' }

function label(s: string) {
    return (
        s
            .replace(/[\p{Cc}\p{Cf}]/gu, '')
            .split('/')
            .at(-1)!
            .trim()
            .slice(0, 96) || 'Unnamed'
    )
}

// Use only the short executable name (ucomm). Never request args, command,
// environment, username or paths. lstart is in a fixed C locale and UTC.
export function macTable(output: string): Table {
    const rows: Counter[] = []
    let partial = false
    for (const line of output.split('\n')) {
        if (!line.trim()) continue
        if (rows.length === limit) {
            partial = true
            break
        }
        const m =
            /^\s*(\d+)\s+(\d+|\-)\s+([A-Za-z]{3}\s+[A-Za-z]{3}\s+\d{1,2}\s+\d\d:\d\d:\d\d\s+\d{4})\s+(\S+)\s+(\d+|-)\s+(.+)$/.exec(
                line,
            )
        if (!m) {
            partial = true
            continue
        }
        const clock = /^(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)$/.exec(m[4])
        rows.push({
            pid: +m[1],
            owner: m[2] === '-' ? null : +m[2],
            start: m[3].replace(/\s+/g, ' '),
            name: label(m[6]),
            ms: clock ? 1000 * (Number(clock[1] ?? 0) * 3600 + Number(clock[2]) * 60 + Number(clock[3])) : null,
            resident: m[5] === '-' ? null : Number(m[5]) * 1024,
        })
    }
    return { rows, coverage: !rows.length ? 'unavailable' : partial ? 'partial' : 'complete' }
}

export function linuxRow(line: string, ticks: number, page: number, owner: number | null): Counter {
    const start = line.indexOf('('),
        end = line.lastIndexOf(')')
    const fields = line.slice(end + 2).split(' ')
    const pid = Number(line.slice(0, start).trim())
    const ms = (1000 * (Number(fields[11]) + Number(fields[12]))) / ticks
    const resident = Number(fields[21]) * page
    if (
        start < 1 ||
        end <= start ||
        !Number.isSafeInteger(pid) ||
        !Number.isFinite(ms) ||
        !Number.isFinite(resident) ||
        !/^\d+$/.test(fields[19])
    )
        throw Error('Invalid process counters')
    return { pid, start: fields[19], name: label(line.slice(start + 1, end)), ms, resident, owner }
}
let units: Promise<number[]> | undefined
async function linuxTable(signal: AbortSignal): Promise<Table> {
    units ??= Promise.all(
        ['CLK_TCK', 'PAGESIZE'].map(async (name) => {
            const { stdout } = await execute('/usr/bin/getconf', [name], { timeout: 750, env: { LC_ALL: 'C' } })
            const n = Number(stdout)
            if (!Number.isSafeInteger(n) || n <= 0) throw Error('Unknown units')
            return n
        }),
    ).catch((e) => {
        units = undefined
        throw e
    })
    const [ticks, page] = await units
    const ids = (await readdir('/proc')).filter((id) => /^\d+$/.test(id))
    const rows: Counter[] = []
    let partial = ids.length > limit
    for (let i = 0; i < Math.min(ids.length, limit); i += 32) {
        signal.throwIfAborted()
        await Promise.all(
            ids.slice(i, i + 32).map(async (id) => {
                try {
                    const path = '/proc/' + id + '/stat'
                    const data = await readFile(path, 'utf8')
                    // Personal view only. No account identity is needed here.
                    rows.push(linuxRow(data, ticks, page, null))
                } catch (e) {
                    if ((e as NodeJS.ErrnoException).code !== 'ENOENT') partial = true
                }
            }),
        )
    }
    return { rows, coverage: !rows.length ? 'unavailable' : partial ? 'partial' : 'complete' }
}

async function table(signal: AbortSignal): Promise<Table> {
    try {
        if (process.platform === 'darwin') {
            const { stdout } = await execute('/bin/ps', ['-A', '-o', 'pid=,uid=,lstart=,time=,rss=,ucomm='], {
                env: { LC_ALL: 'C', TZ: 'UTC', COLUMNS: '512' },
                timeout: 850,
                maxBuffer: 2 * 1024 * 1024,
                signal,
            })
            return macTable(stdout)
        }
        if (process.platform === 'linux') return await linuxTable(signal)
    } catch {
        /* Return a fixed status. Errors from OS tools can contain private details. */
    }
    return unavailable
}
export async function collect(signal: AbortSignal): Promise<Snapshot> {
    const threads = cpus()
    let busy = 0,
        idle = 0
    for (const { times: t } of threads) {
        busy += t.user + t.nice + t.sys + t.irq
        idle += t.idle
    }
    const platform =
        process.platform === 'darwin' ? 'macOS · Darwin' : process.platform === 'win32' ? 'Windows' : 'Linux'
    const host = {
        time: Date.now(),
        monotonic: performance.now(),
        os: platform + ' ' + release(),
        arch: process.arch,
        cores: threads.length,
        busy,
        ticks: busy + idle,
        total: totalmem(),
        free: freemem(),
    }
    return { ...host, ...(await table(signal)) }
}
