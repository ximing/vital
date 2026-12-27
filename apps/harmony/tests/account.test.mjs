import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { CalendarStatus, confirmWebLogin, leaveWelcome } from '../entry/src/main/ets/features/AccountFlow.ts'
import { ApiError } from '../entry/src/main/ets/core/Session.ts'

test('finishing the welcome slides enters Today without dismissing the checklist', async () => {
  const steps = []
  const dismiss = async () => { steps.push('dismiss') }
  const enter = () => steps.push('today')
  await leaveWelcome(false, dismiss, enter)
  assert.deepEqual(steps, ['today'])
  await leaveWelcome(true, dismiss, enter)
  assert.deepEqual(steps, ['today', 'dismiss', 'today'])
  await leaveWelcome(true, async () => { throw new Error('offline') }, enter)
  assert.equal(steps.filter(step => step === 'today').length, 3)
})

function loginFixture(replies, answers) {
  const steps = []
  async function send(path) {
    assert.match(path, /^\/auth\/qr\/(scan|confirm|cancel)$/)
    steps.push(path.split('/').at(-1))
    const reply = replies.shift()
    if (reply instanceof Error) throw reply
    return reply
  }
  async function ask(prompt) {
    steps.push('ask-' + prompt)
    assert.ok(answers.length > 0, 'unexpected login dialog')
    return answers.shift()
  }
  return { steps, send, ask }
}

test('network failure during confirmation retries the current ticket only after a new confirmation', async () => {
  const { steps, send, ask } = loginFixture(['scanned', new ApiError(0, 'NETWORK_ERROR', ''), 'confirmed'], [true, true])
  assert.equal(await confirmWebLogin(send, ask, () => true), '已确认网页登录')
  assert.deepEqual(steps, ['scan', 'ask-authorize', 'confirm', 'ask-confirm', 'confirm'])
})

test('a scan retry cannot bypass the authorization dialog or confirm a cancelled login', async () => {
  const { steps, send, ask } = loginFixture([new ApiError(503, 'BUSY', ''), 'scanned', 'cancelled'], [true, false])
  assert.equal(await confirmWebLogin(send, ask, () => true), '已取消登录')
  assert.deepEqual(steps, ['scan', 'ask-scan', 'scan', 'ask-authorize', 'cancel'])
})

test('an expired ticket or an ambiguous cancellation never looks successful', async () => {
  const expired = new ApiError(400, 'QR_LOGIN_INVALID', '')
  const first = loginFixture(['scanned', expired], [true])
  await assert.rejects(confirmWebLogin(first.send, first.ask, () => true), /已失效/)
  assert.deepEqual(first.steps, ['scan', 'ask-authorize', 'confirm'])
  const second = loginFixture(['scanned', new Error('timeout'), expired], [true, false])
  await assert.rejects(confirmWebLogin(second.send, second.ask, () => true), /网页登录状态/)
  assert.deepEqual(second.steps, ['scan', 'ask-authorize', 'confirm', 'ask-confirm', 'cancel'])
})

test('leaving or switching accounts during a login dialog invalidates the pending decision', async () => {
  let active = true
  const { steps, send } = loginFixture(['scanned'], [])
  const ask = async () => { active = false; return true }
  assert.equal(await confirmWebLogin(send, ask, () => active), '')
  assert.deepEqual(steps, ['scan'])
})

test('calendar state distinguishes denial, revoked permission, an unrequested opt-in and a running sync', () => {
  const state = (...args) => {
    const { active, blocked, paused } = new CalendarStatus(...args)
    return { active, blocked, paused }
  }
  assert.deepEqual(state(false, false), { active: false, blocked: false, paused: false })
  assert.deepEqual(state(false, true), { active: false, blocked: false, paused: false })
  assert.deepEqual(state(false, false, true), { active: false, blocked: true, paused: false })
  assert.deepEqual(state(true, false), { active: false, blocked: true, paused: true })
  assert.deepEqual(state(true, true), { active: true, blocked: false, paused: false })
})

test('Account screen uses square crop avatar upload with progress, bindSheet QR login card and vToast feedback', () => {
  const view = readFileSync(new URL('../entry/src/main/ets/features/Account.ets', import.meta.url), 'utf8')
  assert.match(view, /import\s+\{\s*vToast\s*\}\s+from\s+'\.\.\/design\/Feedback'/)
  assert.match(view, /api\.pickImage\(\{[\s\S]*?square:\s*true,[\s\S]*?onProgress:/)
  assert.match(view, /正在上传头像/)
  assert.match(view, /vToast\.success\('头像已更新'\)/)
  assert.match(view, /scanBarcode\.startScanForResult\(/)
  assert.match(view, /confirmWebLogin\(/)
  assert.match(view, /\.bindSheet\(\$\$this\.scanSheetOpen,\s*this\.scanConfirmSheet\(\),\s*\{[\s\S]*?detents:\s*\[SheetSize\.FIT_CONTENT\]/)
  assert.match(view, /vToast\.success\('昵称已保存'\)/)
  assert.match(view, /vToast\.error\(/)
})
