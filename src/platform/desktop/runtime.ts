import { execFile } from 'node:child_process'
import { tmpdir } from 'node:os'
import { realpath, mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { ModelError, type RuntimeInfo } from '../../core/models.js'

// Never forward free-form helper output, paths, or environment values to the renderer.
export function capabilities(version: string, help: string, devices: string): RuntimeInfo {
    const flag = (s: string) => new RegExp('(?:^|[\\s,])--' + s + '(?=[\\s,=]|$)', 'm').test(help)
    const build = /\bversion:\s*(\d[.\w+-]{0,48})(?:\s+\(([a-f0-9]{6,40})\))?/i.exec(version)
    const backends = new Set<string>()
    for (const line of devices.split('\n')) {
        const m = /^\s*((?:Metal|CUDA|Vulkan|ROCm|SYCL|OpenCL|HIP|MUSA|CANN|BLAS|CPU|RPC)\d*)\s*:/i.exec(line)
        if (/^\s*Metal(?: device)?\s+\d+\s*:/i.test(line) && backends.size < 32) backends.add('Metal')
        if (m && backends.size < 32) backends.add(m[1])
    }
    return {
        version: build ? build[1] + (build[2] ? ' · ' + build[2] : '') : 'Unknown',
        devices: [...backends],
        noCache: flag('no-cache-prompt'),
        noAgent: flag('no-agent'),
        noProxy: flag('no-ui-mcp-proxy'),
        privateLaunch:
            /(?:unix|domain) socket|\.sock\b/i.test(help) &&
            [
                'api-key-file',
                'no-webui',
                'offline',
                'alias',
                'no-slots',
                'ctx-size',
                'parallel',
                'threads',
                'batch-size',
                'cache-type-k',
                'cache-type-v',
                'gpu-layers',
                'no-mmproj',
            ].every(flag),
        context: flag('ctx-size'),
        parallel: flag('parallel'),
        offload: flag('gpu-layers') || flag('n-gpu-layers'),
        server: flag('model') && flag('port') && flag('host'),
    }
}
export async function probeRuntime(path: string, signal: AbortSignal, verify: () => Promise<void>) {
    const cwd = await realpath(await mkdtemp(join(tmpdir(), 'parande-probe-')))
    const env: NodeJS.ProcessEnv = { LC_ALL: 'C', HOME: cwd, TMPDIR: cwd, PATH: '/usr/bin:/bin' }
    if (process.platform === 'win32') {
        env.SystemRoot = process.env.SystemRoot
        env.PATH = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32')
        env.USERPROFILE = env.TEMP = env.TMP = cwd
    }
    async function run(arg: '--version' | '--help' | '--list-devices') {
        await verify()
        signal.throwIfAborted()
        return new Promise<string>((resolve, reject) => {
            const child = execFile(
                path,
                [arg],
                {
                    cwd,
                    env,
                    signal,
                    timeout: 6000,
                    killSignal: 'SIGKILL',
                    windowsHide: true,
                    maxBuffer: 512 * 1024,
                    encoding: 'utf8',
                },
                (error, stdout, stderr) => {
                    if (error) reject(new ModelError('llama-server could not complete the ' + arg + ' check.'))
                    else resolve(stdout + '\n' + stderr)
                },
            )
            child.stdin?.end()
        })
    }
    try {
        const version = await run('--version')
        const help = await run('--help')
        let devices = ''
        if (/--list-devices\b/.test(help)) {
            try {
                devices = await run('--list-devices')
            } catch {
                signal.throwIfAborted()
            }
        }
        await verify()
        const info = capabilities(version, help, devices)
        if (!info.server) throw new ModelError('Could not identify the llama-server command line.')
        return info
    } finally {
        await rm(cwd, { recursive: true, force: true }).catch(() => {})
    }
}
