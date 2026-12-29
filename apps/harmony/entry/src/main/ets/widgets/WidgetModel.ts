import type { Obj } from '../core/Json'

const WEEK = ['日', '一', '二', '三', '四', '五', '六']
const formats = new Map<string, Intl.DateTimeFormat>()

function localStamp(iso: string, zone: string): string {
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

function todayIn(zone: string): string {
  return localStamp(new Date().toISOString(), zone).slice(0, 10)
}

function shiftDay(day: string, count: number): string {
  return new Date(Date.parse(day + 'T00:00Z') + count * 86400000).toISOString().slice(0, 10)
}

function calendarMonthDays(day: string, first: number): string[] {
  const anchor = day.slice(0, 7) + '-01'
  const weekday = new Date(anchor + 'T00:00Z').getUTCDay()
  const start = shiftDay(anchor, -((weekday - first + 7) % 7))
  const result: string[] = []
  for (let i = 0; i < 42; i++) result.push(shiftDay(start, i))
  return result
}

function taskDueIso(task: Obj): string {
  if (typeof task.dueAt === 'string' && task.dueAt) return task.dueAt
  if (typeof task.endsAt === 'string' && task.endsAt) return task.endsAt
  return ''
}

function taskStartIso(task: Obj): string {
  if (typeof task.startAt === 'string' && task.startAt) return task.startAt
  if (typeof task.occurrenceAt === 'string' && task.occurrenceAt) return task.occurrenceAt
  return ''
}

function taskDueDay(task: Obj, zone: string): string {
  const iso = taskDueIso(task)
  return iso ? localStamp(iso, zone).slice(0, 10) : ''
}

function taskStartDay(task: Obj, zone: string): string {
  const iso = taskStartIso(task)
  return iso ? localStamp(iso, zone).slice(0, 10) : ''
}

function isOverdue(task: Obj, today: string, zone: string): boolean {
  if (task.status === 'done' || task.status === 'canceled') return false
  const due = taskDueDay(task, zone)
  return Boolean(due && due < today)
}

function isOpenToday(task: Obj, today: string, zone: string): boolean {
  if (task.deletedAt || task.status === 'done' || task.status === 'canceled') return false
  const due = taskDueDay(task, zone)
  const start = taskStartDay(task, zone)
  return Boolean((due && due <= today) || (start && start <= today))
}

function habitDoneToday(todayTasks: Obj[], habitId: string, today: string, zone: string): boolean {
  for (const task of todayTasks) {
    if (String(task.habitId ?? '') !== habitId || task.deletedAt || task.status !== 'done') continue
    const due = taskDueDay(task, zone)
    const start = taskStartDay(task, zone)
    const comp = typeof task.completedAt === 'string' && task.completedAt ? localStamp(task.completedAt, zone).slice(0, 10) : ''
    if (due === today || start === today || comp === today) return true
  }
  return false
}

export interface WidgetTaskItem {
  id: string
  title: string
  time: string
  priority: number
  done: boolean
  overdue: boolean
  inProgress: boolean
  isAllDay: boolean
}

export interface WidgetCalendarCell {
  day: string
  num: string
  inMonth: boolean
  isToday: boolean
  hasTask: boolean
}

export interface WidgetSnapshot {
  // Private cache metadata, never sent to the card renderer.
  revision?: string
  timezone?: string
  signedIn: boolean
  today: string
  monthLabel: string
  dayNum: string
  weekdayLabel: string
  dateShort: string
  todoCount: number
  doneCount: number
  totalCount: number
  progressPercent: number
  habitDone: number
  habitTotal: number
  tasks: WidgetTaskItem[]
  schedule: WidgetTaskItem[]
  weekdays: string[]
  calendarCells: WidgetCalendarCell[]
  updatedAt: string
}

export interface WidgetActionTarget {
  route: string
  id: string
  quick: boolean
}

const VALID_ROUTES = ['today', 'todos', 'schedule', 'inbox', 'reports', 'me', 'task', 'capture']
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export function dimensionName(value: number | string | undefined): string {
  if (typeof value === 'string' && /^\d+\*\d+$/.test(value)) return value
  const code = Number(value)
  if (code === 1) return '1*2'
  if (code === 2) return '2*2'
  if (code === 3) return '2*4'
  if (code === 4) return '4*4'
  return '2*4'
}

export function formatMonthTitle(day: string): string {
  if (day.length < 7) return ''
  return Number(day.slice(0, 4)) + '年' + Number(day.slice(5, 7)) + '月'
}

export function formatDateShort(day: string): string {
  if (day.length < 10) return ''
  return Number(day.slice(5, 7)) + '月' + Number(day.slice(8, 10)) + '日'
}

export function weekdayOf(day: string): string {
  if (day.length < 10) return ''
  const idx = new Date(day + 'T00:00:00Z').getUTCDay()
  return '周' + (WEEK[idx] ?? '')
}

export function weekdayHeaders(firstWeekday: number): string[] {
  const start = firstWeekday === 1 ? 1 : 0
  const list: string[] = []
  for (let i = 0; i < 7; i++) list.push(WEEK[(start + i) % 7])
  return list
}

function taskStamp(task: Obj, zone: string): string {
  const due = taskDueIso(task)
  const start = taskStartIso(task)
  return localStamp(due || start, zone)
}

function taskTimeLabel(task: Obj, today: string, zone: string): string {
  const allDay = Boolean(task.isAllDay)
  const dueIso = taskDueIso(task)
  const startIso = taskStartIso(task)
  const due = dueIso ? localStamp(dueIso, zone) : ''
  const start = startIso ? localStamp(startIso, zone) : ''
  const primary = due || start
  if (!primary) return ''
  const day = primary.slice(0, 10)
  const hhmm = primary.slice(11, 16)
  if (day < today) {
    if (day === shiftDay(today, -1)) return '昨天'
    return Number(day.slice(5, 7)) + '/' + Number(day.slice(8, 10))
  }
  if (day === today) {
    if (allDay) return '全天'
    return hhmm === '00:00' ? '今天' : hhmm
  }
  return Number(day.slice(5, 7)) + '/' + Number(day.slice(8, 10))
}

function priorityValue(task: Obj): number {
  const p = Number(task.priority)
  return Number.isFinite(p) && p >= 0 && p <= 3 ? p : 3
}

function toWidgetTask(task: Obj, today: string, zone: string): WidgetTaskItem {
  return {
    id: String(task.id ?? task.taskId ?? ''),
    title: String(task.title ?? '').trim() || '未命名任务',
    time: taskTimeLabel(task, today, zone),
    priority: priorityValue(task),
    done: task.status === 'done',
    overdue: isOverdue(task, today, zone),
    inProgress: task.status === 'doing',
    isAllDay: Boolean(task.isAllDay)
  }
}

function compareTasks(a: WidgetTaskItem, b: WidgetTaskItem, rawMap: Map<string, Obj>, zone: string): number {
  if (a.done !== b.done) return a.done ? 1 : -1
  if (a.overdue !== b.overdue) return a.overdue ? -1 : 1
  if (a.priority !== b.priority) return a.priority - b.priority
  const ra = rawMap.get(a.id)
  const rb = rawMap.get(b.id)
  const sa = ra ? taskStamp(ra, zone) : ''
  const sb = rb ? taskStamp(rb, zone) : ''
  if (sa && sb && sa !== sb) return sa.localeCompare(sb)
  if (sa !== sb) return sa ? -1 : 1
  return a.title.localeCompare(b.title)
}

function compareSchedule(a: WidgetTaskItem, b: WidgetTaskItem, rawMap: Map<string, Obj>, zone: string): number {
  if (a.isAllDay !== b.isAllDay) return a.isAllDay ? -1 : 1
  const ra = rawMap.get(a.id)
  const rb = rawMap.get(b.id)
  const sa = ra ? localStamp(taskStartIso(ra) || taskDueIso(ra), zone) : ''
  const sb = rb ? localStamp(taskStartIso(rb) || taskDueIso(rb), zone) : ''
  if (sa && sb && sa !== sb) return sa.localeCompare(sb)
  if (a.priority !== b.priority) return a.priority - b.priority
  return a.title.localeCompare(b.title)
}

function taskCoversDay(task: Obj, day: string, zone: string): boolean {
  if (task.deletedAt || task.status === 'canceled') return false
  const startIso = taskStartIso(task)
  const dueIso = taskDueIso(task)
  const startStamp = startIso ? localStamp(startIso, zone) : ''
  const dueStamp = dueIso ? localStamp(dueIso, zone) : ''
  const start = startStamp.slice(0, 10)
  const due = dueStamp.slice(0, 10)
  if (!start && !due) return false
  if (start && due) {
    if (day > start && day === due && dueStamp.endsWith('T00:00') && !task.dueAt) return false
    return start <= day && day <= due
  }
  return (due || start) === day
}

export function buildCalendarCells(today: string, firstWeekday: number, monthTasks: Obj[], zone: string): WidgetCalendarCell[] {
  const days = calendarMonthDays(today, firstWeekday === 1 ? 1 : 0)
  const monthPrefix = today.slice(0, 7)
  const marked = new Set<string>()
  for (const task of monthTasks) {
    if (task.deletedAt || task.status === 'canceled' || task.status === 'done') continue
    const startIso = taskStartIso(task)
    const dueIso = taskDueIso(task)
    const startStamp = startIso ? localStamp(startIso, zone) : ''
    const dueStamp = dueIso ? localStamp(dueIso, zone) : ''
    const start = startStamp.slice(0, 10)
    const due = dueStamp.slice(0, 10)
    if (start) marked.add(start)
    if (due && !(start && due > start && dueStamp.endsWith('T00:00') && !task.dueAt)) marked.add(due)
  }
  const cells: WidgetCalendarCell[] = []
  for (const day of days) {
    cells.push({
      day: day,
      num: String(Number(day.slice(8, 10))),
      inMonth: day.slice(0, 7) === monthPrefix,
      isToday: day === today,
      hasTask: marked.has(day)
    })
  }
  // Keep 35 cells (5 rows) when the 6th row contains only next-month overflow days.
  if (cells.length === 42 && cells.slice(35).every((c: WidgetCalendarCell) => !c.inMonth)) {
    return cells.slice(0, 35)
  }
  return cells
}

export function emptyWidgetSnapshot(signedIn: boolean, zone: string = 'Asia/Shanghai',
  firstWeekday: number = 1, todayOverride: string = ''): WidgetSnapshot {
  const today = todayOverride || todayIn(zone)
  return {
    signedIn: signedIn,
    today: today,
    monthLabel: formatMonthTitle(today),
    dayNum: String(Number(today.slice(8, 10))),
    weekdayLabel: weekdayOf(today),
    dateShort: formatDateShort(today),
    todoCount: 0,
    doneCount: 0,
    totalCount: 0,
    progressPercent: 0,
    habitDone: 0,
    habitTotal: 0,
    tasks: [],
    schedule: [],
    weekdays: weekdayHeaders(firstWeekday),
    calendarCells: buildCalendarCells(today, firstWeekday, [], zone),
    updatedAt: ''
  }
}

export function buildWidgetSnapshot(
  todayTasks: Obj[],
  monthTasks: Obj[],
  habits: Obj[],
  zone: string,
  firstWeekday: number,
  doneTodayCount: number = -1,
  todayOverride: string = '',
  taskTotal: number = -1
): WidgetSnapshot {
  const today = todayOverride || todayIn(zone)
  const rawMap = new Map<string, Obj>()
  const activeTodos: WidgetTaskItem[] = []
  const doneInToday: Obj[] = []

  for (const row of todayTasks) {
    if (row.deletedAt || row.status === 'canceled' || row.habitId) continue
    const id = String(row.id ?? '')
    if (!id) continue
    rawMap.set(id, row)
    if (row.status === 'done') {
      doneInToday.push(row)
    } else if (isOpenToday(row, today, zone)) {
      activeTodos.push(toWidgetTask(row, today, zone))
    }
  }

  activeTodos.sort((a: WidgetTaskItem, b: WidgetTaskItem) => compareTasks(a, b, rawMap, zone))

  // Build today's schedule list (prefer tasks anchored on today, timed or all-day, including calendar mirrors)
  const scheduleSeen = new Set<string>()
  const scheduleItems: WidgetTaskItem[] = []
  const pool = monthTasks.length ? monthTasks.concat(todayTasks) : todayTasks
  for (const row of pool) {
    const id = String(row.id ?? row.taskId ?? '')
    if (!id || scheduleSeen.has(id) || row.deletedAt || row.status === 'canceled' || row.status === 'done' || row.habitId) continue
    if (!taskCoversDay(row, today, zone)) continue
    scheduleSeen.add(id)
    rawMap.set(id, row)
    scheduleItems.push(toWidgetTask(row, today, zone))
  }
  scheduleItems.sort((a: WidgetTaskItem, b: WidgetTaskItem) => compareSchedule(a, b, rawMap, zone))

  // Habits summary for today
  const activeHabits = habits.filter((h: Obj) => Boolean(h.active))
  let habitDone = 0
  for (const h of activeHabits) {
    const target = h.kind === 'count' ? Math.max(1, Number(h.targetCount ?? 1)) : 1
    if (typeof h.todayDone === 'number' ? h.todayDone >= target :
      habitDoneToday(todayTasks, String(h.id ?? ''), today, zone)) habitDone++
  }

  const todoCount = taskTotal >= 0 ? taskTotal : activeTodos.length
  const doneCount = doneTodayCount >= 0 ? doneTodayCount : doneInToday.length
  const totalCount = todoCount + doneCount
  const progressPercent = totalCount > 0 ? Math.round((doneCount / totalCount) * 100) : 0
  const calendarSource = monthTasks.length ? monthTasks : todayTasks

  return {
    signedIn: true,
    timezone: zone,
    today: today,
    monthLabel: formatMonthTitle(today),
    dayNum: String(Number(today.slice(8, 10))),
    weekdayLabel: weekdayOf(today),
    dateShort: formatDateShort(today),
    todoCount: todoCount,
    doneCount: doneCount,
    totalCount: totalCount,
    progressPercent: progressPercent,
    habitDone: habitDone,
    habitTotal: activeHabits.length,
    tasks: activeTodos.slice(0, 10),
    schedule: (scheduleItems.length ? scheduleItems : activeTodos).slice(0, 6),
    weekdays: weekdayHeaders(firstWeekday),
    calendarCells: buildCalendarCells(today, firstWeekday, calendarSource, zone),
    updatedAt: localStamp(new Date().toISOString(), zone).slice(11, 16)
  }
}

export function applyOptimisticComplete(snapshot: WidgetSnapshot, taskId: string): WidgetSnapshot {
  if (!taskId) return snapshot
  const existed = snapshot.tasks.some((item: WidgetTaskItem) => item.id === taskId && !item.done)
  const existedSchedule = snapshot.schedule.some((item: WidgetTaskItem) => item.id === taskId && !item.done)
  if (!existed && !existedSchedule) return snapshot
  const tasks = snapshot.tasks.filter((item: WidgetTaskItem) => item.id !== taskId)
  const schedule = snapshot.schedule.filter((item: WidgetTaskItem) => item.id !== taskId)
  const todoCount = Math.max(0, snapshot.todoCount - (existed ? 1 : 0))
  const doneCount = snapshot.doneCount + (existed ? 1 : 0)
  const totalCount = Math.max(snapshot.totalCount, todoCount + doneCount)
  const progressPercent = totalCount > 0 ? Math.round((doneCount / totalCount) * 100) : 0
  return {
    signedIn: snapshot.signedIn,
    timezone: snapshot.timezone,
    today: snapshot.today,
    monthLabel: snapshot.monthLabel,
    dayNum: snapshot.dayNum,
    weekdayLabel: snapshot.weekdayLabel,
    dateShort: snapshot.dateShort,
    todoCount: todoCount,
    doneCount: doneCount,
    totalCount: totalCount,
    progressPercent: progressPercent,
    habitDone: snapshot.habitDone,
    habitTotal: snapshot.habitTotal,
    tasks: tasks,
    schedule: schedule,
    weekdays: snapshot.weekdays,
    calendarCells: snapshot.calendarCells,
    updatedAt: snapshot.updatedAt
  }
}

export function parseWidgetAction(raw: string): WidgetActionTarget | null {
  if (!raw || !raw.trim()) return null
  try {
    const data = JSON.parse(raw) as Record<string, Object>
    const route = typeof data.route === 'string' ? data.route.trim() : ''
    const id = typeof data.id === 'string' ? data.id.trim() : ''
    if (route === 'quick') return { route: 'today', id: '', quick: true }
    if (!VALID_ROUTES.includes(route)) return null
    if (route === 'task' && id && !UUID_RE.test(id)) return null
    return { route: route, id: route === 'task' ? id : '', quick: false }
  } catch {
    return null
  }
}

export function toFormPayload(snapshot: WidgetSnapshot, dimension: string): Record<string, Object> {
  return {
    dimension: dimensionName(dimension),
    signedIn: snapshot.signedIn,
    today: snapshot.today,
    monthLabel: snapshot.monthLabel,
    dayNum: snapshot.dayNum,
    weekdayLabel: snapshot.weekdayLabel,
    dateShort: snapshot.dateShort,
    todoCount: snapshot.todoCount,
    doneCount: snapshot.doneCount,
    totalCount: snapshot.totalCount,
    progressPercent: snapshot.progressPercent,
    habitDone: snapshot.habitDone,
    habitTotal: snapshot.habitTotal,
    tasks: snapshot.tasks as Object,
    schedule: snapshot.schedule as Object,
    weekdays: snapshot.weekdays as Object,
    calendarCells: snapshot.calendarCells as Object,
    updatedAt: snapshot.updatedAt
  }
}
