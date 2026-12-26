import type { Obj } from '../../core/Json'

export const CALENDAR_BYTES = 1024 * 1024

export interface FileEvent {
  key: string
  title: string
  start: string
  end: string | null
  allDay: boolean
}

export class CalendarSelection {
  owner: string = ''
  zone: string = ''
  day: string = ''
  lastDay: string = ''
  windowStart: string = ''
  windowEnd: string = ''
  installationId: string = ''
  events: FileEvent[] = []
  recurring: number = 0
  cancelled: number = 0
  outside: number = 0
  unsupported: number = 0
  duplicate: number = 0
}

interface Property {
  value: string
  zone: string
  type: string
  encoded: boolean
}

interface Instant {
  iso: string
  day: string
  allDay: boolean
}

type WallTime = (stamp: string, zone: string) => string
type Digest = (value: string) => string

// RFC 5545 permits a fold in the middle of a UTF-8 character. Join bytes before decoding.
export function unfoldCalendar(bytes: Uint8Array): Uint8Array {
  if (!bytes.length || bytes.length > CALENDAR_BYTES) throw new Error('请选择 1 MB 以内的非空日历文件')
  let length = 0
  for (let i = 0; i < bytes.length; i++) {
    if (bytes[i] === 10 && (bytes[i + 1] === 32 || bytes[i + 1] === 9)) {
      if (length > 0 && bytes[length - 1] === 13) length--
      i++
    } else {
      bytes[length++] = bytes[i]
    }
  }
  return bytes.subarray(0, length)
}

function cleanText(raw: string): string {
  return raw.replace(/\\([,;\\nN])/g, (_: string, escaped: string) =>
    escaped === 'n' || escaped === 'N' ? '\n' : escaped).trim()
}

function nextDay(day: string, count: number): string {
  return new Date(Date.parse(day + 'T00:00:00Z') + count * 86400000).toISOString().slice(0, 10)
}

function instant(field: Property, zone: string, atZone: WallTime): Instant | null {
  const match = /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$/i.exec(field.value)
  if (!match) throw new Error('日历时间格式不完整')
  const day = match[1] + '-' + match[2] + '-' + match[3]
  const allDay = !match[4]
  const stamp = day + 'T' + (allDay ? '00:00' : match[4] + ':' + match[5])
  const seconds = allDay ? '00' : match[6]
  const expected = stamp + ':' + seconds + '.000Z'
  const ms = Date.parse(expected)
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== expected ||
    (field.type && field.type !== (allDay ? 'DATE' : 'DATE-TIME')) ||
    (field.zone && (allDay || match[7]))) throw new Error('日历日期或时区标记无效')
  if (match[7]) return { iso: expected, day, allDay }
  try {
    const local = atZone(stamp, field.zone || zone)
    return { iso: new Date(Date.parse(local) + Number(seconds) * 1000).toISOString(), day, allDay }
  } catch {
    // A custom VTIMEZONE or nonexistent local time must never silently use the phone's zone.
    return null
  }
}

const FIELDS = ['UID', 'SUMMARY', 'DTSTART', 'DTEND', 'STATUS']
const SERIES = ['RRULE', 'RDATE', 'EXDATE', 'EXRULE', 'RECURRENCE-ID']

class Entry {
  values: Map<string, Property> = new Map()
  recurring: boolean = false
  unsupported: boolean = false

  add(name: string, params: string, value: string): void {
    if (SERIES.includes(name)) this.recurring = true
    if (name === 'DURATION') this.unsupported = true
    if (!FIELDS.includes(name)) return
    if (this.values.has(name)) throw new Error('日程包含重复的关键字段')
    const field: Property = { value, zone: '', type: '', encoded: false }
    for (const parameter of params.split(';')) {
      if (!parameter) continue
      const index = parameter.indexOf('=')
      if (index < 1) throw new Error('日程参数格式错误')
      const key = parameter.slice(0, index).toUpperCase()
      const arg = parameter.slice(index + 1).replace(/^"(.*)"$/, '$1')
      if (key === 'TZID') {
        if (!arg || field.zone) throw new Error('时区标记无效')
        field.zone = arg
      }
      if (key === 'VALUE') field.type = arg.toUpperCase()
      if (key === 'ENCODING' || (key === 'CHARSET' && arg.toUpperCase() !== 'UTF-8')) field.encoded = true
    }
    if (field.encoded) this.unsupported = true
    this.values.set(name, field)
  }
}

function collect(entry: Entry, result: CalendarSelection, seen: Map<string, FileEvent>, atZone: WallTime): void {
  if (entry.recurring) {
    result.recurring++
    return
  }
  if (entry.values.get('STATUS')?.value.toUpperCase() === 'CANCELLED') {
    result.cancelled++
    return
  }
  const uid = cleanText(entry.values.get('UID')?.value ?? '')
  const title = cleanText(entry.values.get('SUMMARY')?.value ?? '').replace(/[\n\t]+/g, ' ')
  const from = entry.values.get('DTSTART')
  const to = entry.values.get('DTEND')
  if (entry.unsupported || !uid || !title || title.length > 500) {
    result.unsupported++
    return
  }
  if (!from) throw new Error('日程缺少开始日期')
  const start = instant(from, result.zone, atZone)
  const end = to ? instant(to, result.zone, atZone) : null
  if (!start || (to && !end)) {
    result.unsupported++
    return
  }
  if (end && (end.allDay !== start.allDay || end.iso <= start.iso)) throw new Error('日程起止时间冲突')
  // DTEND on a DATE is exclusive. Without it the event occupies one local date, even across DST.
  const until = end ? end.iso : start.allDay ? atZone(nextDay(start.day, 1), result.zone) : null
  const event: FileEvent = { key: uid, title, start: start.iso, end: until, allDay: start.allDay }
  const prior = seen.get(uid)
  if (prior) {
    if (prior.start !== event.start || prior.end !== event.end || prior.title !== title ||
      prior.allDay !== event.allDay) throw new Error('同一日程编号有多个版本，请导出最新版本')
    result.duplicate++
    return
  }
  seen.set(uid, event)
  // Server mirrors only events whose start is inside this half-open window.
  if (event.start < result.windowStart || event.start >= result.windowEnd) {
    result.outside++
    return
  }
  if (result.events.length >= 200) throw new Error('未来八天有超过 200 项日程，请分文件导入')
  result.events.push(event)
}

function namespace(events: FileEvent[], owner: string, digest: Digest): string {
  // The endpoint prunes any missing key in its installation. Namespace the entire accepted UID
  // set, so omissions, unsupported entries and other documents can never prune previous imports.
  const ids = events.map((event: FileEvent): string => digest('vital.ics.event\n' + owner + '\n' + event.key))
  const hex = digest('vital.ics.batch\n' + ids.slice().sort().join('\n'))
  // An unavailable native digest provider can return empty or repeated bytes. Never render
  // duplicate row keys or post an invalid installation with an incomplete event set.
  const identifiers = ids.concat([hex])
  if (new Set(identifiers).size !== identifiers.length || identifiers.some((key: string) => !/^[0-9a-f]{64}$/.test(key))) {
    throw new Error('无法生成有效的日程标识，本次未导入')
  }
  const id = hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-8' + hex.slice(13, 16) +
    '-a' + hex.slice(17, 20) + '-' + hex.slice(20, 32)
  events.forEach((event: FileEvent, index: number) => {
    event.key = 'harmony:' + id + ':ics:' + ids[index]
  })
  return id
}

export function parseCalendar(text: string, owner: string, day: string, zone: string, atZone: WallTime,
  digest: Digest): CalendarSelection {
  if (!owner || !zone) throw new Error('请先登录并设置时区')
  if (text.length > CALENDAR_BYTES || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffd]/.test(text)) {
    throw new Error('请选择 UTF-8 格式的日历文件')
  }
  const result = new CalendarSelection()
  result.owner = owner
  result.day = day
  result.zone = zone
  result.lastDay = nextDay(day, 7)
  result.windowStart = atZone(day, zone)
  result.windowEnd = atZone(nextDay(day, 8), zone)
  const seen = new Map<string, FileEvent>()
  const stack: string[] = []
  let entry = new Entry()
  let done = false
  const invalid = '文件不完整或存在多个日历，请重新导出单份 .ics 文件'
  for (const line of text.replace(/^\uFEFF/, '').split(/\r?\n/)) {
    if (!line) continue
    if (done || line.includes('\r')) throw new Error(invalid)
    // Ignore colons within quoted parameters, for example ALTREP="cid:...".
    const property = /^([A-Za-z0-9-]+)((?:;[^":;\r\n]*(?:"[^"\r\n]*"[^":;\r\n]*)*)*):/.exec(line)
    if (!property) throw new Error('无法识别日历字段，请重新导出')
    const name = property[1].toUpperCase()
    const value = line.slice(property[0].length)
    const parent = stack[stack.length - 1]
    if (name === 'BEGIN') {
      const kind = value.toUpperCase()
      if (!kind || (stack.length === 0) !== (kind === 'VCALENDAR') || stack.length > 8 ||
        (kind === 'VEVENT' && parent !== 'VCALENDAR')) throw new Error(invalid)
      if (kind === 'VEVENT') entry = new Entry()
      else if (parent === 'VCALENDAR' && kind !== 'VTIMEZONE') result.unsupported++
      stack.push(kind)
    } else if (!parent) {
      throw new Error(invalid)
    } else if (name === 'END') {
      if (value.toUpperCase() !== stack.pop()) throw new Error(invalid)
      if (parent === 'VCALENDAR') done = true
      if (parent === 'VEVENT') collect(entry, result, seen, atZone)
    } else if (parent === 'VEVENT') {
      entry.add(name, property[2], value)
    } else if (parent === 'VCALENDAR' && name === 'METHOD' && value.toUpperCase() === 'CANCEL') {
      throw new Error('取消通知不能用于导入日历')
    }
  }
  if (!done || stack.length > 0) throw new Error(invalid)
  if (result.events.length > 0) {
    result.installationId = namespace(result.events, owner, digest)
    result.events.sort((a: FileEvent, b: FileEvent) => a.start.localeCompare(b.start))
  }
  return result
}

export function importPayload(result: CalendarSelection, owner: string, day: string, zone: string): Obj {
  if (owner !== result.owner || zone !== result.zone || day !== result.day) {
    throw new Error('账号、日期或时区已变化，请重新选择文件')
  }
  if (!result.installationId || !result.events.length) throw new Error('没有可导入的日程')
  return { source: 'harmony', installationId: result.installationId, windowStart: result.windowStart,
    windowEnd: result.windowEnd, events: result.events }
}
