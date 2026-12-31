import { copyFileSync, existsSync, chmodSync } from 'node:fs'
for (const file of ['index.html', 'style.css']) {
    copyFileSync('src/interface/' + file, 'build/src/interface/' + file)
}
if (process.platform === 'darwin') {
    const helper = 'node_modules/node-pty/prebuilds/darwin-' + process.arch + '/spawn-helper'
    if (existsSync(helper)) chmodSync(helper, 0o755)
}

if (process.platform === 'darwin') {
    const { spawnSync } = await import('node:child_process')
    const { rmSync } = await import('node:fs')
    const output = 'build/src/platform/desktop/monitor'
    rmSync(output, { force: true })
    const result = spawnSync(
        '/usr/bin/clang',
        [
            '-fobjc-arc',
            '-O2',
            '-mmacosx-version-min=12.0',
            'src/platform/desktop/native/monitor.m',
            '-framework',
            'Foundation',
            '-framework',
            'IOKit',
            '-framework',
            'Metal',
            '-o',
            output,
        ],
        { stdio: 'inherit' },
    )
    // Ad hoc signing covers local development builds only.
    if (
        result.status !== 0 ||
        spawnSync('/usr/bin/codesign', ['--force', '--sign', '-', '--timestamp=none', output]).status !== 0 ||
        spawnSync('/usr/bin/codesign', ['--verify', '--strict', output]).status !== 0
    ) {
        rmSync(output, { force: true })
        console.warn('Native monitor unavailable. Using basic macOS counters.')
    }
}
