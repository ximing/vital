// Run through the real Fastify app against a disposable, migrated PostgreSQL instance.
// This creates a test user. No production account, HTTP listener or live push service is used.
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { Session, parseResponse } from '../entry/src/main/ets/core/Session.ts'
import { rows, obj, str, num } from '../entry/src/main/ets/core/Json.ts'
import { atZone, shiftDay, listPath, calendarPath, quickCreate, todayIn, TaskFields, editorBody, versionedPatch, shortcutPatch } from '../entry/src/main/ets/features/tasks/Model.ts'
import { appendToken, captureInput, previewLines, reportPatch } from '../entry/src/main/ets/features/library/Model.ts'
import { HabitDraft, DayDraft, threadCandidates } from '../entry/src/main/ets/features/personal/Models.ts'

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
  const savedTask = await client.patch(taskPath, { title: '调整任务', expectedUpdatedAt: task.updatedAt })
  await assert.rejects(client.patch(taskPath, { notes: '旧设备', expectedUpdatedAt: task.updatedAt }),
    { status: 409, code: 'TASK_VERSION_CONFLICT' })
  const form = new TaskFields(savedTask, zone)
  form.notes = '**日程**'
  form.start = day + 'T09:30'
  form.due = day + 'T10:15'
  form.allDay = false
  form.reminder = '15'
  const noted = await client.patch(taskPath, versionedPatch(savedTask, editorBody(form, savedTask)))
  assert.equal(noted.notes, '**日程**')
  assert.equal(noted.reminderOffsetMinutes, 15)
  const urgent = await client.patch(taskPath, shortcutPatch(noted, 'priority', '0', zone))
  assert.equal(urgent.priority, 0)
  const pinned = await client.patch(taskPath, shortcutPatch(urgent, 'pin', '', zone))
  assert.equal(pinned.pinned, true)
  const tomorrow = shiftDay(day, 1)
  const moved = await client.patch(taskPath, shortcutPatch(pinned, 'date', tomorrow, zone))
  assert.equal(Date.parse(str(moved, 'dueAt')), Date.parse(atZone(tomorrow + 'T10:15', zone)))
  const events = await client.get(calendarPath([day, tomorrow], zone))
  assert.ok(rows(events, 'instances').some(event => event.taskId === task.id))
  const done = await client.post(taskPath + '/complete', {})
  await client.post(taskPath + '/uncomplete', { completionId: obj(done, 'undo').completionId })
  assert.equal((await client.get(taskPath)).status, 'todo')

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
  const linked = appendToken(appendToken('## 记录\n\n完成任务', 'task', str(task, 'id')), 'inbox', str(article, 'id'))
  const edit = reportPatch(report, '每日复盘', linked)
  assert.ok(edit)
  const updated = await client.patch('/reports/' + report.id, edit)
  assert.ok(num(updated, 'revision') > num(report, 'revision'))
  await assert.rejects(client.patch('/reports/' + report.id, edit), { status: 409, code: 'REPORT_REVISION_CONFLICT' })
  const refs = await client.get('/reports/' + report.id + '/embeds')
  const content = previewLines(linked, obj(refs, 'embeds'))
  assert.equal(content.find(line => line.kind === 'task')?.text, '调整任务')
  assert.equal(content.find(line => line.kind === 'inbox')?.text, '原生阅读')
  await client.get('/reports/' + report.id + '/review')
  await client.post('/search', { q: '任务', limit: 20 })
  const habit = new HabitDraft()
  habit.name = '阅读'
  const created = await client.post('/habits', habit.payload())
  await client.post('/habits/' + created.id + '/tick')
  const checkins = rows(await client.get('/habits/checkins?from=' + day + '&to=' + day))
  const checked = checkins.find(item => item.habitId === created.id)
  assert.ok(checked && rows(checked, 'days').some(entry => entry.date === day && entry.done === 1))
  const date = new DayDraft()
  date.name = '测试日'
  date.date = day
  const savedDate = await client.post('/days', date.payload())
  assert.equal((await client.patch('/days/' + savedDate.id, { pinned: true })).pinned, true)
  assert.ok(rows(await client.get('/days/catalog')).length)
  await client.post('/energy-logs', { energy: 4, mood: null, note: '进展顺利' })
  const thread = await client.post('/outcomes', { name: '鸿蒙验证' })
  const threadPath = '/outcomes/' + thread.id
  await client.patch(threadPath, { name: '周末徒步' })
  const step = await client.post('/tasks', { title: '确定路线', listId: inbox.id, outcomeId: thread.id })
  await client.patch('/tasks/' + step.id, versionedPatch(step, { isMilestone: true }))
  const material = await client.post('/inbox', captureInput('路线资料', '', '路程 5 公里', {}))
  const available = threadCandidates(rows(await client.get('/inbox?limit=50')), [], str(thread, 'id'))
  assert.ok(!available.some(item => item.id === article.id)) // Already converted to a task.
  assert.ok(available.some(item => item.id === material.id))
  await client.patch('/inbox/' + material.id, { outcomeId: thread.id })
  const detail = await client.get(threadPath + '/detail')
  assert.equal(obj(detail, 'outcome').name, '周末徒步')
  assert.ok(rows(detail, 'tasks').some(t => t.id === step.id && t.isMilestone))
  assert.ok(rows(detail, 'materials').some(item => item.id === material.id))
  await client.post(threadPath + '/close')
  await client.post(threadPath + '/reopen')
  const memory = await client.post('/agent/memory', { kind: 'preference', scope: ['all'], content: '周六徒步' })
  const memoryPath = '/agent/memory/' + memory.id
  await client.patch(memoryPath, { content: '周日徒步' })
  assert.ok(rows(await client.get('/agent/memory')).some(m => m.id === memory.id && m.content === '周日徒步'))
  await client.del(memoryPath)
  await client.get('/agent/schedule')
  await client.get('/notification-channels')
  await client.get('/sync/changes?since=' + encodeURIComponent(span.windowStart))
  const native = await client.post('/push-devices', { provider: 'harmony', token: uid })
  const android = await client.post('/push-devices', { provider: 'huawei', token: uid })
  assert.notEqual(native.id, android.id)
  assert.equal((await client.post('/push-devices', { provider: 'harmony', token: uid })).id, native.id)
  const registration = '/push-devices/' + native.id
  assert.equal((await client.del(registration)).ok, true)
  assert.equal((await client.del(registration)).ok, true)
  const reattached = await client.post('/push-devices', { provider: 'harmony', token: uid })
  assert.notEqual(reattached.id, native.id)
  assert.equal((await client.post('/push-devices', { provider: 'huawei', token: uid })).id, android.id)
  await client.del('/push-devices/' + reattached.id)

  // Same key, start moved to yesterday, end still inside today's snapshot.
  const probeId = randomUUID()
  const overlapping = { title: '跨日样例', key: 'harmony:' + probeId + ':1:7',
    start: atZone(day + 'T00:30', zone), end: atZone(day + 'T01:00', zone), allDay: false }
  const syncInput = { source: 'harmony', installationId: probeId, ...span, events: [overlapping] }
  const inside = await client.post('/tasks/device-calendar', syncInput)
  assert.equal(inside.created, 1)
  const old = (await pool.query('SELECT id FROM tasks WHERE user_id=$1 AND calendar_key=$2 AND deleted_at IS NULL',
    [user, overlapping.key])).rows[0]
  assert.ok(old)
  const during = { ...overlapping, start: atZone(shiftDay(day, -1) + 'T23:30', zone) }
  const shifted = await client.post('/tasks/device-calendar', { ...syncInput, events: [during] })
  const stored = (await pool.query('SELECT deleted_at, calendar_key, start_at FROM tasks WHERE user_id=$1 AND id=$2',
    [user, old.id])).rows[0]
  const repeated = await client.post('/tasks/device-calendar', { ...syncInput, events: [during] })
  assert.equal(shifted.updated, 1)
  assert.equal(shifted.removed, 0)
  assert.equal(stored.deleted_at, null)
  assert.equal(stored.calendar_key, overlapping.key)
  assert.equal(new Date(stored.start_at).toISOString(), during.start)
  assert.deepEqual([repeated.created, repeated.updated, repeated.removed], [0, 0, 0])

  // The overnight mirror is still open. Add 98, 99 and 100 other tasks.
  const batch = Array.from({ length: 100 }, (_, i) => ({
    ...overlapping, key: 'harmony:' + probeId + ':1:' + (100 + i), title: '样例-' + i
  }))
  for (const total of [99, 100, 101]) {
    await client.post('/tasks/device-calendar', { ...syncInput, events: [during, ...batch.slice(0, total - 1)] })
    const dashboard = await client.get('/today')
    const first = rows(dashboard, 'tasks')
    assert.equal(dashboard.taskTotal, total)
    assert.equal(first.length, Math.min(total, 100))
    if (total <= 100) {
      assert.equal(dashboard.nextCursor, null)
    } else {
      assert.ok(dashboard.nextCursor)
      const tail = await client.get(listPath('smart:today', str(dashboard, 'nextCursor')))
      assert.equal(tail.nextCursor, null)
      assert.equal(rows(tail).length, 1)
      assert.equal(new Set(first.concat(rows(tail)).map(item => item.id)).size, total)
    }
  }
  await client.post('/tasks/' + old.id + '/complete', {})
  const afterCompletion = await client.get('/today')
  assert.equal(afterCompletion.taskTotal, 100)
  assert.equal(afterCompletion.doneTodayCount, 1)

  await client.logout()
  assert.equal(saved, '')
  console.log('HarmonyOS → Vital Fastify → PostgreSQL OK, ' + calls + ' requests')
} finally {
  await app.close()
  await pool.end()
}
