import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import {
  DayDraft, RhythmProfile, ProviderDraft, PriceTier, proposalBody, threadTasks, threadCandidates,
  habitActivity, habitTickDelta, habitCalendar, notificationDraft, notificationPayload, withTime, preferredSection, executionCount,
  catalogMatches, modelParameters, formatDuration, catalogGroups, heroDayIds, patchThreadTask, applyThreadTask, removeThreadTask, rollbackThreadTask
} from '../entry/src/main/ets/features/personal/Models.ts'
import { TIMES, SCOPES, ROUTES, ROUTE_HINTS, CATALOG_NAMES } from '../entry/src/main/ets/features/personal/Copy.ts'

test('acknowledging a habit switch preserves concurrent progress and never revives a deleted habit', () => {
  const rows = [{ id: 'water', active: true, todayDone: 6 }, { id: 'walk', active: false }]
  const paused = habitActivity(rows, 'water', false)
  assert.deepEqual(paused[0], { id: 'water', active: false, todayDone: 6 })
  assert.equal(paused[1], rows[1])
  assert.equal(rows[0].active, true)
  assert.deepEqual(habitActivity(paused, 'water', true), rows)
  assert.deepEqual(habitActivity([], 'water', true), [])
})

test('activity and Today display full text, number valid subtasks and fall back to summaries', () => {
  for (const [actionType, field] of [
    ['task.draft', 'draft'], ['report.generate', 'notes'], ['outcome.headline', 'headline'],
    ['outcome.suggestion', 'suggestion'], ['outcome.create', 'name'], ['habit.nudge', 'hint']
  ]) {
    assert.equal(proposalBody({ actionType, payloadSummary: 'short', targetName: 'title',
      payload: { [field]: '  long body  ' } }), 'long body')
  }
  const actionType = 'task.decompose'
  assert.equal(proposalBody({ actionType, payload: { subtasks: [
    null, { title: ' ' }, { title: ' 甲 ' }, { title: 1 }, false, { title: '乙' }
  ] } }), '1. 甲\n2. 乙')
  assert.equal(proposalBody({ actionType, payload: null, payloadSummary: ' 已删除 ' }), '已删除')
  assert.equal(proposalBody({ actionType, payload: { subtasks: [] } }), '')
})

test('profile rows decode rhythm attributes without changing the editable memory scopes', () => {
  const profile = new RhythmProfile('[rhythm:peak_hours start=480 end=615] 早上适合写作。')
  assert.equal(profile.title, '高效时段  08:00–10:15')
  assert.equal(profile.text, '早上适合写作。')
  assert.equal(new RhythmProfile('[rhythm:peak_hours start=1320 end=1440] 夜间').title, '高效时段  22:00–24:00')
  assert.equal(new RhythmProfile('[rhythm:low_weekday weekday=2] 周二').text, '周二')
  assert.equal(new RhythmProfile('[rhythm:future] 原文').text, '[rhythm:future] 原文')
  assert.equal(new RhythmProfile('[rhythm:task_grain minutes=40] 适合短任务').title, '任务粒度')
  assert.equal(SCOPES.profile, undefined)
})

test('habit calendars distinguish gaps, partial and completed days in the account timezone', () => {
  const month = '2024-02-01'
  const habit = { kind: 'count', targetCount: 4, todayDone: 2, createdAt: '2024-02-01T17:00:00Z' }
  const days = habitCalendar(month, 1, habit,
    [{ date: '2024-02-03', done: 2 }, { date: '2024-02-04', done: 4 }], '2024-02-05', 'Asia/Shanghai')
  assert.deepEqual(days.slice(0, 9).map(cell => cell.state),
    ['blank', 'blank', 'blank', 'empty', 'missed', 'partial', 'complete', 'partial', 'empty'])
  assert.equal(days[7].current, true)
  assert.match(days[7].description, /目标 4 次/)
  assert.equal(days.at(-1).date, '2024-02-29')
  const daily = habitCalendar(month, 0, { kind: 'daily', todayTotal: 3, todayDone: 1 }, [], month, 'UTC')
  assert.equal(daily.find(cell => cell.current).state, 'complete')
})

test('solar and lunar forms remember separate drafts, including reminder times and leap months', () => {
  const draft = Object.assign(new DayDraft(), { name: '生日', date: '2026-12-31', reminders: [7, 0, 1], time: '07:30' })
  draft.switchCalendar(true)
  assert.equal(draft.date, '2026-01-01')
  draft.date = '2026-06-30'
  draft.leap = true
  draft.switchCalendar(false)
  assert.equal(draft.payload().anchorYmd, '2026-12-31')
  draft.switchCalendar(true)
  assert.equal(draft.payload().lunarLeap, true)
  assert.equal(draft.payload().lunarDay, 30)
  assert.deepEqual(draft.payload().reminderOffsets, [0, 1, 7])
  assert.equal(draft.payload().timeHm, '07:30')
  draft.id = 'day'
  draft.time = ''
  assert.equal(draft.payload().timeHm, null)
  draft.time = '24:00'
  assert.throws(() => draft.payload())
})

test('thread sections keep open order, sort recent completions and exclude canceled milestones', () => {
  const tasks = [
    { id: 'a', status: 'doing' }, { id: 'b', status: 'done', completedAt: '2026-01-10', isMilestone: true },
    { id: 'c', status: 'todo', isMilestone: true }, { id: 'd', status: 'canceled', isMilestone: true },
    { id: 'e', status: 'done', completedAt: '2026-01-11' }
  ]
  assert.deepEqual(threadTasks(tasks, 'open').map(row => row.id), ['a', 'c'])
  assert.deepEqual(threadTasks(tasks, 'done').map(row => row.id), ['e', 'b'])
  assert.deepEqual(threadTasks(tasks, 'milestone').map(row => row.id), ['b', 'c'])
  assert.equal(tasks[0].id, 'a')
})

test('attachment picker ignores deleted, converted, already attached and same-thread materials', () => {
  const rows = [{ id: 'a' }, { id: 'b', outcomeId: 'here' }, { id: 'c', status: 'converted' },
    { id: 'd', deletedAt: '2026-01-01' }, { id: 'e', outcomeId: 'other' }, { id: 'f' }]
  assert.deepEqual(threadCandidates(rows, [{ id: 'a' }], 'here').map(row => row.id), ['e', 'f'])
})

test('notification defaults restore older profiles and quiet hours set or clear as a pair', () => {
  const original = notificationDraft({ morningBrief: false, taskDue: false })
  const keys = Object.keys(TIMES)
  const next = withTime(original, 'quietHoursStart', '22:30')
  assert.equal(original.quietHoursStart, null)
  assert.equal(notificationPayload(next, '540', keys).quietHoursEnd, '08:00')
  assert.equal(next.morningBrief, false)
  assert.equal(next.taskDue, false)
  assert.equal(next.workHoursStart, '09:00')
  assert.equal(withTime(next, 'quietHoursEnd', '').quietHoursStart, null)
  assert.equal(withTime(next, 'quietHoursStart', '').quietHoursEnd, null)
  for (const start of ['18:00', '23:00']) {
    assert.throws(() => notificationPayload(withTime(original, 'workHoursStart', start), '540', keys))
  }
})

test('settings links and execution totals use the correct section and day boundary', () => {
  assert.deepEqual(['', 'notifications', 'llm', 'inwit'].map(preferredSection), ['偏好', '通知', 'AI 模型', 'Inwit'])
  const now = new Date('2026-02-01T01:20:00Z')
  const records = ['2026-01-31T16:00:00Z', '2026-01-31T15:59:59Z', '2026-02-01T01:00:00Z', 'invalid']
    .map(createdAt => ({ createdAt }))
  assert.equal(executionCount(records, 'Asia/Shanghai', now), 2)
  assert.equal(executionCount(records, 'UTC', now), 1)
  const start = new Date(now)
  start.setHours(0, 0, 0, 0)
  assert.equal(executionCount([start, new Date(start.getTime() - 1)].map(date => ({ createdAt: date.toISOString() })), '', now), 1)
})

test('model catalog filtering can reach models beyond the first page and all routes have help', () => {
  const entries = Array.from({ length: 53 }, (_, i) => ({ id: 'model-' + i, name: 'Cloud ' + i }))
  assert.equal(catalogMatches(entries, '').length, 53)
  assert.equal(catalogMatches(entries, ' cLOud 49 ')[0].id, 'model-49')
  assert.equal(catalogMatches(entries, 'model-52')[0].name, 'Cloud 52')
  assert.deepEqual(Object.keys(ROUTE_HINTS).sort(), Object.keys(ROUTES).sort())
})

test('parameter validation rejects transport fields, conflicting token limits and invalid ranges atomically', () => {
  assert.deepEqual(modelParameters('{"temperature":0,"thinking":{"type":"enabled"},"top_p":1}'),
    { temperature: 0, thinking: { type: 'enabled' }, top_p: 1 })
  const draft = Object.assign(new ProviderDraft(), { id: 'id', label: 'model', kind: 'catalog', models: 'm' })
  for (const params of [
    { headers: { test: 'redacted fixture' } }, { max_tokens: 1, max_completion_tokens: 2 },
    { top_p: 1.5 }, { temperature: -1 }, { thinking: { type: 'unknown' } }, { max_tokens: 0 },
    { reasoning_effort: '' }, { extra: 'x'.repeat(16384) }
  ]) {
    assert.throws(() => draft.setModel('m', JSON.stringify(params), new PriceTier({ input: 1 }), []),
      error => !error.message.includes('redacted fixture'))
    assert.equal(draft.pricing, '')
    assert.equal(draft.parameters, '')
  }
  draft.models = 'm'.repeat(129)
  assert.throws(() => draft.payload())
})

test('execution durations format into readable ms, second and minute units', () => {
  assert.equal(formatDuration(0), '0ms')
  assert.equal(formatDuration(420), '420ms')
  assert.equal(formatDuration(1000), '1s')
  assert.equal(formatDuration(1240), '1.2s')
  assert.equal(formatDuration(60000), '1m')
  assert.equal(formatDuration(65400), '1m 5s')
  assert.equal(formatDuration(-1), '')
  assert.equal(formatDuration(undefined), '')
  assert.equal(formatDuration('120'), '')
})

test('habit optimistic ticks increment, roll back cleanly and never drop below zero', () => {
  const rows = [{ id: 'a', todayDone: 1 }, { id: 'b', todayDone: 0 }]
  const ticked = habitTickDelta(rows, 'a', 1)
  assert.equal(ticked[0].todayDone, 2)
  assert.equal(rows[0].todayDone, 1)
  assert.equal(ticked[1], rows[1])
  assert.equal(habitTickDelta(ticked, 'a', -1)[0].todayDone, 1)
  assert.equal(habitTickDelta(rows, 'b', -1)[1].todayDone, 0)
})

test('holiday catalog groups entries by statutory, traditional and international order and caps pinned heroes at 2', () => {
  const entries = [
    { key: 'valentine', name: '情人节', kind: 'international' },
    { key: 'spring', name: '春节', kind: 'statutory' },
    { key: 'qixi', name: '七夕', kind: 'traditional' },
    { key: 'national', name: '国庆节', kind: 'statutory' }
  ]
  const groups = catalogGroups(entries, '', CATALOG_NAMES)
  assert.deepEqual(groups.map(g => g.kind), ['statutory', 'traditional', 'international'])
  assert.deepEqual(groups[0].items.map(i => i.key), ['spring', 'national'])
  assert.equal(catalogGroups(entries, '七夕', CATALOG_NAMES).length, 1)
  assert.deepEqual(heroDayIds([
    { id: 'd1', pinned: false }, { id: 'd2', pinned: true },
    { id: 'd3', pinned: true }, { id: 'd4', pinned: true }
  ], 2), ['d2', 'd3'])
})

test('thread task optimistic toggle updates status and openTaskCount, reconciles server response and rolls back per task', () => {
  const t1 = { id: 't1', status: 'todo', title: '一' }
  const t2 = { id: 't2', status: 'todo', title: '二' }
  const initial = { outcome: { id: 'o1', openTaskCount: 2 }, tasks: [t1, t2] }
  const optimistic = patchThreadTask(initial, 't1', 'done', '2026-12-27T01:00:00Z')
  assert.equal(optimistic.tasks[0].status, 'done')
  assert.equal(optimistic.outcome.openTaskCount, 1)
  assert.equal(initial.tasks[0].status, 'todo')
  const reconciled = applyThreadTask(optimistic, { task: { id: 't1', status: 'done', title: '一' }, undo: { completionId: 'c-undo' }, completionId: 'c-legacy' })
  assert.equal(reconciled.tasks[0].completionId, 'c-undo')
  assert.equal(reconciled.outcome.openTaskCount, 1)
  const fallback = applyThreadTask(optimistic, { task: { id: 't1', status: 'done', title: '一' }, completionId: 'c1' })
  assert.equal(fallback.tasks[0].completionId, 'c1')
  // Recurring task completes and immediately spawns the next open instance: openTaskCount must recover.
  const recurring = applyThreadTask(optimistic, { task: { id: 't1', status: 'todo', title: '一', dueAt: '2026-12-28T00:00:00Z' }, undo: { completionId: 'c-rec' } })
  assert.equal(recurring.tasks[0].status, 'todo')
  assert.equal(recurring.tasks[0].completedAt, null)
  assert.equal(recurring.tasks[0].completionId, 'c-rec')
  assert.equal(recurring.outcome.openTaskCount, 2)
  const both = patchThreadTask(reconciled, 't2', 'done', '2026-12-27T01:01:00Z')
  assert.equal(both.outcome.openTaskCount, 0)
  const rolled = rollbackThreadTask(both, t2)
  assert.equal(rolled.tasks[0].status, 'done')
  assert.equal(rolled.tasks[1].status, 'todo')
  assert.equal(rolled.outcome.openTaskCount, 1)
  // Deleting an open task decrements openTaskCount; deleting a done task leaves openTaskCount intact.
  const afterDelOpen = removeThreadTask(rolled, 't2')
  assert.deepEqual(afterDelOpen.tasks.map(t => t.id), ['t1'])
  assert.equal(afterDelOpen.outcome.openTaskCount, 0)
  const afterDelDone = removeThreadTask(rolled, 't1')
  assert.deepEqual(afterDelDone.tasks.map(t => t.id), ['t2'])
  assert.equal(afterDelDone.outcome.openTaskCount, 1)
})

test('personal screens enforce bindSheet nested scrolling, stable keys, deferred reload and cached ProposalText measurement', () => {
  const read = path => readFileSync(new URL('../entry/src/main/ets/features/personal/' + path, import.meta.url), 'utf8')
  const controls = read('Controls.ets')
  assert.match(controls, /@Prop @Watch\('onBodyChange'\) body: string/)
  assert.match(controls, /Math\.abs\(width - this\.lastWidth\) < 2 && this\.body === this\.lastBody/)

  const threads = read('Threads.ets')
  assert.match(threads, /if \(this\.pendingTaskIds\.length > 0\)/)
  assert.match(threads, /this\.pendingReload = true/)
  assert.match(threads, /__failed: true/)
  assert.match(threads, /shortcut:\s*\(task: Obj, action: string, value: string\)/)
  assert.match(threads, /selected:\s*this\.currentSelectedId\(\) === str\(item, 'id'\)/)
  assert.match(threads, /\.bindSheet\(\$\$this\.sheetOpen,/)

  const routines = read('Routines.ets')
  assert.match(routines, /pendingHabitIds: string\[\] = \[\]/)
  assert.match(routines, /this\.pendingReload = true/)
  assert.match(routines, /struct HabitCard\s*\{/)
  assert.match(routines, /card\.id \+ ':' \+ this\.calendarVersion/)
  assert.match(routines, /cachedCatalogGroups/)
  assert.match(routines, /\(group: CatalogGroupView\) => group\.kind/)
  assert.match(routines, /\.bindSheet\(\$\$this\.sheetOpen,/)

  const assistant = read('AssistantPanel.ets')
  assert.match(assistant, /\.bindSheet\(\$\$this\.editing,/)

  for (const [name, view] of [['Threads.ets', threads], ['Routines.ets', routines], ['AssistantPanel.ets', assistant]]) {
    assert.match(view, /detents:\s*\[SheetSize\.MEDIUM, SheetSize\.LARGE\]/, name)
    assert.match(view, /dragBar:\s*true/, name)
    assert.match(view, /scrollForward:\s*NestedScrollMode\.PARENT_FIRST,\s*scrollBackward:\s*NestedScrollMode\.SELF_FIRST/, name)
    assert.match(view, /\.edgeEffect\(VScroll\.edge, VScroll\.nested\)/, name)
  }
})

test('personal views adopt LazyForEach habit virtualization, VSkeletonRows, taskWrites sync and vToast feedback', () => {
  const read = path => readFileSync(new URL('../entry/src/main/ets/features/personal/' + path, import.meta.url), 'utf8')

  const routines = read('Routines.ets')
  assert.match(routines, /class HabitCardSource implements IDataSource/)
  assert.match(routines, /List\(\{\s*scroller:\s*this\.habitScroller\s*\}\)/)
  assert.match(routines, /LazyForEach\(this\.habitSource,/)
  assert.match(routines, /\.cachedCount\(4\)/)
  assert.match(routines, /VSkeletonRows\(\{\s*count:\s*4\s*\}\)/)
  assert.match(routines, /vToast\.success\(/)
  assert.match(routines, /vToast\.error\(/)

  const threads = read('Threads.ets')
  assert.match(threads, /import\s+\{\s*taskWrites\s*\}\s+from\s+'\.\.\/\.\.\/core\/TaskWrites'/)
  assert.match(threads, /taskWrites\.subscribe\(/)
  assert.match(threads, /taskWrites\.overlay\(/)
  assert.match(threads, /taskWrites\.enqueue\(/)
  assert.match(threads, /vToast\.success\('已完成任务',\s*'',\s*'撤销',/)
  assert.match(threads, /VSkeletonRows\(\{\s*count:\s*4\s*\}\)/)

  const assistant = read('AssistantPanel.ets')
  assert.match(assistant, /VSkeletonRows\(\{\s*count:\s*4\s*\}\)/)
  assert.match(assistant, /vToast\.success\(/)
  assert.match(assistant, /vToast\.error\(/)

  const preferences = read('Preferences.ets')
  assert.match(preferences, /vToast\.success\(/)
  assert.match(preferences, /vToast\.error\(/)

  const providers = read('Providers.ets')
  assert.match(providers, /vToast\.pending\(/)
  assert.match(providers, /vToast\.replace\(/)
  assert.match(providers, /vToast\.success\(/)
  assert.match(providers, /vToast\.error\(/)
})
