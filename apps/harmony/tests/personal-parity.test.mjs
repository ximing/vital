import test from 'node:test'
import assert from 'node:assert/strict'
import {
  DayDraft, RhythmProfile, ProviderDraft, PriceTier, proposalBody, threadTasks, threadCandidates,
  habitActivity, habitCalendar, notificationDraft, notificationPayload, withTime, preferredSection, executionCount,
  catalogMatches, modelParameters
} from '../entry/src/main/ets/features/personal/Models.ts'
import { TIMES, SCOPES, ROUTES, ROUTE_HINTS } from '../entry/src/main/ets/features/personal/Copy.ts'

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
