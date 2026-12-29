import type { Obj } from '../../core/Json'

export const PRIORITY = ['紧急', '高', '中', '普通']
export const SMART_IDS = ['smart:today', 'smart:inbox', 'smart:upcoming', 'smart:someday', 'smart:done']
export const SMART_NAMES = ['今天', '收集箱', '最近', '无日期', '已完成']
export const WEEK = ['日', '一', '二', '三', '四', '五', '六']
// The Android composer falls back to the default route only if task.parse is absent.
export function parseReady(user: Obj, capability: string = 'task.parse'): boolean {
  const llm = user.llm as Obj | undefined
  const routes = llm?.routing as Obj | undefined
  const route = (routes?.[capability] ?? routes?.['default']) as Obj | undefined
  if (!route?.providerId || !route.model || !Array.isArray(llm?.providers)) return false
  return (llm.providers as Obj[]).some((p: Obj) => p.id === route.providerId && p.apiKeySet === true &&
    Array.isArray(p.models) && (p.models as string[]).includes(String(route.model)))
}

// Keep the visible generation notice and the POST route in sync. Manual dates (including
// "no date") and tags always bypass natural-language parsing.
export function canParseTask(user: Obj, stamp: string = 'preset', tags: string[] = []): boolean {
  return stamp === 'preset' && !tags.length && parseReady(user)
}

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

// The slider edits a single day's quarter-hour cells. Midnight is the exclusive
// end of the last cell and must remain a real instant on the following day.
export function draftMinutes(start: string, due: string): number[] {
  if (!start || !due || start >= due) return []
  const day = start.slice(0, 10)
  const from = toMinute(start)
  const until = day === due.slice(0, 10) ? toMinute(due) : due === shiftDay(day, 1) + 'T00:00' ? 1440 : -1
  if (until - from < 15 || from % 15 !== 0 || until % 15 !== 0) return []
  return [from, until]
}

export function adjustDraft(start: string, due: string, part: number, minute: number): string[] {
  const range = draftMinutes(start, due)
  if (!range.length) return []
  const day = start.slice(0, 10)
  const value = Math.max(0, Math.min(1440, Math.round(minute / 15) * 15))
  if (part === 0) range[0] = Math.min(range[1] - 15, value)
  else if (part === 2) range[1] = Math.max(range[0] + 15, value)
  else {
    const length = range[1] - range[0]
    range[0] = Math.min(1440 - length, value)
    range[1] = range[0] + length
  }
  return [day + 'T' + labelTime(range[0]),
    range[1] === 1440 ? shiftDay(day, 1) + 'T00:00' : day + 'T' + labelTime(range[1])]
}

export function onDay(day: string, minute: number, zone: string): string {
  return atZone(shiftDay(day, Math.floor(minute / 1440)) + 'T' + labelTime((minute % 1440 + 1440) % 1440), zone)
}

// Move a timed block by a local day and elapsed quarters. Seconds and subsecond
// precision on an unmodified endpoint survive the minute-resolution date controls.
export function shiftBlock(start: string, end: string, day: string, zone: string, days: number,
  minutes: number, edge: string): string[] {
  let from = Date.parse(start)
  let until = Date.parse(end)
  if (edge === 'start') {
    from = Date.parse(onDay(day, toMinute(localStamp(start, zone)) + minutes, zone))
  } else if (edge === 'end') {
    const wall = localStamp(end, zone)
    until = Date.parse(onDay(day, (wall.startsWith(day) ? toMinute(wall) : 1440) + minutes, zone))
  } else {
    const wall = localStamp(start, zone)
    const target = days ? Date.parse(atZone(shiftDay(wall.slice(0, 10), days) + wall.slice(10), zone)) +
      ((from % 60000) + 60000) % 60000 : from
    const delta = target - from + minutes * 60000
    from += delta
    until += delta
  }
  if (edge && until - from < 900000) throw new Error('调整后的时段至少需要 15 分钟')
  return [new Date(from).toISOString(), new Date(until).toISOString()]
}

export function calendarSource(task: Obj): string {
  if (!task.calendarKey) return ''
  return /^harmony:[^:]+:ics:/.test(String(task.calendarKey)) ? '日历文件' : '系统日历'
}

export function calendarHint(task: Obj): string {
  return calendarSource(task) === '日历文件' ?
    '来自日历文件。时间以本次导入为准，文件更改后需重新导入。' : '来自系统日历，请在日历中调整时间。'
}

export function calendarPatch(task: Obj, before: string[], start: string, due: string,
  allDay: boolean, zone: string): Obj {
  if (task.calendarKey) throw new Error(calendarHint(task))
  const patch: Obj = {}
  const changedMode = allDay !== Boolean(task.isAllDay)
  if (changedMode) patch.isAllDay = allDay
  const interval = Date.parse(start) !== Date.parse(due)
  if ((interval || task.startAt) && (!task.startAt || changedMode || Date.parse(start) !== Date.parse(before[0]))) {
    patch.startAt = start
  }
  if ((interval || task.dueAt) && (!task.dueAt || changedMode || Date.parse(due) !== Date.parse(before[1]))) {
    patch.dueAt = due
  }
  if (allDay && task.timezone !== zone && Object.keys(patch).length) patch.timezone = zone
  return versionedPatch(task, patch)
}

export function openToday(task: Obj, day: string, zone: string, dates?: TaskDates): boolean {
  if (task.deletedAt || (task.status !== 'todo' && task.status !== 'doing')) return false
  const dueAt = String(task.dueAt ?? '')
  const due = dates ? dates.day(dueAt, zone) : localStamp(dueAt, zone).slice(0, 10)
  if (due && due <= day) return true
  const start = String(task.startAt ?? '')
  return (dates ? dates.day(start, zone) : localStamp(start, zone).slice(0, 10)) === day
}

// Mirror the server's smart-list predicates for changes to rows beyond page one.
export function inTaskList(task: Obj, listId: string, day: string, zone: string, lists: Obj[],
  dashboard: boolean = false): boolean {
  if (task.deletedAt || task.status === 'canceled') return false
  if (dashboard) return openToday(task, day, zone)
  if (listId === 'smart:today') {
    return openToday(task, day, zone) || (task.status === 'done' &&
      localStamp(String(task.completedAt ?? ''), zone).slice(0, 10) === day)
  }
  if (listId === 'smart:done') {
    return task.status === 'done' && Date.parse(String(task.completedAt ?? '')) >= Date.now() - 30 * 86400000
  }
  if (!listId.startsWith('smart:')) {
    return task.listId === listId || lists.some((list: Obj) => list.parentId === listId && list.id === task.listId)
  }
  if (task.status !== 'todo' && task.status !== 'doing') return false
  const undated = !task.dueAt && !task.startAt
  if (listId === 'smart:someday') return undated
  if (listId === 'smart:inbox') return undated || lists.some((list: Obj) => list.kind === 'inbox' && list.id === task.listId)
  if (listId !== 'smart:upcoming') return false
  const end = shiftDay(day, 8)
  const due = localStamp(String(task.dueAt ?? ''), zone).slice(0, 10)
  const start = localStamp(String(task.startAt ?? ''), zone).slice(0, 10)
  return (due >= day && due < end) || (start >= day && start < end)
}

export function overdue(task: Obj, zone: string, now: Date = new Date()): boolean {
  if (!task.dueAt || task.status === 'done' || task.status === 'canceled') return false
  const tz = String(task.timezone ?? zone)
  return localStamp(String(task.dueAt), tz).slice(0, 10) < localStamp(now.toISOString(), tz).slice(0, 10)
}

// One date conversion per timestamp and one "today" per zone, shared by
// ordering, section headers and the overdue batch action for one projection.
export class TaskDates {
  private days: Map<string, string> = new Map()
  private now: string = new Date().toISOString()

  day(iso: string, zone: string): string {
    if (!iso) return ''
    const key = zone + '|' + iso
    let day = this.days.get(key)
    if (day === undefined) {
      day = localStamp(iso, zone).slice(0, 10)
      this.days.set(key, day)
    }
    return day
  }

  late(task: Obj, zone: string): boolean {
    if (!task.dueAt || task.status === 'done' || task.status === 'canceled') return false
    const tz = String(task.timezone ?? zone)
    return this.day(String(task.dueAt), tz) < this.day(this.now, tz)
  }
}

export function ordered(rows: Obj[], key: string, ascending: boolean, zone: string, dates: TaskDates = new TaskDates()): Obj[] {
  const delayed = new Set<string>()
  for (const task of rows) if (dates.late(task, zone)) delayed.add(String(task.id))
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

export class TaskSection {
  key: string
  kind: string
  title: string
  items: Obj[] = []
  count: number = 0

  constructor(kind: string, title: string, key: string = '') {
    this.kind = kind
    this.title = title
    this.key = key || (kind + ':' + title)
  }
}

// Input is already sorted and nested by ordered(). A subtask travels with its
// visible parent, even when only the child is overdue. Count roots like Android.
export function taskSections(tasks: Obj[], lists: Obj[], listId: string, zone: string, done: boolean,
  dates: TaskDates = new TaskDates()): TaskSection[] {
  const children = listId.startsWith('smart:') ? [] : lists.filter((item: Obj) =>
    item.parentId === listId && item.kind === 'user' && !item.isArchived).sort((a: Obj, b: Obj) =>
    Number(a.sortOrder) - Number(b.sortOrder) || String(a.id).localeCompare(String(b.id)))
  const pinned = new TaskSection('pinned', '置顶', 'pinned')
  const late = new TaskSection('late', '已逾期', 'late')
  const main = new TaskSection('main', children.length ? '本清单' : done ? '已完成' :
    listId === 'smart:today' ? '今天' : '待办', 'main:' + listId + ':' + (done ? 'done' : 'open'))
  const sections = [pinned, late, main]
  const categories = new Map<string, TaskSection>()
  const roots = new Map<string, TaskSection>()
  for (const child of children) {
    const section = new TaskSection('category', String(child.name), 'category:' + String(child.id))
    categories.set(String(child.id), section)
    sections.push(section)
  }
  for (const task of tasks) {
    const parent = task.parentId ? roots.get(String(task.parentId)) : undefined
    const section = parent ?? (task.pinned ? pinned : dates.late(task, zone) ? late :
      categories.get(String(task.listId)) ?? main)
    if (!parent) section.count++
    section.items.push(task)
    roots.set(String(task.id), section)
  }
  return sections.filter((section: TaskSection) => section.items.length > 0)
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

// Smart lists resolve to the inbox only when creating. Other lists remain the user's selection.
export function draftDay(list: string, week: boolean, selected: string, today: string): string {
  if (week && selected) return selected
  return list === 'smart:today' ? today : ''
}

export function canDraft(task: Obj): boolean {
  return !!task.id && !task.deletedAt && task.delegable === true && (task.status === 'todo' || task.status === 'doing')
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

export function decodeHtmlEntities(text: string): string {
  if (!text || !text.includes('&')) return text
  return text
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&#x27;|&apos;/g, "'")
    .replace(/&amp;/g, '&')
}

export function upcomingDayLabel(name: string, daysUntil: number): string {
  return daysUntil === 0 ? '今天是 ' + name : name + ' · ' + daysUntil + ' 天'
}

export function cloneTaskFields(source: TaskFields): TaskFields {
  const copy = new TaskFields({}, source.zone)
  copy.title = source.title
  copy.notes = source.notes
  copy.listId = source.listId
  copy.outcomeId = source.outcomeId
  copy.priority = source.priority
  copy.status = source.status
  copy.pinned = source.pinned
  copy.delegable = source.delegable
  copy.isMilestone = source.isMilestone
  copy.tagIds = source.tagIds.slice()
  copy.estimate = source.estimate
  copy.zone = source.zone
  copy.allDay = source.allDay
  copy.start = source.start
  copy.due = source.due
  copy.repeat = source.repeat
  copy.reminder = source.reminder
  copy.remindAt = source.remindAt
  return copy
}

export function taskFieldsEqual(a: TaskFields, b: TaskFields): boolean {
  if (a.title !== b.title || a.notes !== b.notes || a.listId !== b.listId || a.outcomeId !== b.outcomeId ||
    a.priority !== b.priority || a.status !== b.status || a.pinned !== b.pinned ||
    a.delegable !== b.delegable || a.isMilestone !== b.isMilestone || a.estimate !== b.estimate ||
    a.zone !== b.zone || a.allDay !== b.allDay || a.start !== b.start || a.due !== b.due ||
    a.repeat !== b.repeat || a.reminder !== b.reminder || a.remindAt !== b.remindAt) return false
  if (a.tagIds.length !== b.tagIds.length) return false
  for (let i = 0; i < a.tagIds.length; i++) {
    if (a.tagIds[i] !== b.tagIds[i]) return false
  }
  return true
}

export function onlyTitleChanged(baseline: TaskFields, current: TaskFields): boolean {
  if (baseline.title === current.title) return false
  if (baseline.notes !== current.notes || baseline.listId !== current.listId ||
    baseline.outcomeId !== current.outcomeId || baseline.priority !== current.priority ||
    baseline.status !== current.status || baseline.pinned !== current.pinned ||
    baseline.delegable !== current.delegable || baseline.isMilestone !== current.isMilestone ||
    baseline.estimate !== current.estimate || baseline.zone !== current.zone ||
    baseline.allDay !== current.allDay || baseline.start !== current.start || baseline.due !== current.due ||
    baseline.repeat !== current.repeat || baseline.reminder !== current.reminder ||
    baseline.remindAt !== current.remindAt) return false
  if (baseline.tagIds.length !== current.tagIds.length) return false
  for (let i = 0; i < baseline.tagIds.length; i++) {
    if (baseline.tagIds[i] !== current.tagIds[i]) return false
  }
  return true
}

export function newTaskFields(lists: Obj[], zone: string, list: string, day: string, today: string): TaskFields {
  const form = new TaskFields({}, zone)
  const inbox = !list || list.startsWith('smart:')
  const chosen = lists.find((row: Obj) => row.kind !== 'smart' && !row.isArchived &&
    (inbox ? row.kind === 'inbox' : row.id === list))
  // A stale custom list must never silently redirect a task to the inbox.
  if (chosen) form.listId = String(chosen.id ?? '')
  const due = day || draftDay(list || 'smart:today', false, '', today)
  if (due) form.due = due + 'T09:00'
  return form
}

// PATCH only fields touched in this editor. An unrelated sync or agent approval must not
// lose a clock value, custom RRULE, subtask relationship or the server's completion id.
export function editorBody(f: TaskFields, task: Obj, baseline?: TaskFields): Obj {
  const fresh = !task.id
  const previous = baseline ?? new TaskFields(task, f.zone)
  const body: Obj = {}
  if (!f.title.trim()) throw new Error('请输入任务标题')
  if (!f.listId || f.listId.startsWith('smart:')) throw new Error('请选择清单')
  if (fresh || f.title.trim() !== previous.title.trim()) body.title = f.title.trim()
  if ((!task.parentId && f.listId !== previous.listId) || fresh) body.listId = f.listId
  if (f.notes !== previous.notes) body.notes = f.notes
  if (f.priority !== previous.priority || fresh) body.priority = f.priority
  if (f.status !== previous.status && f.status !== 'done') body.status = f.status
  if (!task.parentId && f.pinned !== previous.pinned) body.pinned = f.pinned
  if (f.outcomeId !== previous.outcomeId) body.outcomeId = f.outcomeId || null
  if (f.delegable !== previous.delegable) body.delegable = f.delegable
  const milestone = Boolean(f.outcomeId && f.isMilestone)
  if (milestone !== previous.isMilestone) body.isMilestone = milestone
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
    // Changing the due date alone must preserve the exact start timestamp, including
    // seconds the minute picker cannot represent. The same applies when resolving a conflict.
    const modeChanged = fresh || f.allDay !== previous.allDay
    if (modeChanged || f.start !== previous.start) body.startAt = start
    if (modeChanged || f.due !== previous.due) body.dueAt = due
    if (fresh || f.zone !== previous.zone) body.timezone = f.zone
    if (modeChanged) body.isAllDay = f.allDay
  }
  // The service accepts one recurrence representation per write, even when clearing.
  if (f.repeat && !f.due) throw new Error('请先为重复任务设置截止日期或选择不重复')
  if (f.repeat !== previous.repeat && f.repeat !== 'custom') {
    if (previous.repeat === 'custom' && !f.repeat) body.recurrence = null
    else body.recurrenceKind = f.repeat || null
  }
  if (f.reminder !== previous.reminder || f.remindAt !== previous.remindAt ||
    (!f.due && previous.due && f.reminder !== 'custom' && f.reminder !== 'none')) {
    const mode = !f.due && f.reminder !== 'custom' ? 'none' : f.reminder
    if (mode === 'custom' && !f.remindAt) throw new Error('请设置提醒时间')
    body.reminderMode = Number(mode) > 0 ? 'offset' : mode
    body.reminderOffsetMinutes = Number(mode) > 0 ? Number(mode) : null
    body.reminderAt = mode === 'custom' ? atZone(f.remindAt, f.zone) : null
  }
  return body
}

export function versionedPatch(row: Obj, changes: Obj): Obj {
  if (!row.updatedAt || !Object.keys(changes).length) return changes
  const body: Obj = {}
  for (const key of Object.keys(changes)) body[key] = changes[key]
  body.expectedUpdatedAt = row.updatedAt
  return body
}

// A shortcut sets a single due date. An explicit time stays at the same local hour, even across DST.
export function shortcutPatch(task: Obj, action: string, value: string, zone: string): Obj {
  const changes: Obj = {}
  if (action === 'priority') {
    if (!['0', '1', '2', '3'].includes(value)) throw new Error('优先级无效')
    if (Number(value) !== task.priority) changes.priority = Number(value)
  } else if (action === 'pin' && !task.parentId) {
    changes.pinned = !task.pinned
  } else if (action === 'list' && !task.parentId && value && !value.startsWith('smart:')) {
    if (task.listId !== value) changes.listId = value
  } else if (action === 'date' && !task.calendarKey) {
    const time = task.dueAt && !task.isAllDay ? localStamp(String(task.dueAt), zone).slice(10) : ''
    changes.startAt = null
    changes.dueAt = value ? atZone(value + time, zone) : null
    changes.isAllDay = !value || !time
    if (!value) {
      if (task.recurrenceKind) changes.recurrenceKind = null
      else if (task.recurrence) changes.recurrence = null
      if (task.reminderMode === 'due' || task.reminderMode === 'offset') {
        changes.reminderMode = 'none'
        changes.reminderOffsetMinutes = null
        changes.reminderAt = null
      }
    }
  } else {
    throw new Error(task.calendarKey ? calendarHint(task) : '当前任务不支持此操作')
  }
  return versionedPatch(task, changes)
}

// Bulk postponement only shifts the deadline. A scheduled block's original start,
// independent reminder and recurrence are still owned by the existing task.
export function postponePatch(row: Obj, day: string, zone: string): Obj {
  if (!row.dueAt || row.calendarKey || row.deletedAt || row.status === 'done' || row.status === 'canceled') return {}
  const tz = String(row.timezone ?? zone)
  const previous = localStamp(String(row.dueAt), tz)
  if (previous.slice(0, 10) >= day) return {}
  return versionedPatch(row, { dueAt: atZone(day + (row.isAllDay ? '' : previous.slice(10)), tz) })
}

export function newerVersion(candidate: string, current: string): boolean {
  const time = Date.parse(candidate)
  if (!Number.isFinite(time)) return false
  return !current || time > Date.parse(current)
}

// A background load that started before a PATCH may return after its response.
// Keep the most recent acknowledged version for rows present in both results.
export function newestTasks(incoming: Obj[], current: Obj[]): Obj[] {
  const known = new Map<string, Obj>()
  const merged = new Map<string, Obj>()
  for (const task of current) known.set(String(task.id), task)
  for (const next of incoming) {
    const id = String(next.id ?? '')
    if (!id) continue
    const seen = merged.get(id) ?? known.get(id)
    merged.set(id, seen && newerVersion(String(seen.updatedAt ?? ''), String(next.updatedAt ?? '')) ? seen : next)
  }
  return Array.from(merged.values())
}

function threadSignalRank(row: Obj): number {
  const signal = String(row.ruleSignal ?? '')
  if (signal === 'alert') return 0
  if (signal === 'up') return 1
  return 2
}

function threadDeadlineMs(row: Obj): number {
  const raw = String(row.dueAt ?? row.targetDate ?? row.nextDueAt ?? '')
  if (!raw) return Number.POSITIVE_INFINITY
  const parsed = Date.parse(raw)
  return Number.isFinite(parsed) ? parsed : Number.POSITIVE_INFINITY
}

export function sortThreads(outcomes: Obj[]): Obj[] {
  return outcomes.slice().sort((a: Obj, b: Obj) => {
    const signalDiff = threadSignalRank(a) - threadSignalRank(b)
    if (signalDiff !== 0) return signalDiff
    const dueA = threadDeadlineMs(a)
    const dueB = threadDeadlineMs(b)
    if (dueA !== dueB) return dueA - dueB
    const activityA = Number(a.openTaskCount ?? 0) + Number(a.completedLast7d ?? 0)
    const activityB = Number(b.openTaskCount ?? 0) + Number(b.completedLast7d ?? 0)
    if (activityA !== activityB) return activityB - activityA
    const updatedDiff = String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? ''))
    if (updatedDiff !== 0) return updatedDiff
    return String(a.name ?? '').localeCompare(String(b.name ?? ''), 'zh')
  })
}
