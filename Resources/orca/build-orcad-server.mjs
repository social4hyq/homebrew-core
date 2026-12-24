// Build the Orca runtime server (orcad) for OpenHarmony from the upstream checkout.
// Each entry runs in a fresh esbuild process with one retry to work around the
// OpenHarmony WASM esbuild Go GC mark-assertion in long-lived runs.
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

const { ORCA_SRC: ROOT, ORCA_OUT: OUT, ORCA_WEB: WEB, ORCA_PTY: PTY, ORCA_WATCHER: WATCHER } = process.env
if (!ROOT || !OUT || !WEB || !PTY || !WATCHER) {
  throw new Error('ORCA_SRC, ORCA_OUT, ORCA_WEB, ORCA_PTY and ORCA_WATCHER are required')
}

const req = createRequire(join(ROOT, 'package.json'))
const esbuild = req.resolve('esbuild/bin/esbuild')
const entry = await import(join(ROOT, 'config/scripts/orcad-distribution/server-bundle/orcad-entry-build.mjs'))
const baseArgs = [
  esbuild, '--bundle', '--platform=node', `--target=${entry.ORCAD_SERVER_BUILD_TARGET}`, '--format=cjs',
  ...entry.ORCAD_EXTERNAL_MODULES.map((name) => `--external:${name}`),
  '--external:*.node', '--minify', '--legal-comments=eof', '--log-level=error',
  '--define:import.meta.url=__orcadModuleUrl',
  '--define:import.meta.env.MODE="production"',
  '--log-override:empty-import-meta=error',
  '--define:process.env.NODE_ENV="production"',
  '--banner:js=var __orcadModuleUrl = require("node:url").pathToFileURL(__filename).href;',
  `--alias:jsonc-parser=${join(ROOT, 'node_modules', 'jsonc-parser', 'lib', 'esm', 'main.js')}`,
]

const ENTRY_TIMEOUT_MS = 5 * 60 * 1000
function bundle(entryPoint, outfile) {
  const args = [baseArgs[0], entryPoint, `--outfile=${outfile}`, ...baseArgs.slice(1)]
  const label = entryPoint.slice(ROOT.length + 1)
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    const started = Date.now()
    console.log(`bundling ${label} (attempt ${attempt})`)
    const result = spawnSync(process.execPath, args, { stdio: 'inherit', timeout: ENTRY_TIMEOUT_MS })
    const seconds = ((Date.now() - started) / 1000).toFixed(1)
    if (result.status === 0 && existsSync(outfile)) {
      console.log(`bundled ${label} in ${seconds}s`)
      return
    }
    if (attempt === 2) throw new Error(`esbuild failed for ${entryPoint} (exit ${result.status ?? result.signal})`)
    console.warn(`esbuild did not finish ${label} in ${seconds}s; retrying with a fresh process`)
  }
}

rmSync(OUT, { recursive: true, force: true })
mkdirSync(join(OUT, 'out', 'cli'), { recursive: true })

for (const ep of Object.values(entry.ORCAD_CHILD_ENTRY_POINTS)) {
  bundle(join(ROOT, ep), join(OUT, entry.orcadChildOutputFilename(ep)))
}
const serverOut = join(OUT, 'orcad-server.js')
bundle(join(ROOT, entry.ORCAD_ENTRY_POINT), serverOut)
writeFileSync(serverOut, entry.escapeLegalCommentTail(readFileSync(serverOut, 'utf8')))

bundle(join(ROOT, 'src/cli/index.ts'), join(OUT, 'out', 'cli', 'index.js'))
const { version } = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'))
writeFileSync(join(OUT, 'out', 'package.json'), `${JSON.stringify({ type: 'commonjs', private: true, version, commit: 'unknown' })}\n`)

const nm = join(OUT, 'node_modules')
const copyDir = (src, dst) => cpSync(src, dst, { recursive: true, dereference: true })
for (const pkg of ['node-pty', '@parcel/watcher']) {
  mkdirSync(dirname(join(nm, pkg)), { recursive: true })
  copyDir(join(ROOT, 'node_modules', pkg), join(nm, pkg))
}
for (const sub of ['prebuilds', 'build']) rmSync(join(nm, 'node-pty', sub), { recursive: true, force: true })
// The staged OpenHarmony node-pty addon has stock 3-argument resize; Orca's JS
// passes pixel dimensions too, which the addon rejects by argument count.
const unixTerminalPath = join(nm, 'node-pty', 'lib', 'unixTerminal.js')
const unixTerminal = readFileSync(unixTerminalPath, 'utf8')
const fiveArgResize = 'pty.resize(this._fd, cols, rows, pixels?.[0] ?? 0, pixels?.[1] ?? 0);'
if (!unixTerminal.includes(fiveArgResize)) {
  throw new Error(`unexpected node-pty resize call in ${unixTerminalPath}`)
}
writeFileSync(unixTerminalPath, unixTerminal.replace(fiveArgResize, 'pty.resize(this._fd, cols, rows);'))
for (const [src, dst] of [
  [PTY, join(nm, 'node-pty', 'build', 'orca-napi-openharmony-arm64', 'pty.node')],
  [WATCHER, join(nm, '@parcel', 'watcher', 'build', 'Release', 'watcher.node')],
]) {
  mkdirSync(dirname(dst), { recursive: true })
  cpSync(src, dst)
}
// @parcel/watcher's JS wrapper resolves these transitive helpers flatly at runtime.
for (const dep of ['picomatch', 'is-glob', 'is-extglob', 'detect-libc']) {
  copyDir(dirname(req.resolve(`${dep}/package.json`)), join(nm, dep))
}

if (!existsSync(join(WEB, 'web-index.html'))) throw new Error(`the web client build is missing web-index.html: ${WEB}`)
cpSync(WEB, join(OUT, 'web'), { recursive: true })
cpSync(join(ROOT, 'resources', 'native-chat-visuals'), join(OUT, 'native-chat-visuals'), { recursive: true })
console.log('orcad server bundle built')
