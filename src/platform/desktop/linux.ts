import { readFile, readdir, readlink } from 'node:fs/promises'
import type { IO, Resources } from '../../observability/resources.js'
import type { Accelerator, Memory } from '../../core/machine.js'

const read = (file: string) => readFile(file, 'utf8').catch(() => '')
function field(text: string, key: string, factor = 1) {
    const m = new RegExp('^' + key + ':?\\s+(\\d+)', 'm').exec(text)
    return m ? Number(m[1]) * factor : null
}
export function memoryInfo(info: string, vm: string, pressure: string, page: number): Partial<Memory> {
    const kb = (key: string) => field(info, key, 1024)
    const swapTotal = kb('SwapTotal'),
        swapFree = kb('SwapFree')
    const stalled = /^some avg10=([0-9.]+)/m.exec(pressure)
    return {
        available: kb('MemAvailable'),
        cache: kb('Cached'),
        swapTotal,
        swapUsed: swapTotal != null && swapFree != null ? swapTotal - swapFree : null,
        swapIn: page ? field(vm, 'pswpin', page) : null,
        swapOut: page ? field(vm, 'pswpout', page) : null,
        stalled: stalled ? Number(stalled[1]) : null,
    }
}
export function interfaces(text: string): IO[] {
    const out: IO[] = []
    for (const line of text.split('\n')) {
        const m = /^\s*([a-zA-Z0-9_.-]{1,15}):\s*(.+)$/.exec(line)
        if (!m || m[1] === '.' || m[1] === '..') continue
        const a = m[2].trim().split(/\s+/).map(Number)
        if (a.length !== 16 || !a.every(Number.isSafeInteger)) continue
        out.push({
            name: m[1],
            identity: 'net/' + m[1],
            kind: m[1] === 'lo' ? 'Loopback' : 'Interface',
            read: a[0],
            write: a[8],
            reads: a[1],
            writes: a[9],
            errors: a[2] + a[10],
            drops: a[3] + a[11],
        })
        if (out.length === 64) break
    }
    return out
}
export function disks(text: string, whole?: Set<string>): IO[] {
    const out: IO[] = []
    for (const line of text.split('\n')) {
        const [major, minor, name, ...rest] = line.trim().split(/\s+/)
        if (!name || !/^[\w.-]{1,32}$/.test(name) || /^(loop|ram|zram)\d+$/.test(name)) continue
        if (
            whole
                ? !whole.has(name)
                : !/^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+|pmem\d+|dm-\d+|md\d+)$/.test(name)
        )
            continue
        const a = rest.map(Number)
        if (a.length < 11 || !a.every(Number.isSafeInteger)) continue
        out.push({
            name,
            identity: 'disk/' + major + '/' + minor,
            kind: 'Disk',
            read: a[2] * 512,
            write: a[6] * 512,
            reads: a[0],
            writes: a[4],
            readMs: a[3],
            writeMs: a[7],
            errors: null,
            drops: null,
        })
        if (out.length === 32) break
    }
    return out
}
async function gpus(): Promise<Accelerator[]> {
    const names = await readdir('/sys/class/drm').catch(() => [] as string[])
    return Promise.all(
        names
            .filter((n) => /^card\d+$/.test(n))
            .slice(0, 16)
            .map(async (name) => {
                const [busy, used, total] = await Promise.all(
                    ['gpu_busy_percent', 'mem_info_vram_used', 'mem_info_vram_total'].map(async (key) => {
                        const s = (await read('/sys/class/drm/' + name + '/device/' + key)).trim()
                        return /^\d+$/.test(s) ? Number(s) : null
                    }),
                )
                return { name, unified: null, busy, used, total }
            }),
    )
}
export async function linuxResources(page: number): Promise<Resources> {
    const start = performance.now()
    const [info, vm, pressure, net, io, whole, accelerators, group] = await Promise.all([
        read('/proc/meminfo'),
        read('/proc/vmstat'),
        read('/proc/pressure/memory'),
        read('/proc/net/dev'),
        read('/proc/diskstats'),
        readdir('/sys/block')
            .then((names) => new Set(names))
            .catch(() => undefined),
        gpus(),
        read('/proc/self/cgroup').then((s) => groupInfo(s)),
    ])
    const ioAt = (performance.now() + start) / 2
    const network = interfaces(net)
    await Promise.all(
        network.map(async (d) => {
            const path = '/sys/class/net/' + d.name
            const [target, index] = await Promise.all([readlink(path).catch(() => ''), read(path + '/ifindex')])
            if (target && d.kind !== 'Loopback') d.kind = target.includes('/virtual/') ? 'Virtual' : 'Physical'
            if (index) d.identity += '/' + index.trim()
        }),
    )
    const block = disks(io, whole)
    if (whole)
        await Promise.all(
            block.map(async (d) => {
                d.identity += '/' + (await read('/sys/block/' + d.name + '/diskseq')).trim()
            }),
        )
    return {
        ioAt,
        memory: { ...memoryInfo(info, vm, pressure, page), ...group },
        devices: [...block, ...network],
        accelerators,
    }
}

// Read the current unified group only. Its quota can be further restricted
// by parent groups or CPU affinity. Never expose paths or membership names.
export async function groupInfo(membership: string, reader: typeof read = read): Promise<Partial<Memory>> {
    const relative = /^0::\/([^\r\n]*)$/m.exec(membership)?.[1]
    if (
        relative === undefined ||
        relative.includes('\0') ||
        relative.split('/').some((c) => c === '..' || c === '.')
    )
        return {}
    const base = '/sys/fs/cgroup/' + (relative ? relative + '/' : '')
    const [current, limit, cpu] = await Promise.all(
        ['memory.current', 'memory.max', 'cpu.max'].map((file) => reader(base + file)),
    )
    const bytes = (s: string) => (/^\d+$/.test(s.trim()) && Number.isSafeInteger(Number(s)) ? Number(s) : null)
    const m = /^(\d+)\s+(\d+)$/.exec(cpu.trim())
    return {
        groupCurrent: bytes(current),
        groupLimit: bytes(limit),
        groupCPU: m && Number(m[2]) > 0 ? Number(m[1]) / Number(m[2]) : null,
    }
}
