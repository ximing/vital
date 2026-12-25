// Run through the real Fastify app against a disposable, migrated PostgreSQL instance.
// This creates a test user. No production account, HTTP listener or live push service is used.
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { Session, parseResponse } from '../entry/src/main/ets/core/Session.ts'
import { rows, obj, str, num } from '../entry/src/main/ets/core/Json.ts'
import { atZone, shiftDay, listPath, calendarPath, quickCreate, todayIn } from '../entry/src/main/ets/features/tasks/Model.ts'
import { captureInput, reportPatch } from '../entry/src/main/ets/features/library/Model.ts'
import { HabitDraft, DayDraft } from '../entry/src/main/ets/features/personal/Models.ts'

assert.equal(process.env.NODE_ENV, 'test')
assert.match(process.env.PG_HOST ?? '', /^\/(?:private\/)?tmp\/vital-harmony-pg\.[\w-]+$/)
process.env.HARMONY_PUSH_ACCOUNT_FILE = 'unused-in-test'
const { config } = await import('../../server/src/config.ts')
assert.equal(config.PG_HOST, process.env.PG_HOST)
const { buildFastify } = await import('../../server/src/app.ts')
const { pool } = await import('../../server/src/db/index.ts')
const app = await buildFastify()
let saved = ''
let calls = 0
const store = {
  read: () => saved,
  write: (value: string) => { saved = value },
  clear: () => { saved = '' }
}
const client = new Session(async (method, path, token, body) => {
  calls++
  const headers: Record<string, string> = {}
  if (token) headers.authorization = 'Bearer ' + token
  const response = await app.inject({
    method: method as 'GET' | 'POST' | 'PATCH' | 'DELETE' | 'PUT',
    url: '/api/v1' + path, headers, ...(body ? { payload: body } : {})
  })
  try {
    return parseResponse(response.statusCode, response.body)
  } catch (e) {
    if (response.statusCode !== 409) console.error(method, path.split('?')[0], response.statusCode)
    throw e
  }
}, store)

try {
  const uid = randomUUID()
  const email = 'harmony-' + uid + '@example.test'
  const password = randomUUID()
  await client.authenticate(email, password, '折叠屏验证')
  const user = str(client.user, 'id')
  assert.ok(user && saved)
  await client.logout()
  await client.authenticate(email, password, null)
  assert.ok(await client.restore())
  assert.equal(str(client.user, 'id'), user)
  await client.patch('/auth/onboarding', { dismissed: true })
  await client.patch('/auth/me', { displayName: '本地测试' })
  assert.equal(client.user.displayName, '本地测试')
  const zone = str(client.user, 'timezone')
  const day = todayIn(zone)
  const inbox = rows(await client.get('/lists')).find(item => item.kind === 'inbox')
  assert.ok(inbox)
  const taskInput = quickCreate('测试待办', str(inbox, 'id'), 'smart:today', zone, day, 'preset', true, [], 1, false)
  const task = await client.post('/tasks', taskInput)
  const taskPath = '/tasks/' + task.id
  assert.ok(rows(await client.get('/today'), 'tasks').some(item => item.id === task.id))
  assert.ok(rows(await client.get(listPath('smart:today'))).some(item => item.id === task.id))
  await client.patch(taskPath, { title: '调整任务' })
  const done = await client.post(taskPath + '/complete', {})
  await client.post(taskPath + '/uncomplete', { completionId: obj(done, 'undo').completionId })
  assert.equal((await client.get(taskPath)).status, 'todo')
  await client.get(calendarPath([day, shiftDay(day, 1)], zone))

  const span = { windowStart: atZone(day, zone), windowEnd: atZone(shiftDay(day, 8), zone) }
  const event = { title: '平板日程', start: atZone(day + 'T10:30', zone), allDay: false, key: 'harmony:' + uid + ':2:5' }
  const snapshot = { source: 'harmony', installationId: uid, ...span, events: [event] }
  assert.equal((await client.post('/tasks/device-calendar', snapshot)).created, 1)
  assert.equal((await client.post('/tasks/device-calendar', { ...snapshot, installationId: randomUUID(), events: [] })).removed, 0)
  assert.equal((await client.post('/tasks/device-calendar', { source: 'android', ...span, events: [] })).removed, 0)
  assert.equal((await client.post('/tasks/device-calendar', { ...snapshot, events: [] })).removed, 1)
  const article = await client.post('/inbox', captureInput('原生阅读', '', '## 记录\n内容', {}))
  const articlePath = '/inbox/' + article.id
  assert.ok((await client.get(articlePath)).contentJson)
  assert.ok(obj(await client.post(articlePath + '/convert', {}), 'task').id)
  await client.get('/reports/overview?type=weekly')
  const report = await client.get('/reports/current?type=daily')
  const edit = reportPatch(report, '每日复盘', '完成任务')
  assert.ok(edit)
  const updated = await client.patch('/reports/' + report.id, edit)
  assert.ok(num(updated, 'revision') > num(report, 'revision'))
  await assert.rejects(client.patch('/reports/' + report.id, edit), { status: 409, code: 'REPORT_REVISION_CONFLICT' })
  await client.post('/search', { q: '任务', limit: 20 })
  const habit = new HabitDraft()
  habit.name = '阅读'
  const created = await client.post('/habits', habit.payload())
  await client.post('/habits/' + created.id + '/tick')
  const date = new DayDraft()
  date.name = '测试日'
  date.date = day
  await client.post('/days', date.payload())
  await client.post('/energy-logs', { energy: 4, mood: null, note: '进展顺利' })
  const thread = await client.post('/outcomes', { name: '鸿蒙验证' })
  await client.get('/outcomes/' + thread.id + '/detail')
  await client.get('/agent/memory')
  await client.get('/agent/schedule')
  await client.get('/notification-channels')
  await client.get('/sync/changes?since=' + encodeURIComponent(span.windowStart))
  const native = await client.post('/push-devices', { provider: 'harmony', token: uid })
  const android = await client.post('/push-devices', { provider: 'huawei', token: uid })
  assert.notEqual(native.id, android.id)
  assert.equal((await client.post('/push-devices', { provider: 'harmony', token: uid })).id, native.id)
  await client.logout()
  assert.equal(saved, '')
  console.log('HarmonyOS → Vital Fastify → PostgreSQL OK, ' + calls + ' requests')
} finally {
  await app.close()
  await pool.end()
}
