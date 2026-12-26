import test from 'node:test'
import assert from 'node:assert/strict'
import { SaveQueue } from '../entry/src/main/ets/features/tasks/SaveQueue.ts'
import { editorBody, parseReady, shortcutPatch, TaskFields, taskSections, versionedPatch } from '../entry/src/main/ets/features/tasks/Model.ts'

const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
const row = { id: 'task', listId: 'list', title: 'task', notes: 'notes', priority: 0, updatedAt: 'v1' }

test('AI quick entry follows the capability route and only uses configured models', () => {
  const llm = { providers: [{ id: 'p', apiKeySet: true, models: ['m'] }], routing: { default: { providerId: 'p', model: 'm' } } }
  assert.equal(parseReady({}), false)
  assert.equal(parseReady({ llm }), true)
  llm.routing['task.parse'] = { providerId: 'p', model: 'none' }
  assert.equal(parseReady({ llm }), false)
  llm.routing['task.parse'].model = 'm'
  assert.equal(parseReady({ llm }), true)
  llm.providers[0].apiKeySet = false
  assert.equal(parseReady({ llm }), false)
})

test('quick actions retain the wall time and prevent rescheduling a calendar mirror', () => {
  const event = { ...row, startAt: '2026-03-07T14:00:00Z', dueAt: '2026-03-07T14:30:00Z', isAllDay: false }
  assert.deepEqual(shortcutPatch(event, 'date', '2026-03-08', 'America/New_York'),
    { startAt: null, dueAt: '2026-03-08T13:30:00.000Z', isAllDay: false, expectedUpdatedAt: 'v1' })
  assert.deepEqual(shortcutPatch(row, 'date', '2026-04-05', 'Asia/Shanghai'),
    { startAt: null, dueAt: '2026-04-04T16:00:00.000Z', isAllDay: true, expectedUpdatedAt: 'v1' })
  assert.throws(() => shortcutPatch({ ...event, calendarKey: 'harmony:key' }, 'date', '', 'UTC'))
  const cleared = shortcutPatch({ ...event, recurrenceKind: 'weekly', reminderMode: 'offset' }, 'date', '', 'UTC')
  assert.equal(cleared.dueAt, null)
  assert.equal(cleared.recurrenceKind, null)
  assert.equal(cleared.reminderMode, 'none')
})

test('menu writes are sparse, scoped and avoid a redundant patch', () => {
  assert.deepEqual(shortcutPatch(row, 'priority', '0', 'UTC'), {})
  assert.deepEqual(shortcutPatch(row, 'priority', '3', 'UTC'), { priority: 3, expectedUpdatedAt: 'v1' })
  assert.deepEqual(shortcutPatch(row, 'pin', '', 'UTC'), { pinned: true, expectedUpdatedAt: 'v1' })
  assert.deepEqual(shortcutPatch(row, 'list', 'other', 'UTC'), { listId: 'other', expectedUpdatedAt: 'v1' })
  assert.throws(() => shortcutPatch(row, 'list', 'smart:today', 'UTC'))
  assert.throws(() => shortcutPatch({ ...row, parentId: 'parent' }, 'list', 'other', 'UTC'))
  assert.throws(() => shortcutPatch({ ...row, parentId: 'parent' }, 'pin', '', 'UTC'))
})

test('editing one end of a timed event cannot overwrite the other timestamp or timezone', () => {
  const timed = { ...row, startAt: '2026-11-02T09:00:17Z', dueAt: '2026-11-02T10:00:21Z',
    isAllDay: false, timezone: 'UTC' }
  const draft = new TaskFields(timed, 'UTC')
  draft.due = '2026-11-02T10:30'
  assert.deepEqual(editorBody(draft, timed), { dueAt: '2026-11-02T10:30:00.000Z' })
  draft.due = '2026-11-02T10:00'
  draft.start = '2026-11-02T09:15'
  assert.deepEqual(editorBody(draft, timed), { startAt: '2026-11-02T09:15:00.000Z' })
  draft.start = '2026-11-02T09:00'
  draft.due = ''
  assert.deepEqual(editorBody(draft, timed), { dueAt: null })
})

test('grouping keeps child tasks with their parent, separates child lists and counts roots', () => {
  const parent = { ...row, listId: 'project', pinned: true }
  const child = { ...row, id: 'child', parentId: 'task', dueAt: '2001-02-03T09:00:00Z' }
  const tasks = [parent, child, { ...child, parentId: null, id: 'late' },
    { ...row, id: 'solo' }, { ...row, id: 'step', listId: 'project' }]
  const lists = [{ id: 'project', name: '分组', parentId: 'list', kind: 'user' }]
  const groups = taskSections(tasks, lists, 'list', 'UTC', false)
  assert.deepEqual(groups.map(group => group.title), ['置顶', '已逾期', '本清单', '分组'])
  assert.deepEqual(groups[0].items.map(item => item.id), ['task', 'child'])
  assert.equal(groups[0].count, 1)
  assert.equal(groups[3].items[0].id, 'step')
  const today = taskSections(tasks, lists, 'smart:today', 'UTC', false)
  assert.deepEqual(today.map(group => group.title), ['置顶', '已逾期', '今天'])
})

test('typing is debounced, leaving flushes immediately, disposal cancels pending writes', async () => {
  const values = []
  let text = ''
  const queue = new SaveQueue(async () => { values.push(text) }, 10)
  for (const value of ['a', 'ab', 'abc']) {
    text = value
    queue.edit()
  }
  assert.deepEqual(values, [])
  await delay(30)
  assert.deepEqual(values, ['abc'])
  text = 'next'
  queue.edit()
  await queue.flush()
  text = 'closed'
  queue.edit()
  queue.stop()
  await delay(30)
  assert.deepEqual(values, ['abc', 'next'])
})

test('a change during an in-flight save uses the acknowledged version and cannot overwrite untouched fields', async () => {
  let resume
  const pending = new Promise(resolve => { resume = resolve })
  let server = { ...row }
  const writes = []
  const form = new TaskFields(row, 'UTC')
  let baseline = JSON.stringify(form)
  const queue = new SaveQueue(async () => {
    const snapshot = JSON.stringify(form)
    const patch = versionedPatch(server, editorBody(form, server, JSON.parse(baseline)))
    writes.push(patch)
    if (writes.length === 1) await pending
    server = { ...server, ...patch, priority: 2, updatedAt: 'v' + (writes.length + 1) }
    baseline = snapshot
  })
  form.title = 'new title'
  const first = queue.flush()
  await Promise.resolve()
  form.notes = '**new notes**'
  queue.edit()
  const leaving = queue.flush()
  assert.equal(first, leaving)
  assert.deepEqual(writes, [{ title: 'new title', expectedUpdatedAt: 'v1' }])
  resume()
  await leaving
  assert.deepEqual(writes[1], { notes: '**new notes**', expectedUpdatedAt: 'v2' })
  assert.equal(server.priority, 2)
})

test('a failed save stops queued replay and explicit retry still works', async () => {
  let attempts = 0
  const queue = new SaveQueue(async () => {
    if (++attempts === 1) throw new Error('conflict')
  }, 5)
  queue.edit()
  const first = queue.flush()
  const next = queue.flush()
  await Promise.all([first, next].map(p => assert.rejects(p, /conflict/)))
  await delay(12)
  assert.equal(attempts, 1)
  await queue.flush()
  assert.equal(attempts, 2)
})

test('reapplying a conflicting draft sends only local fields against a freshly read version', () => {
  const draft = new TaskFields(row, 'UTC')
  const previous = new TaskFields(row, 'UTC')
  draft.notes = 'new'
  const remote = { ...row, title: 'changed elsewhere', priority: 2, updatedAt: 'v2' }
  const patch = versionedPatch(remote, editorBody(draft, row, previous))
  assert.deepEqual(patch, { notes: 'new', expectedUpdatedAt: 'v2' })
  assert.equal(row.notes, 'notes')
})
