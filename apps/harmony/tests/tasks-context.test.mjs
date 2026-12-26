import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { calendarHint, calendarSource, canDraft, draftDay, editorBody, newTaskFields, quickCreate } from '../entry/src/main/ets/features/tasks/Model.ts'

const lists = [{ id: 'default', kind: 'inbox' }, { id: 'work', kind: 'custom' },
  { id: 'archived', kind: 'custom', isArchived: true }]
const today = '2026-12-26'
const day = '2027-01-04'
const zone = 'Asia/Shanghai'

test('task editor and inline task bar use the same list and local date in week view', () => {
  for (const list of ['work', 'smart:today', 'smart:someday']) {
    const selected = draftDay(list, true, day, today)
    const form = newTaskFields(lists, zone, list, selected, today)
    form.title = '核对周报'
    const full = editorBody(form, {})
    const quick = quickCreate(form.title, form.listId, list, zone, selected, 'preset', true, [], -1, false)
    assert.equal(full.listId, list === 'work' ? 'work' : 'default')
    assert.equal(full.listId, quick.listId)
    assert.equal(quick.dueYmd, day)
    assert.equal(full.dueAt, '2027-01-03T16:00:00.000Z')
    assert.equal(full.isAllDay, true)
    assert.equal(full.timezone, zone)
  }
})

test('only Today or a selected date pre-fills the deadline. A stale custom list cannot redirect into the inbox', () => {
  for (const id of ['work', 'smart:inbox', 'smart:upcoming', 'smart:someday']) {
    const form = newTaskFields(lists, zone, id, draftDay(id, false, day, today), today)
    assert.equal(form.due, '')
    assert.equal(form.listId, id === 'work' ? 'work' : 'default')
  }
  assert.equal(newTaskFields(lists, zone, '', '', today).due, today + 'T09:00')
  assert.equal(newTaskFields(lists, zone, 'smart:today', '', today).due, today + 'T09:00')
  assert.equal(newTaskFields(lists, zone, 'smart:inbox', day, today).due, day + 'T09:00')
  for (const id of ['archived', 'removed']) {
    const form = newTaskFields(lists, zone, id, day, today)
    form.title = '待办'
    assert.equal(form.listId, '')
    assert.throws(() => editorBody(form, {}), /请选择清单/)
  }
})

test('draft requests are limited to saved, open tasks that explicitly allow delegation', () => {
  const task = { id: 'task', status: 'todo', delegable: true }
  assert.ok(canDraft(task))
  assert.ok(canDraft({ ...task, status: 'doing' }))
  for (const row of [{}, { ...task, delegable: false }, { ...task, status: 'done' },
    { ...task, status: 'canceled' }, { ...task, id: '' }, { ...task, deletedAt: today }]) {
    assert.equal(canDraft(row), false)
  }
})

test('manually imported events do not tell the user to change system calendar permissions or an unrelated calendar', () => {
  const imported = { calendarKey: 'harmony:account:ics:opaque' }
  assert.equal(calendarSource({}), '')
  assert.equal(calendarSource(imported), '日历文件')
  assert.match(calendarHint(imported), /重新导入/)
  assert.doesNotMatch(calendarHint(imported), /系统日历|授权|权限/)
  for (const calendarKey of ['harmony:account:1:22', 'android:org:ics:entry', 'mac:1']) {
    assert.equal(calendarSource({ calendarKey }), '系统日历')
    assert.match(calendarHint({ calendarKey }), /系统日历/)
  }
})

test('the task editor leaves ArkUI child registration to ViewPU so @Prop updates reach chips and date inputs', () => {
  const source = readFileSync(new URL('../entry/src/main/ets/features/tasks/Editor.ets', import.meta.url), 'utf8')
  assert.doesNotMatch(source, /^\s*(?:(?:private|protected|public|async)\s+)*(?:addChild|removeChild|getChildById)\s*\(/m)
})
