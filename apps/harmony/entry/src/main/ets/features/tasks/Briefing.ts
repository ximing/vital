import type { Obj } from '../../core/Json'

// Keep dates aligned with packages/dto/src/today-briefing.ts (including shared holidays).
const DATES: Record<string, string> = {
  '2020': '0101 0125 0404 0501 0625 1001 1001',
  '2021': '0101 0212 0404 0501 0614 0921 1001',
  '2022': '0101 0201 0405 0501 0603 0910 1001',
  '2023': '0101 0122 0405 0501 0622 0929 1001',
  '2024': '0101 0210 0404 0501 0610 0917 1001',
  '2025': '0101 0129 0404 0501 0531 1006 1001',
  '2026': '0101 0217 0405 0501 0619 0925 1001',
  '2027': '0101 0206 0405 0501 0609 0915 1001',
  '2028': '0101 0126 0404 0501 0528 1003 1001',
  '2029': '0101 0213 0404 0501 0616 0922 1001',
  '2030': '0101 0203 0405 0501 0605 0912 1001',
  '2031': '0101 0123 0405 0501 0624 1001 1001',
  '2032': '0101 0211 0404 0501 0612 0919 1001',
  '2033': '0101 0131 0404 0501 0601 0908 1001',
  '2034': '0101 0219 0405 0501 0620 0927 1001',
  '2035': '0101 0208 0405 0501 0610 0916 1001',
  '2036': '0101 0128 0404 0501 0530 1004 1001',
  '2037': '0101 0215 0404 0501 0618 0924 1001',
  '2038': '0101 0204 0405 0501 0607 0913 1001',
  '2039': '0101 0124 0405 0501 0527 1002 1001',
  '2040': '0101 0212 0404 0501 0614 0920 1001'
}

export function nearestHoliday(day: string): string {
  const year = day.slice(0, 4)
  const labels = ['元旦', '春节', '清明节', '劳动节', '端午节', '中秋节', '国庆节']
  const dates = (DATES[year] || '0101 - - 0501 - - 1001').split(' ')
  let next = (Number(year) + 1) + '-01-01'
  let label = labels[0]
  dates.forEach((date: string, i: number) => {
    if (date === '-') return
    const value = year + '-' + date.slice(0, 2) + '-' + date.slice(2)
    if (value >= day && value <= next) {
      next = value
      label = labels[i]
    }
  })
  return next.slice(5) + '  ·  ' + label
}

export function condition(code: number): string {
  if ([71, 73, 75, 77, 85, 86].includes(code)) return '雪'
  if ([51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99].includes(code)) return '雨'
  if (code === 45 || code === 48) return '雾'
  if (code === 0) return '晴'
  return code <= 3 ? '多云' : '阴'
}

// These projections follow the shared DTO's today-briefing rules. The caller supplies
// the account's wall-clock conversion, independent of the device's current time zone.
export const PLAN_LABELS = ['逾期', '紧急', '高优先', '中优先']

export class PlanItem {
  task: Obj
  rank: number
  when: string

  constructor(task: Obj, rank: number, when: string) {
    this.task = task
    this.rank = rank
    this.when = when
  }
}

export class DailyPlan {
  entries: PlanItem[] = []
  titles: string[] = []
  counts: number[] = [0, 0, 0, 0, 0]
  picks: Obj[] = []
  tally: string = ''
}

export function dayPlan(tasks: Obj[], recommendations: Obj[], today: string,
  stamp: (iso: string) => string): DailyPlan {
  const plan = new DailyPlan()
  const active = new Set<string>()
  const marked: PlanItem[] = []
  for (const task of tasks) {
    if (task.habitId || task.deletedAt || (task.status !== 'todo' && task.status !== 'doing')) continue
    const due = task.dueAt ? stamp(String(task.dueAt)) : ''
    const start = task.startAt ? stamp(String(task.startAt)) : ''
    if ((!due || due.slice(0, 10) > today) && start.slice(0, 10) !== today) continue
    active.add(String(task.id))
    plan.titles.push(String(task.title))
    const priority = Number(task.priority ?? 3)
    const rank = due && due.slice(0, 10) < today ? 0 : priority >= 0 && priority < 3 ? priority + 1 : 4
    plan.counts[rank]++
    if (rank < 4) marked.push(new PlanItem(task, rank,
      !due || task.isAllDay || due.endsWith('T00:00') ? '' : due.slice(11)))
  }
  plan.entries = marked.sort((a: PlanItem, b: PlanItem) => a.rank - b.rank ||
    String(a.task.dueAt ?? '9999').localeCompare(String(b.task.dueAt ?? '9999')) ||
    String(a.task.title).localeCompare(String(b.task.title), 'zh')).slice(0, 5)
  const tally: string[] = []
  for (let i = 0; i < 4; i++) {
    if (plan.counts[i]) tally.push(PLAN_LABELS[i] + ' ' + plan.counts[i])
  }
  plan.tally = tally.join(' · ')
  plan.picks = recommendations.filter((row: Obj) => active.has(String(row.taskId)))
  return plan
}

export function rotatingPicks(picks: Obj[], offset: number): Obj[] {
  if (picks.length < 2) return picks
  return [picks[offset % picks.length], picks[(offset + 1) % picks.length]]
}

function repeatsTitles(note: string, titles: string[]): boolean {
  let text = note
  for (const name of titles) {
    if (name.trim().length >= 2) text = text.split(name.trim()).join('')
  }
  return text !== note && text.replace(/[今天要做有件待办：:，,。.\s先把和与、]/g, '').length < 8
}

export function moduleRows(input: Obj[], titles: string[], wide: boolean): Obj[][] {
  const fallback: Obj[] = [{ id: 'lead' }, { id: 'weather' }, { id: 'upcoming' }, { id: 'holiday' }, { id: 'focus' }]
  const items: Obj[] = []
  const seen = new Set<string>()
  for (const item of input) {
    const id = String(item.id)
    if (seen.has(id) || !['lead', 'weather', 'upcoming', 'holiday', 'focus', 'note'].includes(id)) continue
    if (id === 'note' && (!String(item.text ?? '').trim() || repeatsTitles(String(item.text), titles))) continue
    seen.add(id)
    items.push(item)
  }
  const result: Obj[][] = []
  const modules = items.length ? items : fallback
  for (let i = 0; i < modules.length; i++) {
    const row: Obj[] = [modules[i]]
    if (wide && i + 1 < modules.length &&
      ((modules[i].id === 'weather' && modules[i + 1].id === 'holiday') ||
       (modules[i].id === 'holiday' && modules[i + 1].id === 'weather'))) row.push(modules[++i])
    result.push(row)
  }
  return result
}

export class AgendaSlot {
  id: string
  title: string
  clock: string
  count: number = 1

  constructor(task: Obj, clock: string) {
    this.id = String(task.id)
    this.title = String(task.title)
    this.clock = clock
  }
}

export class AgendaDay {
  day: string
  slots: AgendaSlot[] = []

  constructor(day: string) {
    this.day = day
  }
}

export function upcomingAgenda(tasks: Obj[], today: string, stamp: (iso: string) => string): AgendaDay[] {
  const byDay = new Map<string, AgendaSlot[]>()
  const end = new Date(Date.parse(today + 'T00:00Z') + 7 * 86400000).toISOString().slice(0, 10)
  for (const task of tasks) {
    if (task.deletedAt || task.status === 'done' || task.status === 'canceled') continue
    const anchor = String(task.dueAt ?? task.startAt ?? '')
    if (!anchor) continue
    const wall = stamp(anchor)
    const day = wall.slice(0, 10)
    if (day <= today || day > end) continue
    const slot = new AgendaSlot(task, task.isAllDay || wall.endsWith('T00:00') ? '' : wall.slice(11))
    const bucket = byDay.get(day)
    if (bucket) bucket.push(slot)
    else byDay.set(day, [slot])
  }
  const result: AgendaDay[] = []
  byDay.forEach((bucket: AgendaSlot[], day: string) => {
    const group = new AgendaDay(day)
    bucket.sort((a: AgendaSlot, b: AgendaSlot) => a.clock.localeCompare(b.clock) ||
      a.title.localeCompare(b.title, 'zh') || a.id.localeCompare(b.id))
    for (const slot of bucket) {
      const last = group.slots[group.slots.length - 1]
      if (last && last.title === slot.title && last.clock === slot.clock) last.count++
      else group.slots.push(slot)
    }
    result.push(group)
  })
  return result.sort((a: AgendaDay, b: AgendaDay) => a.day.localeCompare(b.day))
}

export function habitInstance(tasks: Obj[], habitId: string): Obj | undefined {
  let found: Obj | undefined
  for (const row of tasks) {
    if (row.habitId !== habitId || row.deletedAt || (row.status !== 'todo' && row.status !== 'doing')) continue
    if (!found || String(row.createdAt ?? '') > String(found.createdAt ?? '')) found = row
  }
  return found
}

export function targetFor(habit: Obj): number {
  return habit.kind === 'count' ? Math.max(1, Number(habit.targetCount ?? 1)) : 1
}

// The same card can show a manually named thread, a generated headline and rule-based
// status/next steps. Only name the parts for which the API supplies provenance.
export function threadNotice(thread: Obj): string {
  const headline = typeof thread.agentHeadline === 'string' && !!thread.agentHeadline.trim()
  if (thread.createdBy === 'agent') {
    return headline ? 'AI 生成线程与摘要，请核对' : 'AI 生成线程，请核对'
  }
  return headline ? 'AI 生成摘要，请核对' : ''
}

export function canUndoThread(thread: Obj, now: number = Date.now()): boolean {
  return thread.createdBy === 'agent' && Boolean(thread.undoUntil) && Date.parse(String(thread.undoUntil)) > now
}

// Calendar entries already synchronized to this account are the only source for
// the briefing. Never forward device keys, identifiers, notes or exact coordinates.
export function calendarBrief(tasks: Obj[], today: string, stamp: (iso: string) => string, enabled: boolean): Obj | null {
  if (!enabled) return null
  const events: Obj[] = []
  const seen = new Set<string>()
  const ordered = tasks.filter((row: Obj) => String(row.calendarKey ?? '').startsWith('harmony:') &&
    !row.deletedAt && row.status !== 'canceled').sort((a: Obj, b: Obj) =>
    Date.parse(String(a.startAt ?? a.dueAt)) - Date.parse(String(b.startAt ?? b.dueAt)))
  for (const row of ordered) {
    const title = String(row.title ?? '').trim()
    const iso = String(row.startAt ?? row.dueAt ?? '')
    const key = String(row.calendarKey)
    if (!title || !Number.isFinite(Date.parse(iso)) || seen.has(key)) continue
    const wall = stamp(iso)
    if (wall.slice(0, 10) !== today) continue
    seen.add(key)
    const allDay = Boolean(row.isAllDay)
    events.push({ title: title.slice(0, 120), start: allDay ? today : wall.slice(11), allDay: allDay })
    if (events.length === 20) break
  }
  return { status: 'events', events: events }
}
