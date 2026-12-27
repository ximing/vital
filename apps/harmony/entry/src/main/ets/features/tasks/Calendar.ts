import type { Obj } from '../../core/Json'

// Occurrences can span several days. Keep the original instants for editing while laying
// out the clipped portion visible in each local-day column.
export class Block {
  day: string
  row: Obj
  start: number
  end: number
  until: number
  lane: number = 0
  lanes: number = 1

  constructor(day: string, row: Obj, start: number, end: number) {
    this.day = day
    this.row = row
    this.start = start
    this.until = end
    this.end = Math.min(1440, Math.max(start + 30, end))
  }
}

export function dragSpan(anchor: number, distance: number): number[] {
  const target = Math.min(1425, Math.max(0, anchor + Math.round(distance / 15) * 15))
  return [Math.min(anchor, target), Math.max(anchor, target) + 15]
}

// Use complete columns while keeping date buttons usable on a narrow split pane.
export function visibleDays(width: number): number {
  if (width >= 484) return 7
  if (width >= 394) return 5
  return width >= 340 ? 4 : 3
}

export function firstColumn(selected: number, count: number): number {
  return Math.max(0, Math.min(7 - count, selected - Math.floor(count / 2)))
}

// A drag can leave the window, but it cannot move an event into an invisible
// weekday. A partially visible column is still a valid drop target.
export function weekdayShift(index: number, dx: number, width: number, scrollX: number, visible: number): number {
  if (index < 0 || index > 6 || width <= 0 || visible < 2) return 0
  const first = Math.max(0, Math.floor(scrollX / width + 0.001))
  const last = Math.min(6, Math.ceil(scrollX / width - 0.001) + visible - 1)
  if (index < first || index > last) return 0
  return Math.min(last, Math.max(first, index + Math.round(dx / width))) - index
}

// Moving a 09:07 event preserves :07. An edge instead lands on a quarter-hour,
// limiting the edited end against the real interval, not its minimum visual height.
export function dragMinutes(block: Block, distance: number, edge: string, first: boolean, last: boolean): number {
  if (edge === 'start') {
    if (!first) return 0
    const latest = last ? Math.floor((block.until - 15) / 15) * 15 : 1425
    if (latest < 0) return 0
    const target = Math.round((block.start + distance) / 15) * 15
    return Math.max(0, Math.min(target, latest)) - block.start
  }
  if (edge === 'end') {
    if (!last) return 0
    const earliest = first ? Math.ceil((block.start + 15) / 15) * 15 : 15
    if (earliest > 1440) return 0
    const target = Math.round((block.until + distance) / 15) * 15
    return Math.min(1440, Math.max(target, earliest)) - block.until
  }
  const start = Math.floor(block.start / 15)
  return Math.max(-start, Math.min(95 - start, Math.round(distance / 15))) * 15
}

// Translate a long press into a cell in the same visible week or month. Clamp each
// axis separately so dragging past Sunday never jumps into the following row.
export function dragDay(index: number, width: number, dx: number, dy: number,
  rows: number[] = [], origin: number = 22): number {
  const col = Math.max(0, Math.min(6, index % 7 + Math.round(dx / width)))
  if (!rows.length) return col
  let row = Math.floor(index / 7)
  let y = origin + dy
  while (row > 0 && y < 0) y += rows[--row]
  while (row < rows.length - 1 && y >= rows[row]) y -= rows[row++]
  return row * 7 + col
}

export const WEEK_GAP = 6
export const PREVIEW_HEIGHT = 28
export const PREVIEW_GAP = 3

// A week with no events needs only its date buttons. The hit test and the rendered
// rows use exactly the same pitches, including the space between adjacent weeks.
export function monthRows(days: string[], blocks: Block[]): number[] {
  const sizes = [0, 0, 0, 0, 0, 0]
  const counts = new Map<string, number>()
  for (const block of blocks) {
    const week = Math.floor(days.indexOf(block.day) / 7)
    if (week < 0 || week > 5) continue
    const count = (counts.get(block.day) ?? 0) + 1
    counts.set(block.day, count)
    sizes[week] = Math.max(sizes[week], Math.min(3, count))
  }
  return sizes.map((count: number) => 48 + WEEK_GAP + count * (PREVIEW_HEIGHT + PREVIEW_GAP))
}

export function monthPreview(blocks: Block[]): Block[] {
  // Sort a copy, leaving the chronological order used for collision lanes intact.
  return blocks.slice().sort((a: Block, b: Block) =>
    Number(Boolean(a.row.habitId)) - Number(Boolean(b.row.habitId)) ||
    Number(Boolean(b.row.isAllDay)) - Number(Boolean(a.row.isAllDay)) ||
    a.start - b.start || String(a.row.title).localeCompare(String(b.row.title), 'zh')
  ).slice(0, blocks.length > 3 ? 2 : 3)
}

export function quarterAt(hour: number, y: number, height: number): number {
  return hour * 60 + Math.min(3, Math.max(0, Math.floor(y * 4 / height))) * 15
}

export function place(rows: Obj[], days: string[], stamp: (iso: string) => string): Block[] {
  const blocks: Block[] = []
  for (const row of rows) {
    const start = stamp(String(row.occurrenceAt))
    const end = row.endsAt ? stamp(String(row.endsAt)) : start
    const from = start.slice(0, 10)
    const until = end.slice(0, 10)
    for (const day of days) {
      if (day < from || day > until) continue
      if (day > from && day === until && end.endsWith('T00:00')) continue
      const first = day === from ? Number(start.slice(11, 13)) * 60 + Number(start.slice(14)) : 0
      const last = day === until ? Number(end.slice(11, 13)) * 60 + Number(end.slice(14)) : 1440
      blocks.push(new Block(day, row, first, last))
    }
  }
  blocks.sort((a: Block, b: Block) => a.day.localeCompare(b.day) ||
    Number(Boolean(b.row.isAllDay)) - Number(Boolean(a.row.isAllDay)) || a.start - b.start ||
    a.end - b.end)
  let group: Block[] = []
  let lanes: number[] = []
  let groupEnd = -1
  for (const block of blocks) {
    if (block.row.isAllDay) continue
    if (group.length > 0 && (block.start >= groupEnd || block.day !== group[0].day)) {
      for (const member of group) member.lanes = lanes.length
      group = []
      lanes = []
      groupEnd = -1
    }
    const slot = lanes.findIndex((minute: number) => minute <= block.start)
    block.lane = slot < 0 ? lanes.length : slot
    lanes[block.lane] = block.end
    group.push(block)
    groupEnd = Math.max(groupEnd, block.end)
  }
  for (const member of group) member.lanes = lanes.length
  return blocks
}

export function groupBlocksByDay(blocks: Block[]): Map<string, Block[]> {
  const byDay = new Map<string, Block[]>()
  for (const block of blocks) {
    const bucket = byDay.get(block.day)
    if (bucket) bucket.push(block)
    else byDay.set(block.day, [block])
  }
  return byDay
}

export function applyOptimisticInstance(
  instances: Obj[], taskId: string, occurrenceAt: string, nextStart: string, nextEnd: string
): Obj[] {
  return instances.map((item: Obj) => {
    if (String(item.taskId ?? '') !== taskId || String(item.occurrenceAt ?? '') !== occurrenceAt) return item
    const copy: Obj = {}
    for (const key of Object.keys(item)) copy[key] = item[key]
    copy.occurrenceAt = nextStart
    copy.endsAt = item.endsAt || nextEnd !== nextStart ? nextEnd : null
    return copy
  })
}
