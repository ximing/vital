import test from 'node:test'
import assert from 'node:assert/strict'
import {
  atZone, calendarDays, calendarPath, compose, editorBody, localStamp, onDay, openToday,
  ordered, overdue, quickCreate, shiftPeriod, TaskFields
} from '../entry/src/main/ets/features/tasks/Model.ts'

test('calendar uses account midnight, custom first weekday and inclusive DST windows', () => {
  const week = calendarDays('2026-03-08', 'week', 1)
  assert.equal(week[0], '2026-03-02')
  assert.equal(week[6], '2026-03-08')
  const month = calendarDays('2026-03-30', 'month', 0)
  assert.equal(month.length, 42)
  assert.equal(month[0], '2026-03-01')
  assert.equal(shiftPeriod('2024-03-31', 'month', -1), '2024-02-29')
  const query = new URL(calendarPath(week, 'America/New_York'), 'https://local.example').searchParams
  assert.equal(query.get('from'), '2026-03-02T05:00:00.000Z')
  assert.equal(query.get('to'), '2026-03-09T03:59:59.999Z')
  assert.throws(() => atZone('2026-03-08T02:15', 'America/New_York'))
  assert.equal(onDay('2026-03-08', 1440, 'Asia/Shanghai'), '2026-03-08T16:00:00.000Z')
  assert.equal(localStamp(onDay('2026-01-01', -15, 'UTC'), 'UTC'), '2025-12-31T23:45')
})

test('quick create maps a smart list to its real inbox and picks one date representation', () => {
  const body = compose('  跑步  ', 'inbox-id', 'smart:today', 'UTC', '2026-01-02', false, 0)
  assert.deepEqual(body, { title: '跑步', listId: 'inbox-id', timezone: 'UTC', dueYmd: '2026-01-02', isAllDay: true, priority: 0 })
  assert.throws(() => compose('x', 'smart:today', 'smart:today', 'UTC', '', false, -1))
  assert.deepEqual(compose('晚上读书', 'id', 'smart:inbox', 'UTC', '', true, -1),
    { text:'晚上读书', smartListId:'smart:inbox', listId:'id', timezone:'UTC' })
})

test('explicit choices override smart parsing without overwriting the chosen date, tags or priority', () => {
  const typed = quickCreate('test', 'id', 'smart:today', 'Asia/Shanghai', '2026-04-04',
    '2026-04-05T12:30', false, ['tag'], 0, true)
  assert.equal(typed.dueAt, '2026-04-05T04:30:00.000Z')
  assert.equal(typed.priority, 0)
  assert.equal(typed.dueYmd, undefined)
  assert.equal(typed.text, undefined)
  assert.equal(typed.title, 'test')
  assert.deepEqual(typed.tagIds, ['tag'])
  const unscheduled = quickCreate('none','id','smart:today','UTC','2026-05-05','',true,[],1,true)
  assert.equal(unscheduled.dueYmd, undefined)
  assert.equal(unscheduled.dueAt, undefined)
  assert.equal(unscheduled.text, undefined)
  const parsed = quickCreate('parse','id','smart:today','UTC','2026-05-05','preset',true,[],1,true)
  assert.equal(parsed.dueYmd, '2026-05-05')
  assert.equal(parsed.text, 'parse')
})

test('recurrence writes use exactly one server representation, even when clearing a rule', () => {
  const base = {id:'existing', listId:'in', title:'task', dueAt:'2026-04-05T04:30:00.000Z'}
  const f = new TaskFields(base, 'UTC')
  f.repeat = 'weekly'
  assert.deepEqual(editorBody(f,base), {recurrenceKind:'weekly'})
  assert.equal(Object.hasOwn(editorBody(f,{}), 'recurrence'), false)
  f.repeat = ''
  assert.deepEqual(editorBody(f,{...base,recurrenceKind:'weekly'}), {recurrenceKind:null})
  assert.deepEqual(editorBody(f,{...base,recurrence:'FREQ=WEEKLY'}), {recurrence:null})
  f.due = ''
  f.repeat = 'weekends'
  assert.throws(() => editorBody(f, base))
})

test('edits are sparse and leave custom recurrence and remote fields alone', () => {
  const row = { id:'id', listId:'in', title:'标题', status:'done', completionId:'c', timezone:'Asia/Shanghai',
    dueAt:'2026-01-01T16:00:47.000Z', recurrence:'FREQ=WEEKLY;INTERVAL=2', isAllDay:false }
  const f = new TaskFields(row, 'UTC')
  assert.equal(f.due, '2026-01-02T00:00')
  assert.deepEqual(editorBody(f, row), {})
  f.notes = '草稿'
  assert.deepEqual(editorBody(f, row), {notes:'草稿'})
  f.start = '2026-01-03T11:00'
  assert.throws(() => editorBody(f, row))
  f.due = '2026-01-03T12:00'
  f.reminder = '15'
  const changed = editorBody(f, row)
  assert.equal(changed.dueAt, '2026-01-03T04:00:00.000Z')
  assert.equal(changed.reminderMode, 'offset')
  assert.equal(changed.reminderOffsetMinutes, 15)
  assert.deepEqual(editorBody(f, {...row, calendarKey:'harmony:x'}), {notes:'草稿'})
})

test('today includes locally due tasks and starts today, excluding canceled tasks', () => {
  const row = {status:'todo', id:'t', dueAt:'2026-01-01T16:00:00Z'}
  assert.equal(openToday(row, '2026-01-01', 'Asia/Shanghai'), false)
  assert.equal(openToday({...row, startAt:'2026-01-01T14:00:00Z'}, '2026-01-01', 'Asia/Shanghai'), true)
  assert.equal(openToday({...row,status:'canceled'}, '2026-01-02', 'Asia/Shanghai'), false)
  assert.equal(overdue(row, 'Asia/Shanghai', new Date('2026-01-02T15:59Z')), false)
  const tasks = [{id:'c', parentId:'a', title:'B'}, {id:'a',title:'A'}, {id:'b',title:'Z',pinned:true}]
  assert.deepEqual(ordered(tasks, 'title', true, 'UTC').map(t => t.id), ['b','a','c'])
})

import { nearestHoliday, condition } from '../entry/src/main/ets/features/tasks/Briefing.ts'

test('statutory holiday ties, displaced Mid-Autumn dates and year rollover', () => {
  assert.equal(nearestHoliday('2020-10-01'), '10-01  ·  国庆节')
  assert.equal(nearestHoliday('2025-10-02'), '10-06  ·  中秋节')
  assert.equal(nearestHoliday('2026-12-31'), '01-01  ·  元旦')
  assert.equal(condition(75), '雪')
  assert.equal(condition(61), '雨')
})

import { dragSpan, place } from '../entry/src/main/ets/features/tasks/Calendar.ts'

test('duration drag covers both quarter-hour slots and clamps at midnight', () => {
  assert.deepEqual(dragSpan(645, 30), [645, 690])
  assert.deepEqual(dragSpan(645, -30), [615, 660])
  assert.deepEqual(dragSpan(1425, 600), [1425, 1440])
  assert.deepEqual(dragSpan(15, -90), [0, 30])
})

test('calendar clips cross-midnight blocks and separates only overlapping visual lanes', () => {
  const result = place([
    { occurrenceAt:'2026-04-04T23:00', endsAt:'2026-04-05T02:00' },
    { occurrenceAt:'2026-04-05T01:00', endsAt:'2026-04-05T02:30' },
    { occurrenceAt:'2026-04-05T02:30', endsAt:'2026-04-06T00:00' },
    { occurrenceAt:'2026-04-06T09:00', endsAt:null }
  ], ['2026-04-04','2026-04-05','2026-04-06'], s=>s)
  assert.equal(result[4].until, 540)
  assert.deepEqual(result.map(b=>[b.start,b.end,b.lane,b.lanes]), [
    [1380,1440,0,1], [0,120,0,2], [60,150,1,2], [150,1440,0,1], [540,570,0,1]
  ])
})
