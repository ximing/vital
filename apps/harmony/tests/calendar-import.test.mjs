import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { atZone } from '../entry/src/main/ets/features/tasks/Model.ts'
import { CALENDAR_BYTES, importPayload, parseCalendar, unfoldCalendar } from '../entry/src/main/ets/features/personal/CalendarFile.ts'

const digest = value => createHash('sha256').update(value).digest('hex')
const day = '2026-03-07'
const zone = 'Asia/Shanghai'
const user = 'test-owner'
const calendar = (...rows) => ['BEGIN:VCALENDAR', 'VERSION:2.0', ...rows, 'END:VCALENDAR', ''].join('\r\n')
const event = (uid, ...fields) => ['BEGIN:VEVENT', 'UID:' + uid, 'SUMMARY:准备材料', ...fields, 'END:VEVENT'].join('\r\n')
const parse = (source, tz = zone, owner = user) => {
  const bytes = unfoldCalendar(new TextEncoder().encode(source))
  return parseCalendar(new TextDecoder().decode(bytes), owner, day, tz, atZone, digest)
}
const body = preview => importPayload(preview, preview.owner, preview.day, preview.zone)
const meeting = event('work@example.org', 'DTSTART;TZID="Asia/Tokyo":20260307T091007', 'DTEND;TZID=Asia/Tokyo:20260307T101008')
const block = event('other', 'DTSTART:20260308T182000Z', 'DTEND:20260309T031000Z')

test('calendar file handles UTF-8 folds, escaped text and nested alarms without uploading document metadata', () => {
  const text = '\ufeff' + calendar('X-WR-CALNAME:private-calendar', 'BEGIN:VEVENT', 'UID:uid@example.org',
    'DTSTART:20260310T223007', 'DTEND:20260311T020039', 'SUMMARY;ALTREP="cid:note":上海\\, 明天\\; 出发',
    ' \\\\下行\\n第', '\t二行', 'DESCRIPTION:private-description', 'ATTENDEE:private-address',
    'BEGIN:VALARM', 'SUMMARY:alarm', 'END:VALARM', 'END:VEVENT')
  const preview = parse(text)
  const data = body(preview)
  assert.equal(data.events[0].title, '上海, 明天; 出发\\下行 第二行')
  assert.equal(data.events[0].start, '2026-03-10T14:30:07.000Z')
  assert.equal(data.events[0].end, '2026-03-10T18:00:39.000Z')
  assert.doesNotMatch(JSON.stringify(data), /private-|uid@example|alarm|test-owner/)
  const split = Buffer.from('分')
  assert.equal(new TextDecoder().decode(unfoldCalendar(Buffer.concat([
    split.subarray(0, 1), Buffer.from('\r\n '), split.subarray(1)
  ]))), '分')
})

test('file time conversion uses IANA zones, UTC, account floating time and the eight local dates', () => {
  const parsed = parse(calendar(block, meeting, event('left', 'DTSTART:20260306T160000Z'),
    event('before', 'DTSTART:20260306T155959Z'), event('last', 'DTSTART:20260314T155959Z'),
    event('right', 'DTSTART:20260314T160000Z')))
  assert.equal(parsed.outside, 2)
  assert.equal(parsed.windowStart, '2026-03-06T16:00:00.000Z')
  assert.equal(parsed.windowEnd, '2026-03-14T16:00:00.000Z')
  assert.deepEqual(parsed.events.map(item => item.start), [
    parsed.windowStart, '2026-03-07T00:10:07.000Z', '2026-03-08T18:20:00.000Z', '2026-03-14T15:59:59.000Z'
  ])
  assert.equal(parsed.events[0].end, null)
  assert.equal(parsed.events[1].end, '2026-03-07T01:10:08.000Z')
  assert.equal(parsed.events[2].end, '2026-03-09T03:10:00.000Z')
})

test('all-day dates use exclusive DTEND and the next local midnight even across daylight saving', () => {
  const parsed = parse(calendar(
    event('span', 'DTSTART;VALUE=DATE:20260307', 'DTEND;VALUE=DATE:20260311'),
    event('day', 'DTSTART;VALUE=DATE:20260308')
  ), 'America/New_York')
  assert.equal(parsed.windowEnd, '2026-03-15T04:00:00.000Z')
  assert.ok(parsed.events.every(row => row.allDay))
  assert.equal(parsed.events[0].end, '2026-03-11T04:00:00.000Z')
  assert.equal(parsed.events[1].start, '2026-03-08T05:00:00.000Z')
  assert.equal(parsed.events[1].end, '2026-03-09T04:00:00.000Z')
})

test('recurrence, exceptions, cancellations and unsupported items are counted and never guess a timezone', () => {
  const parsed = parse(calendar('BEGIN:VTIMEZONE', 'TZID:Unknown', 'END:VTIMEZONE',
    event('a', 'RRULE:FREQ=WEEKLY', 'DTSTART:20260307T021500Z'),
    event('a', 'RECURRENCE-ID:20260307T021500Z', 'DTSTART:20260308T041500Z'),
    event('b', 'RDATE:20260310T080000Z'), event('c', 'EXDATE:20260310T080000Z'),
    event('skip', 'STATUS:CANCELLED'), event('other', 'DTSTART;TZID=Custom/Unknown:20260308T123000'),
    event('gap', 'DTSTART;TZID=America/New_York:20260308T023000'),
    event('duration', 'DTSTART:20260307T021500Z', 'DURATION:PT15M'), event('', 'DTSTART:20260307T021500Z'),
    'BEGIN:VTODO', 'SUMMARY:task', 'END:VTODO'))
  assert.equal(parsed.recurring, 4)
  assert.equal(parsed.cancelled, 1)
  assert.equal(parsed.unsupported, 5)
  assert.equal(parsed.events.length, 0)
  assert.throws(() => body(parsed), /没有可导入/)
})

test('repeat imports use opaque account-scoped stable keys isolated from auto-sync, omissions and unrelated calendars', () => {
  const first = body(parse(calendar(meeting, block)))
  const reordered = parse(calendar(block, meeting, meeting))
  assert.equal(reordered.duplicate, 1)
  assert.deepEqual(body(reordered), first)
  assert.equal(first.source, 'harmony')
  assert.match(first.installationId, /^[a-f0-9]{8}-[a-f0-9]{4}-8[a-f0-9]{3}-a[a-f0-9]{3}-[a-f0-9]{12}$/)
  for (const row of first.events) {
    assert.ok(row.key.startsWith('harmony:' + first.installationId + ':ics:'))
    assert.ok(row.key.length <= 200)
  }
  const moved = body(parse(calendar(meeting.replace('准备材料', '新标题').replace('091007', '090109'), block)))
  assert.equal(moved.installationId, first.installationId)
  assert.equal(moved.events[0].key, first.events[0].key)
  for (const other of [parse(calendar(block)), parse(calendar(block, meeting.replace('work', 'play'))),
    parse(calendar(block, meeting), zone, 'another-user'), parse(calendar(block, meeting.replace('DTSTART', 'RRULE')))]) {
    assert.notEqual(other.installationId, first.installationId)
    assert.ok(other.events.every(row => !row.key.startsWith('harmony:' + first.installationId + ':')))
  }
})

test('an unavailable or faulty digest provider cannot produce duplicate UI keys or a partial import', () => {
  for (const faulty of [() => '', () => '0'.repeat(64), input => digest(input).slice(0, 32),
    input => input.startsWith('vital.ics.batch') ? '' : digest(input)]) {
    assert.throws(() => parseCalendar(calendar(meeting, block), user, day, zone, atZone, faulty), /标识/)
  }
})

test('preview for an old user, timezone or date cannot be posted', () => {
  const preview = parse(calendar(meeting))
  assert.throws(() => importPayload(preview, 'changed', day, zone), /重新选择/)
  assert.throws(() => importPayload(preview, user, '2026-03-08', zone), /重新选择/)
  assert.throws(() => importPayload(preview, user, day, 'UTC'), /重新选择/)
})

test('damaged files and conflicting entries abort the whole batch even when one event is valid', () => {
  const bad = [
    'END:VEVENT', 'malformed', 'BEGIN:VEVENT', event('time', 'DTSTART:20260230T000000Z'),
    event('end', 'DTSTART:20260307T091500Z', 'DTEND:20260307T091400Z'),
    event('shape', 'DTSTART:20260307T091500Z', 'DTEND;VALUE=DATE:20260310'),
    event('zone', 'DTSTART;TZID=Asia/Tokyo:20260307T091500Z'),
    event('duplicate', 'DTSTART:20260307T091500Z', 'DTSTART:20260307T101000Z'),
    event('empty'), meeting.replace('准备材料', '不同版本'), 'METHOD:CANCEL'
  ]
  for (const row of bad) assert.throws(() => parse(calendar(meeting, row)))
  assert.throws(() => parse(calendar(meeting) + calendar(block)))
  assert.throws(() => parse(calendar(meeting).slice(0, -9)))
  assert.throws(() => body(parse(calendar(event('old', 'DTSTART:20251125T121015Z')))))
})

test('calendar files above 1 MB or over 200 in-window entries never become a partial upload', () => {
  assert.throws(() => unfoldCalendar(new Uint8Array(CALENDAR_BYTES + 1)))
  assert.throws(() => unfoldCalendar(new Uint8Array(0)))
  const rows = Array.from({ length: 200 }, (_, i) => event(String(i), 'DTSTART:20260307T091500Z'))
  assert.equal(parse(calendar(...rows)).events.length, 200)
  assert.throws(() => parse(calendar(...rows, meeting)), /200/)
})

test('device calendar requests instance columns and checks permission again before upload', () => {
  const deviceSrc = readFileSync(new URL('../entry/src/main/ets/core/Device.ets', import.meta.url), 'utf8')
  assert.match(deviceSrc, /shiftDay\(day,\s*-7\)/)
  assert.match(deviceSrc, /queryEventInstances\(queryStartMs,\s*endMs,\s*undefined,/)
  assert.match(deviceSrc, /'recurrenceRule', 'instanceStartTime', 'instanceEndTime'/)
  assert.match(deviceSrc, /deviceInfo\.sdkApiVersion < 21/)
  assert.match(deviceSrc, /\/\/ Permission can be revoked[\s\S]+checkAccessTokenSync[\s\S]+api\.post\('\/tasks\/device-calendar'/)
})
