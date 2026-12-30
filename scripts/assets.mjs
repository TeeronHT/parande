import { copyFileSync, existsSync, chmodSync } from 'node:fs'
for (const file of ['index.html', 'style.css']) {
    copyFileSync('src/interface/' + file, 'build/src/interface/' + file)
}
if (process.platform === 'darwin') {
    const helper = 'node_modules/node-pty/prebuilds/darwin-' + process.arch + '/spawn-helper'
    if (existsSync(helper)) chmodSync(helper, 0o755)
}
