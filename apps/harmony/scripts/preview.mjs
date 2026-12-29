// Capture a local DevEco ArkUI preview without a device or signing profile.
// Use a new temp project for fixture screens. Never modify the shipping sources.
import assert from 'node:assert/strict'
import { spawn, execFileSync } from 'node:child_process'
import { closeSync, cpSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const ide = process.env.DEVECO_HOME || '/Applications/DevEco-Studio.app/Contents'
const binary = join(ide, 'sdk/default/openharmony/previewer/common/bin/Previewer')
const [screen = 'app', output = 'preview.jpg', ...sizes] = process.argv.slice(2)
const taskSteps = ['list', 'detail', 'back']
const policySteps = ['gate', 'policy', 'end', 'closed']
const flows = new Map([
  ['resize', ['outer', 'inner', 'split', 'outer-again']],
  ['taskDetail', taskSteps], ['todayDetail', taskSteps],
  ['navigation', ['today', 'inbox', 'quick', 'edit', 'selection']],
  ['policy', policySteps], ['policyFold', policySteps],
  ['support', ['feedback', 'back', 'deletion', 'closed']]
])
const textScale = Number(process.env.VITAL_TEXT_SCALE || 1)
assert.ok([1, 1.15, 1.3].includes(textScale), 'Supported preview text scales are 1, 1.15, 1.3')
assert.ok(screen !== 'app' || textScale === 1, 'Text stress tests require an isolated fixture')
const folder = mkdtempSync(join(tmpdir(), 'vital-preview-'))
const read = path => readFileSync(path, 'utf8')

function testProject() {
  for (const name of ['hvigor', 'hvigorfile.ts', 'oh-package.json5', 'scripts/build.sh', 'AppScope', 'entry/src',
    'entry/build-profile.json5', 'entry/oh-package.json5', 'entry/hvigorfile.ts']) {
    cpSync(join(root, name), join(folder, name), { recursive: true })
  }
  const config = JSON.parse(read(join(root, 'build-profile.json5')))
  config.app.signingConfigs = []
  for (const item of config.app.products) delete item.signingConfig
  writeFileSync(join(folder, 'build-profile.json5'), JSON.stringify(config))
  return folder
}

async function frame(base, vp, height, file) {
  assert.ok(vp >= 280 && height >= 280 && vp <= 2000 && height <= 2000)
  const w = String(vp * 2)
  const h = String(height * 2)
  const id = 'vital_' + process.pid + '_' + vp
  const port = 43000 + process.pid % 2000
  const pipe = createServer(connection => {
    connection.on('error', () => {})
    connection.resume()
  })
  const logPath = join(folder, 'preview-' + vp + '.log')
  const log = openSync(logPath, 'w')
  await new Promise((resolve, reject) => {
    pipe.once('error', reject)
    pipe.listen('/tmp/' + id + '_commandPipe', resolve)
  })
  const args = ['-refresh', 'full', '-j', join(base, 'loader_out/default/ets'), '-device', vp >= 1000 ? 'tablet' : 'phone',
    '-shape', 'rect', '-sd', '320', '-or', w, h, '-cr', w, h, '-n', 'entry', '-av', 'ACE_2_0',
    '-url', 'pages/Index', '-pages', 'main_pages', '-arp', join(base, 'res/default'), '-pm', 'Stage',
    '-hsp', join(ide, 'sdk/default/hms/previewer'), '-ljPath', join(base, 'loader/default/loader.json'),
    '-l', 'zh_CN', '-cm', process.env.DARK === '1' ? 'dark' : 'light', '-o', vp > height ? 'landscape' : 'portrait',
    '-sm', 'dynamic', '-s', id, '-lws', String(port)]
  if (vp >= 600 && vp < 1000) args.push('-foldable', 'true', '-foldStatus', 'unfold', '-fr', '720', h)
  const engine = spawn(binary, args, { cwd: dirname(binary), stdio: ['ignore', log, log] })
  let image
  let socket
  let done = false
  const connect = () => {
    if (done) return
    socket = new WebSocket('ws://127.0.0.1:' + port + '/')
    socket.binaryType = 'arraybuffer'
    socket.onerror = () => setTimeout(connect, 150)
    socket.onmessage = ({ data }) => {
      const bytes = Buffer.from(data)
      const start = bytes.indexOf(Buffer.from([255, 216, 255]))
      const end = bytes.lastIndexOf(Buffer.from([255, 217]))
      if (start !== -1 && end > start) image = bytes.subarray(start, end + 2)
    }
  }
  try {
    setTimeout(connect, 150)
    // Previewer startup depends on SDK caches and machine load. Wait for a real
    // image before timing ArkUI transitions, including the initial render.
    const deadline = Date.now() + 30000
    while (!image && engine.exitCode === null && Date.now() < deadline) {
      await new Promise(resolve => setTimeout(resolve, 50))
    }
    if (!image) throw new Error('No frame received. See ' + folder)
    const steps = flows.get(screen)
    if (steps) {
      if (screen === 'resize') assert.equal(vp, 840)
      let last
      for (const step of steps) {
        if (screen !== 'resize') {
          // Startup may send an empty frame before ArkUI mounts. Only capture a
          // screen after the isolated view confirms the route or edited values.
          const marker = 'VITAL_SAMPLE:' + step
          const until = Date.now() + 12500
          while (!readFileSync(logPath).includes(marker)) {
            if (Date.now() >= until || engine.exitCode !== null) {
              throw new Error('Missing state ' + step + ' in ' + logPath)
            }
            await new Promise(resolve => setTimeout(resolve, 160))
          }
          await new Promise(resolve => setTimeout(resolve, 180))
        } else {
          await new Promise(resolve => setTimeout(resolve, step === steps[0] ? 1250 : 2500))
        }
        if (!image || image.equals(last ?? Buffer.alloc(0))) throw new Error('Missing frame ' + step + ' in ' + folder)
        const dest = file.replace(/\.jpg$/, '-' + step + '.jpg')
        writeFileSync(dest, image)
        console.log('Saved', dest)
        last = image
      }
      if (steps === policySteps) {
        const log = read(logPath)
        for (const edge of ['top', 'bottom']) {
          assert.ok(log.includes('VITAL_EDGE:' + edge), 'Missing ' + edge + ' bounce in ' + logPath)
        }
        console.log('Verified top and bottom bounce', vp, height)
      }
    } else {
      await new Promise(resolve => setTimeout(resolve, ['conflict', 'autosave'].includes(screen) ? 3650 : 2150))
      writeFileSync(file, image)
      console.log('Saved', file, vp, height)
    }
    if (screen === 'todayThreads') {
      const heights = new Map()
      for (const [, id, height] of read(logPath).matchAll(/VITAL_CARD:(\w+):([\d.]+)/g)) heights.set(id, Number(height))
      console.log('Thread card heights (vp)', Object.fromEntries(heights))
      assert.equal(heights.size, 3, 'Expected all three thread cards')
      assert.ok(heights.get('book') > 96, 'The multi-line card must grow beyond the minimum height')
      assert.equal(new Set(heights.values()).size, 1, 'Thread cards have different heights')
    }
    // A component can occupy space without rendering or receiving input.
    const lost = read(logPath).match(/View [^\r\n]+ is already in process of destruction/)
    if (lost) throw new Error(lost[0] + ' in ' + logPath)
  } finally {
    done = true
    socket?.close()
    engine.kill()
    pipe.close()
    closeSync(log)
  }
}

const app = screen === 'app' ? root : testProject()
if (screen !== 'app') {
  const { seed } = await import('../tests/preview-data.mjs')
  seed(app, screen, textScale)
  execFileSync('bash', ['scripts/build.sh'], { cwd: app, env: { ...process.env, BUILD_MODE: 'debug' } })
}
const specs = sizes.length ? sizes : [screen === 'resize' ? '840x780' : '360x780']
for (const spec of specs) {
  const [vp, height] = spec.split('x').map(Number)
  const file = specs.length > 1 ? output.replace(/\.jpg$/, '-' + spec + '.jpg') : output
  await frame(join(app, 'entry/build/default/intermediates'), vp, height, resolve(file))
}
// Only removes the private, newly generated fixture project.
rmSync(folder, { recursive: true, force: true })
