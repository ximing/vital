import test from 'node:test'
import assert from 'node:assert/strict'
import { adjustDraft, draftMinutes } from '../entry/src/main/ets/features/tasks/Model.ts'
import { dragDay, firstColumn, monthPreview, monthRows, place, quarterAt, visibleDays } from '../entry/src/main/ets/features/tasks/Calendar.ts'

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
