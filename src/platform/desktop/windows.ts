import { win32 } from 'node:path'
import type { Counter } from '../../observability/metrics.js'

// A single fixed program for the subscription. No renderer input is inserted
// into the command. Read only a trigger byte and return one bounded JSON line.
const program = String.raw`
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
while ([Console]::In.Read() -eq 49) {
    $rows = [Collections.Generic.List[object]]::new()
    $partial = $false
    $start = [Diagnostics.Stopwatch]::GetTimestamp()
    foreach ($p in [Diagnostics.Process]::GetProcesses()) {
        try {
            if ($p.Id -eq 0) { continue }
            if ($rows.Count -ge 4096) { $partial = $true; continue }
            $born = $p.StartTime.ToUniversalTime()
            $name = $p.ProcessName
            $rss = $p.WorkingSet64
            $threads = $p.Threads.Count
            $cpu = $null
            try { $cpu = $p.TotalProcessorTime.TotalMilliseconds } catch {}
            if ($p.HasExited) { $partial = $true; continue }
            $rows.Add(@($p.Id, $born.ToFileTimeUtc().ToString(), $name, $cpu, $rss, $threads))
        } catch { $partial = $true }
        finally { $p.Dispose() }
    }
    $end = [Diagnostics.Stopwatch]::GetTimestamp()
    $at = ($start + $end) * 500.0 / [Diagnostics.Stopwatch]::Frequency
    $frame = @{v=1;rows=$rows;partial=$partial;processAt=$at}
    [Console]::WriteLine((ConvertTo-Json -Compress -Depth 4 -InputObject $frame))
    [Console]::Out.Flush()
}`
export function windowsCommand() {
    const root = process.env.SystemRoot
    if (!root || !win32.isAbsolute(root) || !/^[a-z]:\\/i.test(root))
        throw Error('Windows system directory unavailable')
    const cwd = win32.join(root, 'System32')
    return {
        file: win32.join(cwd, 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
        args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', program],
        cwd,
        env: {
            SystemRoot: root,
            WINDIR: root,
            PATH: cwd,
            PSModulePath: win32.join(cwd, 'WindowsPowerShell', 'v1.0', 'Modules'),
        },
    }
}

function check(ok: unknown): asserts ok {
    if (!ok) throw Error('Invalid Windows counters')
}
const count = (v: unknown) => Number.isSafeInteger(v) && Number(v) >= 0
export function windowsFrame(text: string) {
    check(text.length <= 2097152)
    const data = JSON.parse(text)
    check(
        data?.v === 1 &&
            typeof data.partial === 'boolean' &&
            Array.isArray(data.rows) &&
            data.rows.length <= 4096 &&
            data.rows.length > 0,
    )
    check(Number.isFinite(data.processAt) && data.processAt >= 0)
    const seen = new Set<number>()
    const rows: Counter[] = []
    for (const row of data.rows) {
        check(Array.isArray(row) && row.length === 6)
        const [pid, start, raw, ms, resident, threads] = row
        check(count(pid) && pid > 0 && !seen.has(pid) && typeof start === 'string' && /^\d{1,18}$/.test(start))
        check(
            typeof raw === 'string' &&
                raw.length <= 512 &&
                (ms === null || (Number.isFinite(ms) && ms >= 0)) &&
                count(resident) &&
                count(threads),
        )
        seen.add(pid)
        const started = Number(BigInt(start) / 10000n) - 11644473600000
        check(started > 0)
        const name =
            raw
                .replace(/[\p{Cc}\p{Cf}]/gu, '')
                .split(/[\\/]/)
                .at(-1)!
                .trim()
                .slice(0, 96) || 'Unnamed'
        rows.push({ pid, start, started, name, ms, resident, threads, owner: null })
    }
    return {
        source: 'Windows' as const,
        rows,
        processAt: Number(data.processAt),
        coverage: data.partial ? ('partial' as const) : ('complete' as const),
    }
}
