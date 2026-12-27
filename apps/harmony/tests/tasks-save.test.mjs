import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { SaveQueue } from '../entry/src/main/ets/features/tasks/SaveQueue.ts'
import { cloneTaskFields, decodeHtmlEntities, editorBody, onlyTitleChanged, parseReady, shortcutPatch, TaskFields, taskFieldsEqual, taskSections, versionedPatch } from '../entry/src/main/ets/features/tasks/Model.ts'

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

test('task field equality detects edits without JSON serialization and identifies title-only clearing', () => {
  const large = 'x'.repeat(50000)
  const base = new TaskFields({ ...row, notes: large, tagIds: ['a', 'b'] }, 'UTC')
  const copy = cloneTaskFields(base)
  assert.equal(taskFieldsEqual(base, copy), true)
  assert.equal(onlyTitleChanged(base, copy), false)
  copy.title = '   '
  assert.equal(taskFieldsEqual(base, copy), false)
  assert.equal(onlyTitleChanged(base, copy), true)
  copy.tagIds.push('c')
  assert.equal(onlyTitleChanged(base, copy), false)
  assert.deepEqual(base.tagIds, ['a', 'b'])
})

test('new tasks can configure delegable and isMilestone while keeping defaults sparse', () => {
  const form = new TaskFields({ listId: 'list', title: '新任务', outcomeId: 'thread-1' }, 'UTC')
  assert.equal(Object.hasOwn(editorBody(form, {}), 'delegable'), false)
  assert.equal(Object.hasOwn(editorBody(form, {}), 'isMilestone'), false)
  form.delegable = true
  form.isMilestone = true
  const body = editorBody(form, {})
  assert.equal(body.delegable, true)
  assert.equal(body.isMilestone, true)
  form.outcomeId = ''
  assert.equal(Object.hasOwn(editorBody(form, {}), 'isMilestone'), false)
})

test('note preview entity decoding handles basic HTML entities without double decoding', () => {
  assert.equal(decodeHtmlEntities('A &amp; B &lt;tag&gt; &quot;hi&quot; &#39;ok&#39;'), 'A & B <tag> "hi" \'ok\'')
  assert.equal(decodeHtmlEntities('&amp;lt;literal&amp;gt;'), '&lt;literal&gt;')
  assert.equal(decodeHtmlEntities('plain text'), 'plain text')
})

test('section keys stay stable across single-task edits and Tasks/Editor contracts hold', () => {
  const lists = [{ id: 'sub', name: '子清单', parentId: 'list', kind: 'user' }]
  const before = taskSections([{ ...row, id: 'a', title: '旧标题' }, { ...row, id: 'b', listId: 'sub' }], lists, 'list', 'UTC', false)
  const after = taskSections([{ ...row, id: 'a', title: '新标题', priority: 2 }, { ...row, id: 'b', listId: 'sub' }], lists, 'list', 'UTC', false)
  assert.deepEqual(before.map(g => g.key), ['main:list:open', 'category:sub'])
  assert.deepEqual(after.map(g => g.key), before.map(g => g.key))

  const tasksView = readFileSync(new URL('../entry/src/main/ets/features/Tasks.ets', import.meta.url), 'utf8')
  assert.match(tasksView, /function sectionKey\(group: TaskSection\): string \{\s*return group\.key\s*\}/)
  assert.doesNotMatch(tasksView, /function taskRowKey\(/)
  assert.match(tasksView, /,\s*\(row: Obj\) => str\(row, 'id'\)\)/)
  assert.match(tasksView, /snap\['dueAt'\] = live\['dueAt'\] \?\? null/)
  assert.match(tasksView, /this\.undo = completionId\s+this\.scheduleUndoHide\(\)/)
  assert.match(tasksView, /const QUICK_TIMES = \['09:00', '14:00', '18:00', '21:00'\]/)
  assert.match(tasksView, /const PARSE_STAGES = \['理解任务意图…', '提取时间与优先级…', '匹配清单与标签…'\]/)
  assert.match(tasksView, /\.bindSheet\(\$\$this\.showLists, this\.listsSheet\(\), \{\s*detents: \[SheetSize\.MEDIUM, SheetSize\.LARGE\]/)
  assert.match(tasksView, /\.bindSheet\(\$\$this\.similarOpen, this\.similarSheet\(\), \{\s*detents: \[SheetSize\.FIT_CONTENT, SheetSize\.MEDIUM\]/)

  const editorView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Editor.ets', import.meta.url), 'utf8')
  assert.match(editorView, /this\.savedAt = localStamp\(new Date\(\)\.toISOString\(\), this\.form\.zone\)\.slice\(11\)/)
  assert.match(editorView, /'已保存 ' \+ this\.savedAt/)

  // Virtualized grouped List + delta merge + coalesced refresh + taskWrites + skeleton + global toast
  assert.match(tasksView, /class TaskRowSource implements IDataSource/)
  assert.match(tasksView, /ListItemGroup\(\{ header: this\.sectionHeader\(group\) \}\)/)
  assert.match(tasksView, /LazyForEach\(this\.sourceForSection\(group\.key\)/)
  assert.match(tasksView, /\.cachedCount\(6\)\.edgeEffect\(VScroll\.edge, VScroll\.page\)/)
  assert.match(tasksView, /sync\.addDeltaListener\(/)
  assert.match(tasksView, /createCoalescedRunner\(\)/)
  assert.match(tasksView, /api\.getShared\('\/today'\)/)
  assert.match(tasksView, /api\.getShared\('\/lists'\)/)
  assert.match(tasksView, /api\.getShared\('\/tags'\)/)
  assert.match(tasksView, /taskWrites\.overlay\(/)
  assert.match(tasksView, /taskWrites\.enqueue\(/)
  assert.match(tasksView, /taskWrites\.subscribe\(/)
  assert.match(tasksView, /VSkeletonRows\(\{ count: 5 \}\)/)
  assert.match(tasksView, /vToast\.success\('已完成任务'/)

  // Companion shares /today + coalesces refresh + subscribes to taskWrites
  const companionView = readFileSync(new URL('../entry/src/main/ets/features/Companion.ets', import.meta.url), 'utf8')
  assert.match(companionView, /api\.getShared\('\/today'\)/)
  assert.match(companionView, /createCoalescedRunner\(\)/)
  assert.match(companionView, /taskWrites\.subscribe\(/)
  assert.match(companionView, /taskWrites\.overlay\(/)

  // Controls & Editor integrate VCalendarSheet (keeping time wheel), taskWrites, and global undo toast
  const controlsView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Controls.ets', import.meta.url), 'utf8')
  assert.match(controlsView, /VCalendarSheet\(\{/)
  assert.match(controlsView, /\.bindSheet\(\$\$this\.calendarOpen, this\.calendarSheet\(\)/)
  assert.match(controlsView, /showTimePickerDialog\(/)
  assert.match(editorView, /VCalendarSheet\(\{/)
  assert.match(editorView, /\.bindSheet\(\$\$this\.calendarSheetOpen, this\.dueCalendarSheet\(\)/)
  assert.match(editorView, /taskWrites\.enqueue\(/)
  assert.match(editorView, /taskWrites\.overlay\(/)
  assert.match(editorView, /taskWrites\.subscribe\(/)
  assert.match(editorView, /vToast\.success\('已完成任务'/)
})

test('Tasks supports UDMF drop and offline OCR; Editor supports Ctrl+S shortcut and OCR notes', () => {
  const tasksView = readFileSync(new URL('../entry/src/main/ets/features/Tasks.ets', import.meta.url), 'utf8')
  assert.match(tasksView, /import \{ DROP_TYPES, extractDrop \} from '\.\.\/core\/DropHelper'/)
  assert.match(tasksView, /import \{ visionOcr \} from '\.\.\/core\/VisionOcr'/)
  assert.match(tasksView, /\.allowDrop\(DROP_TYPES\)/)
  assert.match(tasksView, /\.onDragEnter\(/)
  assert.match(tasksView, /\.onDragLeave\(/)
  assert.match(tasksView, /\.onDrop\(\(event: DragEvent\)/)
  assert.match(tasksView, /extractDrop\(event\)/)
  assert.match(tasksView, /松手创建待办/)
  assert.match(tasksView, /vToast\.success\('已填入待办内容，点提交即可创建'\)/)
  assert.match(tasksView, /visionOcr\.pickAndRecognize\(\)/)
  assert.match(tasksView, /label: this\.scanningOcr \? '识别中…' : '识图'/)
  assert.match(tasksView, /vToast\.success\('已识别图片文字'\)/)

  const editorView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Editor.ets', import.meta.url), 'utf8')
  assert.match(editorView, /import \{ visionOcr \} from '\.\.\/\.\.\/core\/VisionOcr'/)
  assert.match(editorView, /\.keyboardShortcut\('s', \[ModifierKey\.CTRL\],/)
  assert.match(editorView, /vToast\.success\('已保存'\)/)
  assert.match(editorView, /label: this\.scanningOcr \? '识别中…' : '识图插入'/)
  assert.match(editorView, /visionOcr\.pickAndRecognize\(\)/)
  assert.match(editorView, /vToast\.success\('已插入识别文字'\)/)
})
