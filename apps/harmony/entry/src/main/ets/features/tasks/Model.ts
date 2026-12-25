import type { Obj } from '../../core/Json'

export const PRIORITY = ['紧急', '高', '中', '普通']
export const SMART_IDS = ['smart:today', 'smart:inbox', 'smart:upcoming', 'smart:someday', 'smart:done']
export const SMART_NAMES = ['今天', '收集箱', '最近', '无日期', '已完成']
export const WEEK = ['日', '一', '二', '三', '四', '五', '六']
const formats = new Map<string, Intl.DateTimeFormat>()

// Dates in the UI are calendar values in the account's zone, never device-local instants.
export function localStamp(iso: string, zone: string): string {
  if (!iso) return ''
  let formatter = formats.get(zone)
  if (!formatter) {
    formatter = new Intl.DateTimeFormat('en-US', {
      timeZone: zone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit'
    })
    formats.set(zone, formatter)
  }
  const values: Record<string, string> = {}
  for (const part of formatter.formatToParts(new Date(iso))) values[part.type] = part.value
  return values.year + '-' + values.month + '-' + values.day + 'T' + values.hour + ':' + values.minute
}

export function todayIn(zone: string): string {
  return localStamp(new Date().toISOString(), zone).slice(0, 10)
}

export function atZone(stamp: string, zone: string): string {
  const wanted = stamp.length === 10 ? stamp + 'T00:00' : stamp
  const target = Date.parse(wanted + ':00Z')
  let instant = target
  for (let i = 0; i < 3; i++) {
    const iso = new Date(instant).toISOString()
    const wall = localStamp(iso, zone)
    if (wall === wanted) return iso
    instant += target - Date.parse(wall + ':00Z')
  }
  throw new Error('该时区没有这个时刻，请重新选时间')
}

export function shiftDay(day: string, count: number): string {
  return new Date(Date.parse(day + 'T00:00Z') + count * 86400000).toISOString().slice(0, 10)
}

export function shiftPeriod(day: string, view: string, by: number): string {
  if (view !== 'month') return shiftDay(day, by * (view === 'week' ? 7 : 1))
  const month = new Date(day.slice(0, 7) + '-01T00:00Z')
  month.setUTCMonth(month.getUTCMonth() + by)
  const last = new Date(Date.UTC(month.getUTCFullYear(), month.getUTCMonth() + 1, 0)).getUTCDate()
  month.setUTCDate(Math.min(Number(day.slice(8)), last))
  return month.toISOString().slice(0, 10)
}

export function calendarDays(day: string, view: string, first: number): string[] {
  if (view === 'day') return [day]
  const anchor = view === 'month' ? day.slice(0, 7) + '-01' : day
  const weekday = new Date(anchor + 'T00:00Z').getUTCDay()
  const start = shiftDay(anchor, -((weekday - first + 7) % 7))
  const result: string[] = []
  for (let i = 0; i < (view === 'month' ? 42 : 7); i++) result.push(shiftDay(start, i))
  return result
}

export function calendarPath(days: string[], zone: string): string {
  const from = atZone(days[0], zone)
  const after = atZone(shiftDay(days[days.length - 1], 1), zone)
  const to = new Date(Date.parse(after) - 1).toISOString()
  return '/tasks/calendar?from=' + encodeURIComponent(from) + '&to=' + encodeURIComponent(to)
}

export function listPath(listId: string, cursor: string = ''): string {
  return '/tasks?limit=100&listId=' + encodeURIComponent(listId) +
    (cursor ? '&cursor=' + encodeURIComponent(cursor) : '')
}

export function labelTime(minutes: number): string {
  return Math.floor(minutes / 60).toString().padStart(2, '0') + ':' + (minutes % 60).toString().padStart(2, '0')
}

export function toMinute(stamp: string): number {
  return Number(stamp.slice(11, 13)) * 60 + Number(stamp.slice(14, 16))
}

export function onDay(day: string, minute: number, zone: string): string {
  return atZone(shiftDay(day, Math.floor(minute / 1440)) + 'T' + labelTime((minute % 1440 + 1440) % 1440), zone)
}

export function openToday(task: Obj, day: string, zone: string): boolean {
  if (task.deletedAt || (task.status !== 'todo' && task.status !== 'doing')) return false
  const due = localStamp(String(task.dueAt ?? ''), zone).slice(0, 10)
  const start = localStamp(String(task.startAt ?? ''), zone).slice(0, 10)
  return (due !== '' && due <= day) || start === day
}

export function overdue(task: Obj, zone: string, now: Date = new Date()): boolean {
  if (!task.dueAt || task.status === 'done' || task.status === 'canceled') return false
  const tz = String(task.timezone ?? zone)
  return localStamp(String(task.dueAt), tz).slice(0, 10) < localStamp(now.toISOString(), tz).slice(0, 10)
}

export function ordered(rows: Obj[], key: string, ascending: boolean, zone: string): Obj[] {
  const now = new Date()
  const delayed = new Set<string>()
  for (const task of rows) if (overdue(task, zone, now)) delayed.add(String(task.id))
  const sorted = rows.slice().sort((a: Obj, b: Obj) => {
    const pin = Number(Boolean(b.pinned)) - Number(Boolean(a.pinned))
    if (pin !== 0) return pin
    const late = Number(delayed.has(String(b.id))) - Number(delayed.has(String(a.id)))
    if (late !== 0) return late
    if (key === 'sortOrder') return Number(a.sortOrder) - Number(b.sortOrder)
    if (key === 'dueAt' && (!a.dueAt || !b.dueAt)) return Number(Boolean(b.dueAt)) - Number(Boolean(a.dueAt))
    return (ascending ? 1 : -1) * String(a[key]).localeCompare(String(b[key]))
  })
  const ids = new Set(sorted.map((row: Obj) => String(row.id)))
  const children = new Map<string, Obj[]>()
  for (const task of sorted) {
    if (!task.parentId) continue
    const id = String(task.parentId)
    const group = children.get(id)
    if (group) group.push(task)
    else children.set(id, [task])
  }
  const result: Obj[] = []
  for (const task of sorted) {
    if (task.parentId && ids.has(String(task.parentId))) continue
    result.push(task)
    const group = children.get(String(task.id))
    if (group) for (const child of group) result.push(child)
  }
  return result
}

export function compose(text: string, listId: string, smartId: string, zone: string, day: string,
  parse: boolean, priority: number): Obj {
  if (!listId || listId.startsWith('smart:')) throw new Error('请先选择可写的清单')
  const body: Obj = { listId: listId, timezone: zone }
  if (parse) {
    body.text = text.trim()
    if (SMART_IDS.includes(smartId)) body.smartListId = smartId
  } else {
    body.title = text.trim()
    if (day) body.isAllDay = true
  }
  if (priority >= 0) body.priority = priority
  if (day) body.dueYmd = day
  return body
}

export function quickCreate(text: string, listId: string, smartId: string, zone: string,
  contextDay: string, stamp: string, dayOnly: boolean, tags: string[], priority: number, parse: boolean): Obj {
  // An explicit date, "no date" or selected tags always take precedence over AI parsing.
  const preset = stamp === 'preset'
  const parsed = parse && preset && !tags.length
  const day = preset ? contextDay : (dayOnly ? stamp.slice(0, 10) : '')
  const body = compose(text, listId, smartId, zone, day, parsed, priority)
  if (!preset && stamp && !dayOnly) {
    body.dueAt = atZone(stamp, zone)
    body.isAllDay = false
  }
  if (tags.length) body.tagIds = tags
  return body
}

export class TaskFields {
  title: string = ''
  notes: string = ''
  listId: string = ''
  outcomeId: string = ''
  priority: number = 3
  status: string = 'todo'
  pinned: boolean = false
  delegable: boolean = false
  isMilestone: boolean = false
  tagIds: string[] = []
  estimate: string = ''
  zone: string = 'UTC'
  allDay: boolean = true
  start: string = ''
  due: string = ''
  repeat: string = ''
  reminder: string = 'none'
  remindAt: string = ''

  constructor(task: Obj, zone: string) {
    this.title = String(task.title ?? '')
    this.notes = String(task.notes ?? '')
    this.listId = String(task.listId ?? '')
    this.outcomeId = String(task.outcomeId ?? '')
    this.priority = Number(task.priority ?? 3)
    this.status = String(task.status ?? 'todo')
    this.pinned = Boolean(task.pinned)
    this.delegable = Boolean(task.delegable)
    this.isMilestone = Boolean(task.isMilestone)
    if (Array.isArray(task.tagIds)) this.tagIds = (task.tagIds as string[]).slice()
    this.estimate = String(task.estimateMinutes ?? '')
    this.zone = String(task.timezone ?? zone)
    this.allDay = Boolean(task.isAllDay ?? true)
    this.start = localStamp(String(task.startAt ?? ''), this.zone)
    this.due = localStamp(String(task.dueAt ?? ''), this.zone)
    this.repeat = String(task.recurrenceKind ?? (task.recurrence ? 'custom' : ''))
    this.reminder = task.reminderMode === 'offset' ? String(task.reminderOffsetMinutes) : String(task.reminderMode ?? 'none')
    if (this.reminder === 'custom') this.remindAt = localStamp(String(task.reminderAt ?? ''), this.zone)
  }
}

// PATCH only fields touched in this editor. An unrelated sync or agent approval must not
// lose a clock value, custom RRULE, subtask relationship or the server's completion id.
export function editorBody(f: TaskFields, task: Obj): Obj {
  const fresh = !task.id
  const previous = new TaskFields(task, f.zone)
  const body: Obj = {}
  if (!f.title.trim()) throw new Error('请输入任务标题')
  if (!f.listId || f.listId.startsWith('smart:')) throw new Error('请选择清单')
  if (fresh || f.title !== previous.title) body.title = f.title.trim()
  if ((!task.parentId && f.listId !== previous.listId) || fresh) body.listId = f.listId
  if (f.notes !== previous.notes) body.notes = f.notes
  if (f.priority !== previous.priority || fresh) body.priority = f.priority
  if (f.status !== previous.status && f.status !== 'done') body.status = f.status
  if (!task.parentId && f.pinned !== previous.pinned) body.pinned = f.pinned
  if (f.outcomeId !== previous.outcomeId) body.outcomeId = f.outcomeId || null
  if (!fresh && f.delegable !== previous.delegable) body.delegable = f.delegable
  const milestone = Boolean(f.outcomeId && f.isMilestone)
  if (!fresh && milestone !== previous.isMilestone) body.isMilestone = milestone
  if (f.estimate !== previous.estimate) {
    const minutes = Number(f.estimate)
    if (!Number.isInteger(minutes) || minutes < 0 || minutes > 100000) throw new Error('预计用时应为 0 到 100000 分钟')
    body.estimateMinutes = f.estimate ? minutes : null
  }
  if (f.tagIds.join() !== previous.tagIds.join()) body.tagIds = f.tagIds
  if (task.calendarKey) return body
  if (f.allDay !== previous.allDay || f.due !== previous.due || f.start !== previous.start) {
    const start = f.start ? atZone(f.allDay ? f.start.slice(0, 10) : f.start, f.zone) : null
    const due = f.due ? atZone(f.allDay ? f.due.slice(0, 10) : f.due, f.zone) : null
    if (start && due && start > due) throw new Error('截止时间早于开始时间')
    body.startAt = start
    body.dueAt = due
    body.timezone = f.zone
    body.isAllDay = f.allDay
  }
  // The service accepts one recurrence representation per write, even when clearing.
  if (f.repeat && !f.due) throw new Error('请先为重复任务设置截止日期或选择不重复')
  if (f.repeat !== previous.repeat && f.repeat !== 'custom') {
    if (previous.repeat === 'custom' && !f.repeat) body.recurrence = null
    else body.recurrenceKind = f.repeat || null
  }
  if (f.reminder !== previous.reminder || f.remindAt !== previous.remindAt ||
    (!f.due && previous.due && f.reminder !== 'custom')) {
    const mode = !f.due && f.reminder !== 'custom' ? 'none' : f.reminder
    if (mode === 'custom' && !f.remindAt) throw new Error('请设置提醒时间')
    body.reminderMode = Number(mode) > 0 ? 'offset' : mode
    body.reminderOffsetMinutes = Number(mode) > 0 ? Number(mode) : null
    body.reminderAt = mode === 'custom' ? atZone(f.remindAt, f.zone) : null
  }
  return body
}
