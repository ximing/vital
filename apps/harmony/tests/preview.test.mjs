import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { seed } from './preview-data.mjs'

const production = new URL('../entry/src/main/ets/', import.meta.url)

// Exercise the same fixture generator as DevEco on a disposable source tree.
// It patches ArkTS at known seams. A renamed method must not silently leave the
// real session initialization or an unmocked request in a preview.
function fixture(scene) {
  const root = mkdtempSync(join(tmpdir(), 'vital-ui-test-'))
  try {
    const ets = join(root, 'entry/src/main/ets')
    cpSync(production, ets, { recursive: true })
    seed(root, scene)
    const read = path => readFileSync(join(ets, path), 'utf8')
    const page = read('pages/Index.ets')
    const entry = page.slice(page.indexOf('aboutToAppear()'), page.indexOf('private consent()'))
    assert.match(entry, /api\.user = JSON\.parse\(/)
    assert.doesNotMatch(entry, /device\.init\(|this\.restore\(/)
    assert.match(read('core/Api.ets'), /async request\([\s\S]+?return fixtures\[path\.split/)
    return { entry, controls: read('design/Controls.ets'), login: read('features/Login.ets') }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test('entry previews open the requested screen without a device account', () => {
  for (const screen of ['privacy', 'login', 'signup', 'welcome']) {
    const { entry, login } = fixture(screen)
    assert.ok(entry.includes("this.state = '" + (screen === 'signup' ? 'login' : screen) + "'"), screen)
    assert.equal(login.includes('signup: boolean = true'), screen === 'signup')
    assert.doesNotMatch(entry, /sendEventByKey|this\.quick\(/)
  }
})

test('the sheet preview keeps the fold gap and simulated taps out of production', () => {
  const gap = /new FoldGap\(354, 12, 720\)/
  assert.doesNotMatch(fixture('quick').entry, gap)
  const folded = fixture('quickFold')
  assert.match(folded.entry, gap)
  assert.match(folded.entry, /this\.quickText = .+; this\.quick\(\)/)
  const nav = fixture('navigation')
  const taps = Array.from(nav.entry.matchAll(/sendEventByKey\('([^']+)'/g), match => match[1])
  assert.deepEqual(taps, ['tab-inbox', 'quick-add', 'preview-action-详细编辑', 'preview-segment-进行中', 'preview-segment-紧急'])
  assert.doesNotMatch(nav.entry, /submitQuick\(/)
  assert.match(nav.controls, /preview-segment-/)
  for (const path of ['pages/Index.ets', 'design/Controls.ets', 'design/Navigation.ets']) {
    const view = readFileSync(new URL(path, production), 'utf8')
    assert.doesNotMatch(view, /sendEventByKey|preview-action-|preview-segment-|周日去取胶卷/, path)
  }
})
