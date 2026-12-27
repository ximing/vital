import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import {
  buildHoverState,
  emptyHover,
  mergeSharedDrafts,
  parseContinuePayload,
  parseIntentAction,
  parseSharedRecord,
  parseShortcutAction
} from '../entry/src/main/ets/core/NativeBridge.ts'

const root = new URL('../entry/src/main/', import.meta.url)
const readMain = path => readFileSync(new URL(path, root), 'utf8')
const readHarmony = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')

test('parseShortcutAction maps known shortcut keys and rejects unknown inputs', () => {
  assert.deepEqual(parseShortcutAction('quick'), { kind: 'quick' })
  assert.deepEqual(parseShortcutAction('capture'), { kind: 'capture' })
  assert.deepEqual(parseShortcutAction('report'), { kind: 'report' })
  assert.deepEqual(parseShortcutAction('energy'), { kind: 'energy' })
  assert.deepEqual(parseShortcutAction('  TODAY '), { kind: 'today' })
  assert.deepEqual(parseShortcutAction('habits'), { kind: 'habits' })
  assert.deepEqual(parseShortcutAction('search'), { kind: 'search' })
  assert.equal(parseShortcutAction(''), null)
  assert.equal(parseShortcutAction('settings'), null)
  assert.equal(parseShortcutAction('__proto__'), null)
})

test('parseIntentAction resolves all five Insight Intents and ignores unknown intents', () => {
  assert.deepEqual(parseIntentAction('CreateTask'), { kind: 'quick' })
  assert.deepEqual(parseIntentAction('CreateTask', { title: '  准备周会材料  ' }), {
    kind: 'quick',
    title: '准备周会材料'
  })
  const longTitle = 'A'.repeat(260)
  assert.equal(parseIntentAction('CreateTask', { taskTitle: longTitle })?.title?.length, 200)
  assert.deepEqual(parseIntentAction('ViewToday'), { kind: 'today' })
  assert.deepEqual(parseIntentAction('OpenReport'), { kind: 'report' })
  assert.deepEqual(parseIntentAction('LogEnergy'), { kind: 'energy' })
  assert.deepEqual(parseIntentAction('CheckinHabit'), { kind: 'habits' })
  assert.equal(parseIntentAction('DeleteEverything'), null)
  assert.equal(parseIntentAction(''), null)
})

test('parseSharedRecord extracts safe HTTP/HTTPS links and text while filtering unsafe schemes and oversized data', () => {
  assert.deepEqual(
    parseSharedRecord('general.hyperlink', 'https://vital.aimo.plus/posts/42', 'Vital 指南', '简介内容'),
    { url: 'https://vital.aimo.plus/posts/42', text: '简介内容', title: 'Vital 指南' }
  )
  assert.deepEqual(
    parseSharedRecord('general.url', 'http://example.com/a?x=1', '示例'),
    { url: 'http://example.com/a?x=1', text: '', title: '示例' }
  )
  assert.deepEqual(
    parseSharedRecord('general.plain-text', '推荐阅读 https://example.com/post。很有启发', '摘录'),
    { url: 'https://example.com/post', text: '推荐阅读 https://example.com/post。很有启发', title: '摘录' }
  )
  assert.deepEqual(
    parseSharedRecord('general.text', '纯文本灵感收集'),
    { url: '', text: '纯文本灵感收集', title: '' }
  )

  // Reject unsafe protocols, binary UTDs, and oversized URLs.
  assert.equal(parseSharedRecord('general.hyperlink', 'javascript:alert(1)', 'XSS'), null)
  assert.equal(parseSharedRecord('general.url', 'file:///etc/passwd', 'Local'), null)
  assert.equal(parseSharedRecord('general.plain-text', 'data:text/html,<script>alert(1)</script>'), null)
  assert.equal(parseSharedRecord('general.hyperlink', 'ftp://files.example.com/a.zip'), null)
  assert.equal(parseSharedRecord('general.png', 'https://example.com/a.png'), null)
  assert.equal(parseSharedRecord('general.hyperlink', 'https://example.com/' + 'a'.repeat(2100)), null)

  // Truncate oversized plain text and title safely.
  const longText = parseSharedRecord('general.plain-text', '文'.repeat(12000), '标'.repeat(300))
  assert.ok(longText)
  assert.equal(longText.text.length, 10000)
  assert.equal(longText.title.length, 200)
})

test('mergeSharedDrafts combines records cleanly and deduplicates repeated text', () => {
  const merged = mergeSharedDrafts([
    null,
    { url: 'https://example.com/doc', text: '第一段', title: '标题 A' },
    { url: 'https://second.example.com', text: '第一段', title: '标题 B' },
    { url: '', text: '第二段', title: '' }
  ])
  assert.deepEqual(merged, {
    url: 'https://example.com/doc',
    text: '第一段\n第二段',
    title: '标题 A'
  })
  assert.equal(mergeSharedDrafts([null, { url: '', text: '   ', title: '仅标题' }]), null)
})

test('parseContinuePayload validates JSON object payloads within the 16KB UTF-8 limit', () => {
  const validObj = { version: 1, tab: 'today', stack: [{ route: 'today', id: '' }] }
  const serialized = JSON.stringify(validObj)
  assert.equal(parseContinuePayload(serialized), serialized)
  assert.equal(parseContinuePayload(validObj), serialized)

  assert.equal(parseContinuePayload(undefined), '')
  assert.equal(parseContinuePayload(''), '')
  assert.equal(parseContinuePayload('not-json'), '')
  assert.equal(parseContinuePayload('[1,2,3]'), '')
  assert.equal(parseContinuePayload('"plain string"'), '')
  assert.equal(parseContinuePayload(42), '')
  assert.equal(parseContinuePayload(JSON.stringify({ blob: 'a'.repeat(16400) })), '')
  // Multi-byte UTF-8 characters (3 bytes each) exceeding 16KB byte limit even if char length < 16384.
  assert.equal(parseContinuePayload(JSON.stringify({ blob: '中'.repeat(6000) })), '')
})

test('buildHoverState activates only for HALF_FOLDED with horizontal crease and >= 160vp on both halves', () => {
  assert.deepEqual(emptyHover(), { active: false, topHeight: 0, creaseHeight: 0, bottomHeight: 0 })
  assert.deepEqual(buildHoverState(3, 320, 24, 720, true), {
    active: true,
    topHeight: 320,
    creaseHeight: 24,
    bottomHeight: 376
  })
  // Exact boundary 160vp top and bottom.
  assert.deepEqual(buildHoverState(3, 160, 20, 340, true), {
    active: true,
    topHeight: 160,
    creaseHeight: 20,
    bottomHeight: 160
  })
  // Not half folded.
  assert.deepEqual(buildHoverState(1, 320, 24, 720, true), emptyHover())
  assert.deepEqual(buildHoverState(2, 320, 24, 720, true), emptyHover())
  // Vertical crease.
  assert.deepEqual(buildHoverState(3, 320, 24, 720, false), emptyHover())
  // Insufficient pane height.
  assert.deepEqual(buildHoverState(3, 159, 24, 720, true), emptyHover())
  assert.deepEqual(buildHoverState(3, 320, 24, 503, true), emptyHover())
  // Invalid numbers.
  assert.deepEqual(buildHoverState(3, NaN, 24, 720, true), emptyHover())
  assert.deepEqual(buildHoverState(3, -10, 24, 720, true), emptyHover())
})

test('module.json5, shortcuts_config.json, insight_intent.json and string.json satisfy HarmonyOS contracts', () => {
  const mod = JSON.parse(readMain('module.json5')).module
  const entry = mod.abilities.find(a => a.name === 'EntryAbility')
  assert.ok(entry)
  assert.equal(entry.continuable, true)
  assert.ok(entry.metadata.some(m => m.name === 'ohos.ability.shortcuts' && m.resource === '$profile:shortcuts_config'))

  // Preserve original 4 skills and add 5th share skill.
  assert.equal(entry.skills.length, 5)
  assert.ok(!entry.skills.find(s => s.actions.includes('ohos.want.action.home')).uris?.length)
  const emptyActionSkill = entry.skills.find(s => s.actions.includes(''))
  assert.deepEqual(emptyActionSkill.uris.map(u => u.host).sort(), ['day', 'task', 'today'])

  const shareSkill = entry.skills.find(s => s.actions.includes('ohos.want.action.sendData'))
  assert.ok(shareSkill)
  assert.deepEqual(
    shareSkill.uris.map(u => u.utd).sort(),
    ['general.hyperlink', 'general.plain-text', 'general.text', 'general.url']
  )
  for (const uri of shareSkill.uris) {
    assert.equal(uri.maxFileSupported, 1)
    assert.ok(typeof uri.scheme === 'string' && uri.scheme.length > 0)
  }

  // Permissions whitelist matches check-hap.mjs.
  const perms = mod.requestPermissions.map(p => p.name).sort()
  assert.deepEqual(perms, [
    'ohos.permission.APPROXIMATELY_LOCATION',
    'ohos.permission.INTERNET',
    'ohos.permission.KEEP_BACKGROUND_RUNNING',
    'ohos.permission.READ_WHOLE_CALENDAR'
  ])
  const checkHapSrc = readHarmony('scripts/check-hap.mjs')
  assert.match(checkHapSrc, /ohos\.permission\.KEEP_BACKGROUND_RUNNING/)

  // Desktop shortcuts config.
  const strings = new Set(JSON.parse(readMain('resources/base/element/string.json')).string.map(s => s.name))
  const shortcuts = JSON.parse(readMain('resources/base/profile/shortcuts_config.json')).shortcuts
  assert.deepEqual(
    shortcuts.map(s => s.shortcutId),
    ['vital_quick_task', 'vital_capture', 'vital_daily_report', 'vital_energy']
  )
  const expectedKeys = ['quick', 'capture', 'report', 'energy']
  shortcuts.forEach((item, index) => {
    assert.equal(item.icon, '$media:logo')
    assert.ok(strings.has(item.label.replace('$string:', '')), item.label)
    assert.equal(item.wants.length, 1)
    assert.equal(item.wants[0].bundleName, 'plus.aimo.vitalos')
    assert.equal(item.wants[0].moduleName, 'entry')
    assert.equal(item.wants[0].abilityName, 'EntryAbility')
    assert.equal(item.wants[0].parameters.shortCutKey, expectedKeys[index])
  })

  // Insight intents config.
  const intents = JSON.parse(readMain('resources/base/profile/insight_intent.json')).insightIntents
  assert.deepEqual(
    intents.map(i => i.intentName),
    ['CreateTask', 'ViewToday', 'OpenReport', 'LogEnergy', 'CheckinHabit']
  )
  for (const item of intents) {
    assert.equal(item.domain, 'ProductivityDomain')
    assert.equal(item.srcEntry, './ets/insightintents/VitalIntentExecutor.ets')
    assert.deepEqual(item.uiAbility, { ability: 'EntryAbility', executeMode: ['foreground'] })
    assert.equal(item.form, undefined)
  }
})

test('VitalIntentExecutor and EntryAbility enforce ArkTS, privacy, continuation, share and hover contracts', () => {
  const executor = readMain('ets/insightintents/VitalIntentExecutor.ets')
  assert.match(executor, /extends InsightIntentExecutor/)
  assert.match(executor, /onExecuteInUIAbilityForegroundMode\(/)
  assert.match(executor, /parseIntentAction\(intentName, params\)/)
  assert.match(executor, /AppStorage\.setOrCreate\('vital\.nativeAction'/)
  assert.match(executor, /windowStage\.loadContent\('pages\/Index'\)/)

  const ability = readMain('ets/entryability/EntryAbility.ets')
  assert.match(ability, /onCreate\(want: Want\): void/)
  assert.match(ability, /from '@kit\.ShareKit'/)
  assert.match(ability, /systemShare\.getSharedData\(want\)/)
  assert.match(ability, /want\.action === 'ohos\.want\.action\.sendData'/)
  assert.match(ability, /AppStorage\.setOrCreate\('vital\.sharedDraft'/)
  assert.match(ability, /AppStorage\.setOrCreate\('vital\.nativeAction'/)
  assert.match(ability, /want\.parameters\?\.\['shortCutKey'\]/)
  assert.match(ability, /onContinue\(wantParam: Record<string, Object>\): AbilityConstant\.OnContinueResult/)
  assert.match(ability, /wantParam\['vital_continue'\] = payload/)
  assert.match(ability, /AbilityConstant\.OnContinueResult\.AGREE/)
  assert.match(ability, /AbilityConstant\.OnContinueResult\.REJECT/)
  assert.match(ability, /want\.parameters\?\.\['vital_continue'\]/)
  assert.match(ability, /display\.on\('foldStatusChange', this\.foldChanged\)/)
  assert.match(ability, /display\.off\('foldStatusChange', this\.foldChanged\)/)
  assert.match(ability, /buildHoverState\(/)
  assert.match(ability, /AppStorage\.setOrCreate\('vital\.hover', hover\)/)

  const bridge = readMain('ets/core/NativeBridge.ts')
  assert.doesNotMatch(bridge, /@kit\./)
  assert.doesNotMatch(bridge, /\.(?:call|apply)\(/)
  assert.doesNotMatch(ability, /\.(?:call|apply)\(/)
})
