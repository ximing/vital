import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import test from 'node:test'
import { PRIVACY_SECTIONS, PRIVACY_URL, PRIVACY_VERSION, SUPPORT_EMAIL, contactUri } from '../entry/src/main/ets/core/Privacy.ts'

const source = path => readFileSync(new URL(path, import.meta.url), 'utf8')

test('public HTML and offline policy are identical and readable without scripts, login or third-party assets', () => {
  execFileSync(process.execPath, ['--experimental-strip-types', fileURLToPath(new URL('../scripts/privacy-page.mjs', import.meta.url)), '--check'])
  const page = source('../../web/public/harmony-privacy.html')
  assert.ok(page.includes(PRIVACY_VERSION))
  assert.ok(page.includes('href="' + PRIVACY_URL + '"'))
  assert.equal(new URL(PRIVACY_URL).pathname, '/harmony-privacy.html')
  assert.doesNotMatch(page, /<(script|iframe|img|form|object)\b|http-equiv\s*=/i)
  const plain = page.replaceAll(/<[^>]*>/g, '')
  for (const {title, text} of PRIVACY_SECTIONS) {
    assert.ok(plain.includes(title) && plain.includes(text), title)
  }
  for (const keyword of ['全部日历', '八天', '推送令牌', 'Open-Meteo', '大致位置', '检索', '统一账号服务', '注销账号', '15 个工作日', '撤回同意', SUPPORT_EMAIL]) {
    assert.ok(plain.includes(keyword), keyword)
  }
})

test('a cancellation request is a draft to the public contact, without private user data or automatic submission', () => {
  for (const deletion of [true, false]) {
    const url = new URL(contactUri(deletion))
    assert.equal(url.protocol, 'mailto:')
    assert.equal(url.pathname, SUPPORT_EMAIL)
    assert.deepEqual([...url.searchParams], [['subject', deletion ? '注销 Vital 账号' : 'Vital 使用反馈']])
  }
})

test('first use gates session restore, foreground checks and device services on the current policy version', () => {
  const page = source('../entry/src/main/ets/pages/Index.ets')
  const device = source('../entry/src/main/ets/core/Device.ets')
  const ability = source('../entry/src/main/ets/entryability/EntryAbility.ets')
  assert.match(page, /if \(!device\.privacyAccepted\(\)\) \{\s+this\.state = 'privacy'\s+return\s+\}\s+this\.restore\(\)/)
  assert.match(page, /if \(!device\.privacyAccepted\(\)\) return\s+const context[^\n]+\n[^\n]*checkUpdates/)
  assert.match(device, /getSync\('privacy\.version', ''\) === PRIVACY_VERSION/)
  assert.match(device, /this\.remember\('privacy\.version', PRIVACY_VERSION\)/)
  assert.match(device, /!api\.hello\(\) \|\| !this\.privacyAccepted\(\)/)
  assert.doesNotMatch(ability.split('onCreate(want: Want)')[1].split('onDestroy()')[0], /pushService\.(?:on|getToken)/)
})
