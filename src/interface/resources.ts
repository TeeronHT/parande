import { $, el, select } from './dom.js'
import type { Frame, Observation } from '../observability/timeline.js'
import type { Reading, ProcessRow } from '../core/machine.js'

export const sections = ['CPU', 'Memory', 'Storage', 'Network', 'Accelerators', 'Processes', 'Events'] as const
export type Section = 'Overview' | (typeof sections)[number]
export function bytes(value: Reading) {
    if (value == null) return '—'
    const i = Math.max(0, Math.min(5, Math.floor(Math.log2(value || 1) / 10)))
    return (value / 1024 ** i).toFixed(i < 2 ? 0 : 1) + ' ' + ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'][i]
}
export const pct = (n: Reading) => (n == null ? '—' : n.toFixed(1) + '%')
export const clock = (time: number) => new Date(time).toLocaleTimeString([], { hour12: false })
const rate = (n: Reading) => (n == null ? '—' : bytes(n) + '/s')
const decimal = (n: Reading, unit: string) => (n == null ? '—' : n.toFixed(2) + unit)
type Series = { title: string; get: (s: Frame) => Reading; format: (n: Reading) => string; max?: number }
export function charts(section: Section, s: Frame): [Series, Series] {
    const selectDevice = select('device')
    const disk = section === 'Storage',
        io = disk || section === 'Network'
    const devices = io ? s.devices.filter((d) => (d.kind === 'Disk') === disk).map((d) => d.name) : []
    if (section === 'Memory') {
        devices.push('Host', 'Swap')
        if (s.selected) devices.push('Selected process')
    }
    if (section === 'Accelerators') s.accelerators.forEach((d, i) => devices.push(i + 1 + ' · ' + d.name))
    selectDevice.hidden = !devices.length
    const options = JSON.stringify(devices)
    if (selectDevice.dataset.options !== options) {
        const old = selectDevice.value
        selectDevice.replaceChildren(...devices.map((name) => new Option(name, name)))
        if (devices.includes(old)) selectDevice.value = old
        selectDevice.dataset.options = options
    }
    const selected = selectDevice.value
    if (io) {
        const match = (f: Frame) => f.devices.find((d) => d.name === selected && (d.kind === 'Disk') === disk)
        return [
            { title: disk ? 'Read' : 'Receive', get: (f) => match(f)?.read ?? null, format: rate },
            { title: disk ? 'Write' : 'Transmit', get: (f) => match(f)?.write ?? null, format: rate },
        ]
    }
    if (section === 'CPU')
        return [
            { title: 'User', get: (f) => f.shares.user, format: pct, max: 100 },
            { title: 'System', get: (f) => f.shares.system, format: pct, max: 100 },
        ]
    if (section === 'Memory') {
        if (selected === 'Swap')
            return [
                { title: 'Swap in', get: (f) => f.memory.swapIn, format: rate },
                { title: 'Swap out', get: (f) => f.memory.swapOut, format: rate },
            ]
        if (selected === 'Selected process')
            return [
                { title: 'RSS', get: (f) => f.selected?.resident ?? null, format: bytes },
                { title: 'Footprint', get: (f) => f.selected?.footprint ?? null, format: bytes },
            ]
        return [
            { title: 'RAM − free', get: (f) => f.used, format: bytes, max: s.total },
            {
                title: 'Swap used',
                get: (f) => f.memory.swapUsed,
                format: bytes,
                max: s.memory.swapTotal ?? undefined,
            },
        ]
    }
    if (section === 'Accelerators') {
        const index = selectDevice.selectedIndex
        const match = (f: Frame) =>
            f.accelerators[index]?.name === s.accelerators[index]?.name ? f.accelerators[index] : undefined
        return [
            { title: 'Device busy', get: (f) => match(f)?.busy ?? null, format: pct, max: 100 },
            { title: 'Device memory', get: (f) => match(f)?.used ?? null, format: bytes },
        ]
    }
    return [
        { title: 'CPU', get: (f) => f.cpu, format: pct, max: 100 },
        {
            title: 'RAM − free',
            get: (f) => f.used,
            format: (n) => bytes(n) + ' / ' + bytes(s.total),
            max: s.total,
        },
    ]
}
export function inspect(section: Section, s: Frame, events: Observation[], span: number, failed: boolean) {
    const root = $('resourceDetail')
    const out = document.createDocumentFragment()
    function note(text: string) {
        out.append(el('p', 'readingNote', text))
    }
    function table(title: string, headers: string[], rows: string[][]) {
        out.append(el('h3', '', title))
        const grid = el('table')
        grid.setAttribute('aria-label', title)
        const head = grid.createTHead().insertRow()
        for (const name of headers) head.append(el('th', '', name))
        const body = grid.createTBody()
        for (const cells of rows) {
            const row = body.insertRow()
            for (const cell of cells) row.insertCell().textContent = cell
        }
        out.append(grid)
    }
    const m = s.memory
    if (section === 'CPU') {
        if (m.groupCPU != null)
            note(
                'Local cgroup quota · ' +
                    m.groupCPU.toFixed(2) +
                    ' logical CPUs. The table covers the OS CPU counters.',
            )
        const all = [s.shares, ...s.perCore]
        table(
            'Logical CPUs',
            ['CPU', 'Busy', 'User', 'System', 'Idle'],
            all.map((c, i) => [i ? String(i - 1) : 'All', pct(c.busy), pct(c.user), pct(c.system), pct(c.idle)]),
        )
        note('The total weights each logical CPU by measured time. Thread counts are shown on process selection.')
    } else if (section === 'Memory') {
        if (m.groupCurrent != null || m.groupLimit != null) {
            table('Local cgroup', ['Current', 'Configured limit'], [[bytes(m.groupCurrent), bytes(m.groupLimit)]])
            note(
                'Host memory is shown separately. An unset or unreadable limit appears as a dash. Parent limits can also apply.',
            )
        }
        table(
            'Physical memory',
            ['Reading', 'Value'],
            [
                ['Total', bytes(s.total)],
                ['Free', bytes(s.free)],
                ['Available', bytes(m.available)],
                ['RAM − free', bytes(s.used)],
                ['Pressure', m.pressure ?? '—'],
                ['Memory stalls · 10 s', pct(m.stalled)],
                [s.source === 'macOS native' ? 'File-backed pages' : 'Cached', bytes(m.cache)],
                ['Wired', bytes(m.wired)],
                ['Compressor storage', bytes(m.compressed)],
            ],
        )
        table(
            'Swap',
            ['Used', 'Total', 'In', 'Out'],
            [[bytes(m.swapUsed), bytes(m.swapTotal), rate(m.swapIn), rate(m.swapOut)]],
        )
        note(
            'Memory categories can overlap. ' +
                (s.selected
                    ? 'Selected · ' +
                      s.selected.name +
                      ' · RSS ' +
                      bytes(s.selected.resident) +
                      ' · Footprint ' +
                      bytes(s.selected.footprint)
                    : 'Select a process in Overview to inspect its memory.'),
        )
    } else if (section === 'Storage' || section === 'Network') {
        const disk = section === 'Storage'
        const rows = s.devices.filter((d) => (d.kind === 'Disk') === disk)
        if (disk) {
            if (s.volumes.length)
                table(
                    'Volume capacity',
                    ['Volume', 'Available', 'Total'],
                    s.volumes.map((v) => [v.name, bytes(v.available), bytes(v.total)]),
                )
            else note('Volume capacity unavailable.')
            note('Volumes may share storage. Device traffic is measured separately.')
        }
        if (!rows.length) note(disk ? 'Disk counters unavailable.' : 'Interface counters unavailable.')
        else {
            table(
                disk ? 'Disk traffic' : 'Interface traffic',
                disk
                    ? ['Drive', 'Read', 'Write', 'Reads/s', 'Writes/s']
                    : ['Interface', 'Receive', 'Transmit', 'Rx pkt/s', 'Tx pkt/s'],
                rows.map((d) => [
                    d.name,
                    rate(d.read),
                    rate(d.write),
                    decimal(d.reads, ''),
                    decimal(d.writes, ''),
                ]),
            )
            if (disk)
                table(
                    'Mean completion time',
                    ['Drive', 'Read', 'Write'],
                    rows.map((d) => [d.name, decimal(d.readLatency, ' ms'), decimal(d.writeLatency, ' ms')]),
                )
            else
                table(
                    'Interface health',
                    ['Name', 'Type', 'Errors/s', s.source === 'macOS native' ? 'Rx drops/s' : 'Drops/s'],
                    rows.map((d) => [d.name, d.kind, decimal(d.errors, ''), decimal(d.drops, '')]),
                )
        }
    } else if (section === 'Accelerators') {
        if (s.accelerators.length)
            table(
                'Graphics devices',
                ['Device', 'Memory type', 'Busy', 'Used', 'Total'],
                s.accelerators.map((d) => [
                    d.name,
                    d.unified == null ? 'Unknown' : d.unified ? 'Unified' : 'Discrete',
                    pct(d.busy),
                    bytes(d.used),
                    bytes(d.total),
                ]),
            )
        else note('No supported accelerator data. This does not rule out an installed GPU.')
        note(
            'Unified memory shares system RAM. Metal supplies device information only. Unsupported utilization and memory counters appear as a dash.',
        )
    } else if (section === 'Events') {
        const recent = events.filter((e) => (failed || e.time <= s.time) && e.time >= s.time - span)
        if (recent.length)
            table(
                'Observations',
                ['Time', 'Event', 'Process', 'PID'],
                recent.map((e) => [clock(e.time), e.label, e.name ?? '—', String(e.pid ?? '—')]),
            )
        else note('No observed changes in this interval.')
        note(
            'Polling can miss short processes. Process changes require consecutive complete lists from the same source.',
        )
    }
    root.replaceChildren(out)
}
export function ancestry(row: ProcessRow, rows: ProcessRow[]) {
    const info = [
        'CPU time ' + decimal(row.cpuMs == null ? null : row.cpuMs / 1000, ' s'),
        'Threads ' + (row.threads ?? '—'),
    ]
    if (row.started != null) info.push('Started ' + new Date(row.started).toLocaleString())
    const parent = rows.find((r) => r.pid === row.parent)
    if (parent) info.push('Parent ' + parent.name + ' (' + parent.pid + ')')
    const children = rows.filter((r) => r.parent === row.pid)
    if (children.length)
        info.push(
            'Children ' +
                children
                    .slice(0, 6)
                    .map((c) => c.name + ' (' + c.pid + ')')
                    .join(', ') +
                (children.length > 6 ? ' +' + (children.length - 6) : ''),
        )
    return info.join('   ·   ')
}
