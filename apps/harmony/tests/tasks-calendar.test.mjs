import test from 'node:test'
import assert from 'node:assert/strict'
import { adjustDraft, calendarPatch, draftMinutes, shiftBlock } from '../entry/src/main/ets/features/tasks/Model.ts'
import { Block, dragDay, dragMinutes, firstColumn, monthPreview, monthRows, place, quarterAt, visibleDays, weekdayShift } from '../entry/src/main/ets/features/tasks/Calendar.ts'

test('the interval slider can move and resize drafts without crossing midnight or either edge', () => {
  const a = '2026-12-31T09:00'
  const b = '2026-12-31T10:00'
  assert.deepEqual(adjustDraft(a, b, 0, 602), ['2026-12-31T09:45', b])
  assert.deepEqual(adjustDraft(a, b, 2, 300), [a, '2026-12-31T09:15'])
  assert.deepEqual(adjustDraft(a, b, 1, 1432), ['2026-12-31T23:00', '2027-01-01T00:00'])
  assert.deepEqual(draftMinutes('2026-12-31T23:45', '2027-01-01T00:00'), [1425, 1440])
  assert.deepEqual(draftMinutes(a, '2027-01-01T00:15'), [])
  assert.deepEqual(draftMinutes(a, '2026-12-31T09:21'), [])
})

test('single tap and drag share a quarter-hour anchor, including the final slot', () => {
  assert.equal(quarterAt(0, -0.001, 72), 0)
  assert.equal(quarterAt(9, 17.99, 72), 540)
  assert.equal(quarterAt(9, 18, 72), 555)
  assert.equal(quarterAt(23, 72, 72), 1425)
})

test('window changes preserve the selected weekday and never leave a partial left column', () => {
  for (const width of [280, 320, 360, 410, 480, 540, 840, 1280]) {
    const count = visibleDays(width)
    assert.ok((width - 64) / count - 1 >= 44)
    for (let day = 0; day <= 6; day++) {
      const first = firstColumn(day, count)
      assert.ok(first >= 0 && first + count <= 7)
      assert.ok(first <= day && day < first + count)
    }
  }
  assert.equal(visibleDays(540), 7)
})

test('month drags move in two dimensions and clamp at each edge, week drags stay in their row', () => {
  const pitches = [54, 147, 85, 54, 54, 54]
  assert.equal(dragDay(5, 46, 46, 54, pitches), 13)
  assert.equal(dragDay(8, 46, -120, -220, pitches), 0)
  assert.equal(dragDay(33, 46, 500, 500, pitches), 41)
  assert.equal(dragDay(6, 85, 86, 150), 6)
  assert.equal(dragDay(6, 85, -178, 150), 4)
  assert.equal(dragDay(8, 46, 0, 88, pitches), 8)
  assert.equal(dragDay(8, 46, 0, 88, pitches, 92), 15)
})

test('month previews reserve a more row only if needed, keep habits last and preserve collision lanes', () => {
  const day = '2026-12-26'
  const items = place([
    { isAllDay: true, title: 'daily', habitId: 'h', occurrenceAt: day + 'T00:00' },
    { isAllDay: true, title: 'day', occurrenceAt: day + 'T00:00' },
    { title: 'morning', occurrenceAt: day + 'T07:30' },
    { title: 'evening', occurrenceAt: day + 'T18:00' }
  ], [day], stamp => stamp)
  assert.deepEqual(monthRows([day], items), [147, 54, 54, 54, 54, 54])
  assert.deepEqual(monthPreview(items.slice(0, 3)).map(item => item.row.title), ['day', 'morning', 'daily'])
  assert.deepEqual(monthPreview(items).map(item => item.row.title), ['day', 'morning'])
  assert.deepEqual(items.map(item => item.row.title), ['daily', 'day', 'morning', 'evening'])
})

test('dragging past the fold stays in visible weekday columns, even between snap points', () => {
  assert.equal(weekdayShift(5, 550, 85, 340, 3), 1)
  assert.equal(weekdayShift(5, -550, 85, 340, 3), -1)
  assert.equal(weekdayShift(1, -280, 92, 0, 7), -1)
  assert.equal(weekdayShift(4, 620, 92, 0, 7), 2)
  assert.equal(weekdayShift(4, 600, 92, 92 * 2.3, 3), 1)
  assert.equal(weekdayShift(0, 190, 240, 0, 1), 0)
  assert.equal(weekdayShift(3, 200, 80, 80 * 4, 3), 0)
})

test('dragging a block preserves the grab minute; resizing snaps to a quarter and enforces a real minimum', () => {
  const block = new Block('2026-12-26', {}, 547, 604)
  assert.equal(dragMinutes(block, 59, '', true, true), 60)
  assert.equal(dragMinutes(block, -550, '', true, true), -540)
  assert.equal(dragMinutes(block, 100, 'start', true, true) + block.start, 585)
  assert.equal(dragMinutes(block, -115, 'end', true, true) + block.until, 570)
  assert.equal(dragMinutes(block, 25, 'end', true, false), 0)
  assert.equal(dragMinutes(block, -18, 'start', false, true), 0)
  const short = new Block('2026-12-26', {}, 570, 585)
  assert.equal(dragMinutes(short, 15, 'end', true, true), 15)
  const late = new Block('2026-12-26', {}, 1400, 1440)
  assert.equal(dragMinutes(late, 35, 'end', true, true), 0)
  assert.equal(dragMinutes(late, 60, '', true, true), 30)
})

test('moving all endpoints preserves sub-minute precision over DST; resizing keeps the other endpoint untouched', () => {
  const start = '2026-03-07T14:07:19.400Z'
  const due = '2026-03-07T15:00:23.556Z'
  const wall = 'America/New_York'
  const moved = shiftBlock(start, due, '2026-03-07', wall, 1, 45, '')
  assert.deepEqual(moved, ['2026-03-08T13:52:19.400Z', '2026-03-08T14:45:23.556Z'])
  const edited = shiftBlock(start, due, '2026-03-07', wall, 0, 15, 'end')
  assert.deepEqual(edited, [start, '2026-03-07T15:15:00.000Z'])
  const row = { startAt: start, dueAt: due, updatedAt: 'v1' }
  assert.deepEqual(calendarPatch(row, [start, due], edited[0], edited[1], false, wall),
    { dueAt: edited[1], expectedUpdatedAt: 'v1' })
  assert.deepEqual(calendarPatch(row, [start, due], start, due, false, wall), {})
  assert.deepEqual(shiftBlock('2026-03-07T23:15:00Z', '2026-03-08T00:00:00Z', '2026-03-07',
    'UTC', 0, -15, 'end'), ['2026-03-07T23:15:00.000Z', '2026-03-07T23:45:00.000Z'])
})

test('rescheduling a deadline-only point never invents a start; calendar mirrors remain protected', () => {
  const due = '2026-09-01T10:00:00Z'
  const later = '2026-09-01T11:00:00Z'
  const row = { dueAt: due, startAt: null }
  assert.deepEqual(calendarPatch(row, [due, due], later, later, false, 'UTC'), { dueAt: later })
  assert.deepEqual(calendarPatch({ startAt: due }, [due, due], later, later, false, 'UTC'), { startAt: later })
  assert.deepEqual(calendarPatch(row, [due, due], due, later, false, 'UTC'), { startAt: due, dueAt: later })
  assert.throws(() => calendarPatch({ ...row, calendarKey: 'mirror' }, [due, due], later, later, false, 'UTC'))
})
