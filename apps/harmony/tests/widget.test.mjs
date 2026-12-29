import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import {
  applyOptimisticComplete,
  buildCalendarCells,
  buildWidgetSnapshot,
  dimensionName,
  emptyWidgetSnapshot,
  parseWidgetAction,
  toFormPayload
} from '../entry/src/main/ets/widgets/WidgetModel.ts'

const root = new URL('../entry/src/main/', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8')

test('widget snapshot prioritizes overdue, priority, and due time while tracking progress and habits', () => {
  const zone = 'Asia/Shanghai'
  const today = '2026-12-27'
  const todayTasks = [
    { id: 't1', title: '普通晚间阅读', status: 'todo', priority: 3, dueAt: '2026-12-27T12:00:00.000Z' },
    { id: 't2', title: '昨天遗留事项', status: 'todo', priority: 2, dueAt: '2026-12-26T04:00:00.000Z' },
    { id: 't3', title: '紧急发布检查', status: 'doing', priority: 0, dueAt: '2026-12-27T01:30:00.000Z' },
    { id: 't4', title: '已完成任务', status: 'done', priority: 1, dueAt: '2026-12-27T02:00:00.000Z' },
    { id: 't5', title: '已放弃任务', status: 'canceled', priority: 0, dueAt: '2026-12-27T03:00:00.000Z' },
    { id: 'h1-inst', title: '早起喝水', habitId: 'h1', status: 'done', dueAt: '2026-12-27T01:00:00.000Z' },
    { id: 'h2-inst', title: '夜跑', habitId: 'h2', status: 'todo', dueAt: '2026-12-27T13:00:00.000Z' }
  ]
  const habits = [
    { id: 'h1', name: '早起喝水', active: true },
    { id: 'h2', name: '夜跑', active: true },
    { id: 'h3', name: '停用习惯', active: false }
  ]

  const snap = buildWidgetSnapshot(todayTasks, todayTasks, habits, zone, 1, 2, today)
  assert.equal(snap.signedIn, true)
  assert.equal(snap.monthLabel, '2026年12月')
  assert.equal(snap.dayNum, '27')
  assert.equal(snap.dateShort, '12月27日')
  assert.equal(snap.weekdayLabel, '周日')
  assert.equal(snap.todoCount, 3)
  assert.equal(snap.tasks.find(t => t.id === 't3').inProgress, true)
  assert.equal(snap.doneCount, 2)
  assert.equal(snap.totalCount, 5)
  assert.equal(snap.progressPercent, 40)
  assert.equal(snap.habitDone, 1)
  assert.equal(snap.habitTotal, 2)
  assert.deepEqual(snap.tasks.map(t => t.id), ['t2', 't3', 't1'])
  assert.equal(snap.tasks[0].overdue, true)
  assert.equal(snap.tasks[0].time, '昨天')
  assert.equal(snap.tasks[1].inProgress, true)
  assert.equal(snap.tasks[1].time, '09:30')

  const after = applyOptimisticComplete(snap, 't3')
  assert.equal(after.todoCount, 2)
  assert.equal(after.doneCount, 3)
  assert.equal(after.progressPercent, 60)
  assert.deepEqual(after.tasks.map(t => t.id), ['t2', 't1'])
})

test('calendar cells align with firstWeekday and mark active task dates in local timezone', () => {
  const zone = 'Asia/Shanghai'
  const today = '2026-12-27'
  const tasks = [
    { id: 'a', title: '周日事项', status: 'todo', dueAt: '2026-12-27T02:00:00.000Z' },
    { id: 'b', title: '元旦前夕', status: 'todo', dueAt: '2026-12-30T16:30:00.000Z' }, // 2026-12-31 00:30 in Shanghai
    { id: 'c', title: '已完成不标点', status: 'done', dueAt: '2026-12-28T02:00:00.000Z' }
  ]
  const cells = buildCalendarCells(today, 1, tasks, zone)
  assert.equal(cells.length, 35)
  assert.equal(cells[0].day, '2026-11-30')
  assert.equal(cells[0].inMonth, false)
  const todayCell = cells.find(c => c.day === '2026-12-27')
  assert.ok(todayCell && todayCell.isToday && todayCell.hasTask)
  const dec31 = cells.find(c => c.day === '2026-12-31')
  assert.ok(dec31 && dec31.hasTask && dec31.inMonth)
  const dec28 = cells.find(c => c.day === '2026-12-28')
  assert.ok(dec28 && !dec28.hasTask)
})

test('widget router action parser accepts valid routes and rejects malformed targets', () => {
  const uuid = '12345678-1234-4123-8123-123456789abc'
  assert.deepEqual(parseWidgetAction(JSON.stringify({ route: 'quick' })), { route: 'today', id: '', quick: true })
  assert.deepEqual(parseWidgetAction(JSON.stringify({ route: 'task', id: uuid })), { route: 'task', id: uuid, quick: false })
  assert.deepEqual(parseWidgetAction(JSON.stringify({ route: 'schedule' })), { route: 'schedule', id: '', quick: false })
  assert.deepEqual(parseWidgetAction(JSON.stringify({ route: 'capture' })), { route: 'capture', id: '', quick: false })
  assert.equal(parseWidgetAction(JSON.stringify({ route: 'task', id: 'not-a-uuid' })), null)
  assert.equal(parseWidgetAction(JSON.stringify({ route: 'unknown' })), null)
  assert.equal(parseWidgetAction('not-json'), null)

  assert.equal(dimensionName(2), '2*2')
  assert.equal(dimensionName(3), '2*4')
  assert.equal(dimensionName(4), '4*4')
  assert.equal(dimensionName('2*4'), '2*4')
  const payload = toFormPayload(emptyWidgetSnapshot(false, 'Asia/Shanghai', 1, '2026-12-27'), '2*2')
  assert.equal(payload.dimension, '2*2')
  assert.equal(payload.signedIn, false)
})

test('form_config, module.json5, and ArkTS card pages satisfy HarmonyOS widget contracts', () => {
  const mod = JSON.parse(read('module.json5')).module
  const formExt = (mod.extensionAbilities || []).find(item => item.type === 'form')
  assert.ok(formExt, 'Missing form extensionAbility in module.json5')
  assert.equal(formExt.name, 'VitalFormAbility')
  assert.equal(formExt.srcEntry, './ets/widgets/VitalFormAbility.ets')
  assert.ok(formExt.metadata.some(m => m.name === 'ohos.extension.form' && m.resource === '$profile:form_config'))

  const config = JSON.parse(read('resources/base/profile/form_config.json'))
  assert.equal(config.forms.length, 3)
  assert.equal(config.forms.filter(f => f.isDefault).length, 1)

  const strings = new Set(JSON.parse(read('resources/base/element/string.json')).string.map(s => s.name))
  for (const form of config.forms) {
    assert.equal(form.uiSyntax, 'arkts')
    assert.equal(form.colorMode, 'auto')
    assert.equal(form.isDynamic, true)
    assert.ok(form.supportDimensions.includes(form.defaultDimension), form.name)
    assert.ok(strings.has(form.displayName.replace('$string:', '')), form.displayName)
    assert.ok(strings.has(form.description.replace('$string:', '')), form.description)
    const src = read(form.src.replace('./', ''))
    assert.doesNotMatch(src, /SymbolGlyph/, form.src + ' must not use SymbolGlyph in ArkTS Form cards')
    assert.match(src, /postCardAction\(/, form.src + ' must support card interactions')
    assert.match(src, /@Entry\(/, form.src + ' must bind LocalStorage')
  }
})

test('WidgetStore keeps cross-process cache invalidation, skips idle refreshes and protects optimistic completions', () => {
  const store = read('ets/widgets/WidgetStore.ets')
  assert.match(store, /preferences\.removePreferencesFromCacheSync\(context,\s*\{\s*name:\s*name\s*\}\)/)
  assert.match(store, /async function activeForms\(/)
  assert.match(store, /formProvider\.getPublishedRunningFormInfos\(\)/)
  assert.match(store, /if \(!Object\.keys\(map\)\.length \|\| version !== refreshVersion\)/)
  assert.match(store, /let completing: number = 0/)
  assert.match(store, /if \(!current\(context, owner, client, version\)\) return readWidgetSnapshot\(context\)/)
  assert.match(store, /num\(client\.user,\s*'weekStartsOn',\s*num\(obj\(client\.user,\s*'preferences'\),\s*'firstWeekday',\s*1\)\)/)
  assert.match(store, /rows\(results\[1\],\s*'instances'\)/)
  assert.match(store, /vLog\.warn\(/)
})

test('calendar cells and widget snapshot support /tasks/calendar instances with occurrenceAt, endsAt and taskId', () => {
  const zone = 'Asia/Shanghai'
  const today = '2026-12-27'
  const instances = [
    { taskId: 'inst-1', title: '日程会议', status: 'todo', priority: 1, occurrenceAt: '2026-12-27T01:30:00.000Z', endsAt: '2026-12-27T02:30:00.000Z' },
    { taskId: 'inst-2', title: '跨零点前夕', status: 'todo', priority: 2, occurrenceAt: '2026-12-30T16:30:00.000Z', endsAt: null },
    { taskId: 'inst-3', title: '全天事件', status: 'todo', isAllDay: true, occurrenceAt: '2026-12-28T16:00:00.000Z', endsAt: '2026-12-29T16:00:00.000Z' },
    { taskId: 'inst-4', title: '已完成实例', status: 'done', occurrenceAt: '2026-12-25T02:00:00.000Z', endsAt: null }
  ]
  const cells = buildCalendarCells(today, 0, instances, zone)
  assert.equal(cells[0].day, '2026-11-29')
  assert.ok(cells.find(c => c.day === '2026-12-27')?.hasTask)
  assert.ok(cells.find(c => c.day === '2026-12-31')?.hasTask)
  assert.ok(cells.find(c => c.day === '2026-12-29')?.hasTask)
  // Exclusive midnight endsAt (2026-12-30 00:00 CST) should not pollute Dec 30.
  assert.equal(cells.find(c => c.day === '2026-12-30')?.hasTask, false)
  assert.equal(cells.find(c => c.day === '2026-12-25')?.hasTask, false)

  const snap = buildWidgetSnapshot([], instances, [], zone, 0, 0, today)
  assert.deepEqual(snap.weekdays, ['日', '一', '二', '三', '四', '五', '六'])
  assert.equal(snap.schedule.length, 1)
  assert.equal(snap.schedule[0].id, 'inst-1')
  assert.equal(snap.schedule[0].title, '日程会议')
})
