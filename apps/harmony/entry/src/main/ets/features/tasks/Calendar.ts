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
