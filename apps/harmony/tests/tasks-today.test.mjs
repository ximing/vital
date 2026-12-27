import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import {
  calendarBrief, canUndoThread, dayPlan, habitInstance, moduleRows, rotatingPicks, targetFor, upcomingAgenda
} from '../entry/src/main/ets/features/tasks/Briefing.ts'
import {
  localStamp, newestTasks, newerVersion, parseReady, postponePatch, sortThreads, upcomingDayLabel
} from '../entry/src/main/ets/features/tasks/Model.ts'

const stamp = iso => localStamp(iso, 'Asia/Shanghai')
const day = '2026-12-31'
const task = { id: 'a', status: 'todo', title: '准备材料', priority: 1, dueAt: '2026-12-31T06:20:00Z' }

test('daily plan respects local dates, avoids stale recommendations and rotates only actual tasks', () => {
  const tasks = [
    task, { ...task, id: 'b', title: '同事会议', priority: 0, isAllDay: true },
    { ...task, id: 'c', priority: 2, dueAt: '2026-12-30T15:59:00Z' },
    { ...task, id: 'd', priority: 3, dueAt: null, startAt: task.dueAt },
    { ...task, id: 'tomorrow', dueAt: '2026-12-31T16:00:00Z' },
    { ...task, id: 'habit', habitId: 'h' }, { ...task, id: 'done', status: 'done' },
    { ...task, id: 'deleted', deletedAt: task.dueAt }
  ]
  const picks = tasks.map(row => ({ taskId: row.id, title: row.title }))
  const plan = dayPlan(tasks, picks, day, stamp)
  assert.deepEqual(plan.counts, [1, 1, 1, 0, 1])
  assert.deepEqual(plan.priorityTotals, ['逾期 1', '紧急 1', '高优先 1'])
  assert.deepEqual(dayPlan([], [], day, stamp).priorityTotals, [])
  assert.deepEqual(plan.entries.map(row => row.task.id), ['c', 'b', 'a'])
  assert.deepEqual(plan.entries.map(row => row.when), ['23:59', '', '14:20'])
  assert.deepEqual(plan.picks.map(row => row.taskId), ['a', 'b', 'c', 'd'])
  assert.deepEqual(rotatingPicks(plan.picks, 3).map(row => row.taskId), ['d', 'a'])
  assert.deepEqual(rotatingPicks([], 25), [])
  assert.equal(dayPlan(Array.from({ length: 9 }, (_, id) => ({ ...task, id })), [], day, stamp).entries.length, 5)
})

test('dashboard modules keep agent order, remove empty and duplicate notes and only pair small cards', () => {
  const source = [{ id: 'note', text: '今天要做，准备材料。' }, { id: 'lead' }, { id: 'lead' },
    { id: 'holiday' }, { id: 'weather' }, { id: 'upcoming' }, { id: 'focus' }]
  const ids = rows => rows.map(row => row.map(item => item.id))
  assert.deepEqual(ids(moduleRows(source, [task.title], true)), [['lead'], ['holiday', 'weather'], ['upcoming'], ['focus']])
  assert.deepEqual(ids(moduleRows(source, [task.title], false)), [['lead'], ['holiday'], ['weather'], ['upcoming'], ['focus']])
  assert.deepEqual(ids(moduleRows([{ id: 'note', text: '天冷记得穿外套再去准备材料和检查清单' }], [task.title], true)), [['note']])
})

test('upcoming dates prefer due time, include seven local dates across year end, and collapse identical slots', () => {
  const future = { ...task, dueAt: '2026-12-31T16:30:00Z', startAt: task.dueAt }
  const groups = upcomingAgenda([task, future, { ...future, id: 'b' },
    { ...future, id: 'c', dueAt: '2026-12-31T16:00:00Z' },
    { ...task, dueAt: null, startAt: '2027-01-07T15:59:00Z' },
    { ...task, dueAt: '2027-01-07T16:00:00Z' }, { ...future, status: 'done' },
    { ...future, status: 'canceled' }, { ...future, deletedAt: task.dueAt }
  ], day, stamp)
  assert.deepEqual(groups.map(item => item.day), ['2027-01-01', '2027-01-07'])
  assert.deepEqual(groups[0].slots.map(item => [item.clock, item.count]), [['', 1], ['00:30', 2]])
  assert.equal(groups[1].slots[0].clock, '23:59')
})

test('habit lane selects the latest live relay and does not double-count daily targets', () => {
  const habit = { ...task, habitId: 'h', createdAt: '2026-12-31T07:10:00Z' }
  const newest = { ...habit, id: 'b', createdAt: '2026-12-31T08:10:00Z', status: 'doing' }
  assert.equal(habitInstance([habit, newest, { ...newest, status: 'done', createdAt: '2026-12-31T09:00:00Z' },
    { ...newest, deletedAt: task.dueAt }], 'h').id, 'b')
  assert.equal(habitInstance([{ ...habit, status: 'done' }], 'h'), undefined)
  assert.equal(targetFor({ kind: 'count', targetCount: 8 }), 8)
  assert.equal(targetFor({ kind: 'daily', targetCount: 8 }), 1)
})

test('a postponed deadline preserves start, reminders, and recurrence; stale reads cannot roll back a newer row', () => {
  const original = { ...task, dueAt: '2026-03-07T14:30:00Z', startAt: '2026-03-07T14:00:00Z',
    timezone: 'America/New_York', recurrenceKind: 'weekly', reminderMode: 'offset', updatedAt: '2026-03-06T00:00:00Z' }
  assert.deepEqual(postponePatch(original, '2026-03-08', 'UTC'),
    { dueAt: '2026-03-08T13:30:00.000Z', expectedUpdatedAt: original.updatedAt })
  assert.deepEqual(postponePatch({ ...original, isAllDay: true }, '2026-03-08', 'UTC'),
    { dueAt: '2026-03-08T05:00:00.000Z', expectedUpdatedAt: original.updatedAt })
  assert.deepEqual(postponePatch({ ...original, calendarKey: 'local' }, '2026-03-08', 'UTC'), {})
  assert.deepEqual(postponePatch({ ...original, status: 'done' }, '2026-03-08', 'UTC'), {})
  assert.deepEqual(postponePatch(original, '2026-03-07', 'UTC'), {})
  const newer = { ...original, title: '调整', updatedAt: '2026-03-08T00:00:00Z' }
  assert.deepEqual(newestTasks([original], [newer]), [newer])
  assert.deepEqual(newestTasks([newer], [original]), [newer])
  assert.deepEqual(newestTasks([], [original]), [])
  assert.equal(newerVersion(original.updatedAt, newer.updatedAt), false)
  assert.equal(newerVersion('2026-03-08T08:00:00+08:00', newer.updatedAt), false)
  assert.equal(newerVersion('', newer.updatedAt), false)
  assert.equal(newerVersion(newer.updatedAt, original.updatedAt), true)
})

test('briefing forwards at most 20 local calendar summaries only while enabled and without private fields', () => {
  const event = { ...task, calendarKey: 'harmony:local:1', notes: 'private', outcomeId: 'hidden' }
  assert.equal(calendarBrief([event], day, stamp, false), null)
  const rows = [event, event, { ...event, calendarKey: 'android:local:2' },
    { ...event, calendarKey: 'harmony:local:2', status: 'canceled' },
    { ...event, calendarKey: 'harmony:local:3', startAt: '2026-12-31T16:00:00Z' },
    { ...event, calendarKey: 'harmony:local:4', startAt: '2026-12-30T16:00:00Z', title: '全天', isAllDay: true }]
  assert.deepEqual(calendarBrief(rows, day, stamp, true), { status: 'events', events: [
    { title: '全天', start: '2026-12-31', allDay: true }, { title: '准备材料', start: '14:20', allDay: false }
  ] })
  const many = Array.from({ length: 29 }, (_, i) => ({ ...event, title: 'a'.repeat(140), calendarKey: 'harmony:' + i }))
  const summary = calendarBrief(many, day, stamp, true)
  assert.equal(summary.events.length, 20)
  assert.equal(summary.events[0].title.length, 120)
})

test('thread undo expires and the model banner uses the headline route, independent of parsing', () => {
  const owner = { createdBy: 'agent', undoUntil: '2027-01-01T00:00:00Z' }
  const cutoff = Date.parse(owner.undoUntil)
  assert.equal(canUndoThread(owner, cutoff - 1), true)
  assert.equal(canUndoThread(owner, cutoff), false)
  assert.equal(canUndoThread({ ...owner, createdBy: 'user' }, cutoff - 1), false)
  const user = { llm: { providers: [{ id: 'p', apiKeySet: true, models: ['m'] }],
    routing: { default: { providerId: 'p', model: 'm' }, 'agent.headline': { providerId: 'p', model: 'bad' } } } }
  assert.equal(parseReady(user), true)
  assert.equal(parseReady(user, 'agent.headline'), false)
  assert.equal(upcomingDayLabel('纪念日', 0), '今天是 纪念日')
  assert.equal(upcomingDayLabel('纪念日', 3), '纪念日 · 3 天')
})

test('threads sort by signal urgency, deadline, activity and recency; Today & EnergyPad contracts hold', () => {
  const sorted = sortThreads([
    { id: 'quiet-low', name: '低活跃', ruleSignal: 'steady', openTaskCount: 1, completedLast7d: 0, updatedAt: '2026-12-20T00:00:00Z' },
    { id: 'up-late', name: '推进晚', ruleSignal: 'up', dueAt: '2026-12-30T00:00:00Z', openTaskCount: 5 },
    { id: 'alert-late', name: '告警晚', ruleSignal: 'alert', targetDate: '2026-12-29T00:00:00Z', openTaskCount: 1 },
    { id: 'alert-early', name: '告警早', ruleSignal: 'alert', targetDate: '2026-12-27T00:00:00Z', openTaskCount: 1 },
    { id: 'up-early', name: '推进早', ruleSignal: 'up', dueAt: '2026-12-28T00:00:00Z', openTaskCount: 2 },
    { id: 'quiet-high', name: '高活跃', ruleSignal: 'steady', openTaskCount: 4, completedLast7d: 3, updatedAt: '2026-12-21T00:00:00Z' }
  ])
  assert.deepEqual(sorted.map(item => item.id), ['alert-early', 'alert-late', 'up-early', 'up-late', 'quiet-high', 'quiet-low'])

  const todayView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Today.ets', import.meta.url), 'utf8')
  assert.match(todayView, /@StorageProp\('vital_foreground'\) @Watch\('onForegroundChange'\) appForeground: boolean = true/)
  assert.match(todayView, /@State private pendingHabitIds: string\[\] = \[\]/)
  assert.doesNotMatch(todayView, /pendingHabitId:/)
  assert.doesNotMatch(todayView, /\/agent\/executions\?limit=1/)
  assert.match(todayView, /private async pollExecutions[\s\S]*?\/agent\/executions\?days=1/)
  const tickBody = todayView.slice(todayView.indexOf('private async tick('), todayView.indexOf('private toggle('))
  assert.doesNotMatch(tickBody, /await this\.load\(\)/)
  assert.match(todayView, /type: ProgressType\.Ring/)
  assert.match(todayView, /建立你的每日小习惯/)
  assert.match(todayView, /用线程串联持续推进的目标/)
  assert.match(todayView, /\.bindSheet\(\$\$this\.newThreadOpen, this\.newThreadSheet\(\), \{\s*detents: \[SheetSize\.FIT_CONTENT\]/)
  assert.match(todayView, /VSkeletonRows\(\{ count: 4, compact: true \}\)/)
  assert.match(todayView, /weather\.autoTried/)
  assert.match(todayView, /weatherStatus === 'loading'/)
  assert.match(todayView, /weatherStatus === 'unavailable'/)
  assert.match(todayView, /weatherStatus === 'ready'/)
  assert.match(todayView, /device\.calendarAvailable\(\)/)
  assert.match(todayView, /device\.useCalendar\(true\)/)
  assert.match(todayView, /createCoalescedRunner\(\)/)
  assert.match(todayView, /api\.getShared\('\/habits'\)/)

  const cardsView = readFileSync(new URL('../entry/src/main/ets/features/tasks/TodayCards.ets', import.meta.url), 'utf8')
  const energySave = cardsView.slice(cardsView.indexOf('private async save('), cardsView.indexOf('private latestMeta('))
  assert.doesNotMatch(energySave, /await this\.load\(\)/)
  assert.match(energySave, /this\.logs = \[entry\]\.concat/)
})

test('Today integrates TextReader briefing and Schedule adapts to foldable hover posture', () => {
  const todayView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Today.ets', import.meta.url), 'utf8')
  assert.match(todayView, /import \{ readerSpeech \} from '\.\.\/\.\.\/core\/ReaderSpeech'/)
  assert.match(todayView, /'vital-today-'/)
  assert.match(todayView, /readerSpeech\.speak\(this\.getUIContext\(\)\.getHostContext\(\), id, '今日速览', 'Vital', script\)/)
  assert.match(todayView, /readerSpeech\.stop\(\)/)
  assert.match(todayView, /readerSpeech\.isPlaying\(/)
  assert.match(todayView, /this\.speaking \? '停止' : '听简报'/)

  const scheduleView = readFileSync(new URL('../entry/src/main/ets/features/tasks/Schedule.ets', import.meta.url), 'utf8')
  assert.match(scheduleView, /import \{ HoverState, emptyHover \} from '\.\.\/\.\.\/core\/NativeBridge'/)
  assert.match(scheduleView, /@StorageProp\('vital\.hover'\) private hover: HoverState = emptyHover\(\)/)
  assert.match(scheduleView, /this\.hover\.active && !this\.draft/)
  assert.match(scheduleView, /this\.hover\.topHeight/)
  assert.match(scheduleView, /this\.hover\.creaseHeight/)
  assert.match(scheduleView, /label: '新建日程'/)
  assert.match(scheduleView, /label: '回到今天'/)
  assert.match(scheduleView, /label: '切换视图'/)
})
