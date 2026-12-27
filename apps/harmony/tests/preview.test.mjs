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
function fixture(scene, textScale = 1) {
  const root = mkdtempSync(join(tmpdir(), 'vital-ui-test-'))
  try {
    const ets = join(root, 'entry/src/main/ets')
    cpSync(production, ets, { recursive: true })
    seed(root, scene, textScale)
    const read = path => readFileSync(join(ets, path), 'utf8')
    const page = read('pages/Index.ets')
    const entry = page.slice(page.indexOf('aboutToAppear()'), page.indexOf('private consent()'))
    assert.match(entry, /api\.user = JSON\.parse\(/)
    assert.doesNotMatch(entry, /device\.init\(|this\.restore\(/)
    assert.match(read('core/Api.ets'), /async request\([\s\S]+?return fixtures\[path\.split/)
    return { entry, privacy: read('features/Privacy.ets'), controls: read('design/Controls.ets'), login: read('features/Login.ets'),
      tokens: read('design/Tokens.ts'), taskControls: read('features/tasks/Controls.ets'),
      today: read('features/tasks/Today.ets'), editor: read('features/tasks/Editor.ets') }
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
  const scenario = nav.entry + nav.editor
  const checks = Array.from(scenario.matchAll(/VITAL_SAMPLE:(\w+)/g), match => match[1])
  assert.deepEqual(checks, ['today', 'inbox', 'quick', 'edit', 'selection'])
  const taps = Array.from(scenario.matchAll(/sendEventByKey\('([^']+)'/g), match => match[1])
  assert.deepEqual(taps, ['tab-inbox', 'quick-add', 'preview-action-详细编辑', 'preview-segment-进行中', 'preview-segment-紧急'])
  assert.doesNotMatch(nav.entry, /submitQuick\(/)
  assert.match(nav.controls, /preview-segment-/)
  for (const path of ['pages/Index.ets', 'design/Controls.ets', 'design/Navigation.ets', 'features/tasks/Editor.ets']) {
    const view = readFileSync(new URL(path, production), 'utf8')
    assert.doesNotMatch(view, /sendEventByKey|preview-action-|preview-segment-|周日去取胶卷|VITAL_SAMPLE:/, path)
  }
})

test('task previews tap a mounted row, check the visible editor and tap back', () => {
  for (const [scene, tab] of [['taskDetail', 'todos'], ['todayDetail', 'today']]) {
    const { entry, editor, taskControls } = fixture(scene)
    assert.ok(entry.includes("this.display([new Page('" + tab + "', '', 1)])"))
    assert.deepEqual(Array.from(entry.matchAll(/sendEventByKey\('([^']+)'/g), match => match[1]),
      ['preview-task-sample-0', 'preview-task-back'])
    assert.match(taskControls, /preview-task-[^\n]*onClick\(\(\) => this\.open/)
    assert.match(editor, /preview-task-back[\s\S]*onVisibleAreaChange[\s\S]*sample-0[\s\S]*VITAL_SAMPLE:detail/)
  }
})

test('the large-type preview scales text and line heights while leaving all vp sizes unchanged', () => {
  const base = fixture('today')
  const scaled = fixture('today', 1.3)
  assert.equal(base.tokens, readFileSync(new URL('design/Tokens.ts', production), 'utf8'))
  assert.match(scaled.tokens, /body: number = 19\.5/)
  assert.ok(scaled.today.includes("lineHeight('27.3fp')"))
  const omitText = text => text.replace(/export class VType \{[^}]+\}/, '')
  assert.equal(omitText(scaled.tokens), omitText(base.tokens))
  assert.throws(() => fixture('today', 99), /VITAL_TEXT_SCALE/)
})

test('the reader preview taps real controls without consenting, sending mail or persisting a session', () => {
  for (const screen of ['policy', 'policyFold']) {
    const { entry, privacy } = fixture(screen)
    assert.match(entry, /this\.state = 'privacy'/)
    assert.equal(entry.includes('new FoldGap(354, 12, 720)'), screen === 'policyFold')
    const taps = Array.from(privacy.matchAll(/sendEventByKey\('([^']+)'/g), match => match[1]).sort()
    assert.deepEqual(taps, ['preview-policy-close', 'preview-policy-open'])
    assert.match(privacy, /VITAL_EDGE:top/)
    assert.match(privacy, /VITAL_EDGE:bottom/)
    assert.match(privacy, /VITAL_SAMPLE:closed/)
    assert.doesNotMatch(entry, /acceptPrivacy|\.accept\(|\.compose\(|\.consent\(/)
  }
  const support = fixture('support')
  assert.match(support.entry, /this\.state = 'login'/)
  assert.deepEqual(Array.from(support.privacy.matchAll(/sendEventByKey\('([^']+)'/g), match => match[1]),
    ['preview-link-联系反馈', 'preview-close', 'preview-link-注销账号', 'preview-close'])
  const shipped = readFileSync(new URL('features/Privacy.ets', production), 'utf8')
  assert.doesNotMatch(shipped, /preview-policy-|sendEventByKey|VITAL_EDGE|VITAL_SAMPLE/)
})
