import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VEventText, VShadow } from '../../design/Tokens'
import { VAction, VIconButton, VSegment, VSectionHeader } from '../../design/Controls'
import { VAvatar } from '../../design/Rows'
import { VCalendarSheet } from '../../design/CalendarSheet'
import { api, ApiError } from '../../core/Api'
import { CoalescedRunner, createCoalescedRunner } from '../../core/Coalesce'
import { guard } from '../../core/Guard'
import { HoverState, emptyHover } from '../../core/NativeBridge'
import { taskWrites } from '../../core/TaskWrites'
import { Obj, flag, num, rows, str } from '../../core/Json'
import {
  applyOptimisticInstance, Block, dragDay, dragMinutes, dragSpan, firstColumn, groupBlocksByDay, monthPreview, monthRows, place, PREVIEW_GAP, PREVIEW_HEIGHT, quarterAt,
  visibleDays, weekdayShift, WEEK_GAP
} from './Calendar'
import { DateField, markTask } from './Controls'
import {
  adjustDraft, atZone, calendarDays, calendarPatch, calendarPath, calendarSource, draftMinutes, labelTime, localStamp, onDay, shiftDay, shiftPeriod,
  shiftBlock, todayIn, toMinute, WEEK
} from './Model'

const HOURS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]
const MODES = ['day', 'week', 'month']
const LABELS = ['日', '周', '月']
const COL = [0, 1, 2, 3, 4, 5, 6]
const HOUR_HEIGHT = 72

@Component
export struct Schedule {
  @Prop pageKey: number = 0
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop @Watch('refresh') revision: number
  @Prop @Watch('clearDrag') paneWidth: number
  @Prop entityId: string
  @Prop showProfile: boolean = false
  @StorageProp('vital_foreground') @Watch('onForegroundChange') appForeground: boolean = true
  @StorageProp('vital.hover') private hover: HoverState = emptyHover()
  go: (route: string, id: string) => void = () => {}
  onDraftContext: (list: string, day: string) => void = () => {}
  @State private view: string = 'week'
  @State private cursor: string = ''
  @State private days: string[] = []
  @State private blocks: Block[] = []
  @State private monthPitches: number[] = monthRows([], [])
  @State private zone: string = 'UTC'
  @State private first: number = 1
  @State private today: string = ''
  @State private loading: boolean = false
  @State private error: string = ''
  @State private draft: boolean = false
  @State private createSheetOpen: boolean = false
  @State private daySheetOpen: boolean = false
  @State private daySheetDate: string = ''
  @State private datePickerOpen: boolean = false
  @State private editing: string = ''
  @State private title: string = ''
  @State private start: string = ''
  @State private due: string = ''
  @State private allDay: boolean = false
  @State private adjustPart: number = 1
  @State private busy: boolean = false
  @State private dragKey: string = ''
  @State private dx: number = 0
  @State private dy: number = 0
  @State private edge: string = ''
  @State private dragPreviewText: string = ''
  @State private dragBubbleX: number = 0
  @State private dragBubbleY: number = 0
  @State private drawing: string = ''
  @State private range: number[] = [0, 15]
  @State private scrollX: number = 0
  @State private nowMinute: number = 0
  @State private chartHeight: number = 410
  @State private dayFrom: string = ''
  @State private dayTo: string = ''
  @State private draggingDay: string = ''
  private rawInstances: Obj[] = []
  private visible: boolean = true
  private source: Obj = {}
  private original: string[] = []
  private proposed: string[] = []
  private firstSlice: boolean = false
  private lastSlice: boolean = false
  private dayDelta: number = 0
  private timeDelta: number = 0
  private closed: boolean = false
  private pendingRefresh: boolean = false
  private blocksByDay: Map<string, Block[]> = new Map<string, Block[]>()
  private allDayByDay: Map<string, Block[]> = new Map<string, Block[]>()
  private timedByDay: Map<string, Block[]> = new Map<string, Block[]>()
  private previewByDay: Map<string, Block[]> = new Map<string, Block[]>()
  private timer: number = -1
  private reposition: number = -1
  private columns: Scroller = new Scroller()
  private hours: Scroller = new Scroller()
  private monthScroll: Scroller = new Scroller()
  private anchor: number = 0
  private generation: number = 0
  private scroller: Scroller = new Scroller()
  private refreshRunner: CoalescedRunner = createCoalescedRunner()
  private unsubWrites: () => void = () => {}

  aboutToAppear(): void {
    this.closed = false
    this.visible = true
    this.startClock()
    this.cursor = todayIn(str(api.user, 'timezone', 'UTC'))
    guard.set('schedule', this.entityId, () => this.checkLeave(), undefined, this.pageKey)
    this.unsubWrites = taskWrites.subscribe(() => {
      if (this.paneActive && !this.closed) this.applyWriteOverlay()
      else this.overlayPending = true
    })
    this.refresh()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.visible = false
    this.stopClock()
    clearTimeout(this.reposition)
    this.generation++
    this.unsubWrites()
    this.unsubWrites = () => {}
    guard.clear('schedule', this.entityId, this.pageKey)
  }

  private overlayPending: boolean = false
  private deferredLoad: boolean = false

  private onPaneActive(): void {
    this.onForegroundChange()
    if (!this.paneActive || this.closed) return
    if (this.deferredLoad) this.refresh()
    else if (this.overlayPending) this.applyWriteOverlay()
    this.overlayPending = false
  }

  private onForegroundChange(): void {
    if (this.closed) return
    if (this.paneActive && this.appForeground && this.visible) {
      this.clock()
      this.startClock()
    } else {
      this.stopClock()
    }
  }

  private startClock(): void {
    if (!this.paneActive || this.closed || !this.visible || !this.appForeground || this.timer >= 0) return
    this.timer = setInterval(() => this.clock(), 60000)
  }

  private stopClock(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer)
      this.timer = -1
    }
  }

  private isDragging(): boolean {
    return Boolean(this.dragKey || this.drawing || this.dayFrom)
  }

  private setBlocks(blocks: Block[]): void {
    const byDay = groupBlocksByDay(blocks)
    const allDay = new Map<string, Block[]>()
    const timed = new Map<string, Block[]>()
    const preview = new Map<string, Block[]>()
    byDay.forEach((items: Block[], day: string) => {
      const ad: Block[] = []
      const tm: Block[] = []
      for (const item of items) {
        if (flag(item.row, 'isAllDay')) ad.push(item)
        else tm.push(item)
      }
      if (ad.length) allDay.set(day, ad)
      if (tm.length) timed.set(day, tm)
      preview.set(day, monthPreview(items))
    })
    this.blocksByDay = byDay
    this.allDayByDay = allDay
    this.timedByDay = timed
    this.previewByDay = preview
    this.blocks = blocks
  }

  private async checkLeave(): Promise<boolean> {
    if (this.busy) return false
    if (!this.draft && (!this.createSheetOpen || !this.title.trim())) return true
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '放弃日程草稿？', message: this.title || '尚未保存日程时间。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃', action: () => {
          this.createSheetOpen = false
          this.draft = false
          resolve(true)
        } }, cancel: () => resolve(false)
      })
    })
  }

  private overlayInstances(instances: Obj[]): Obj[] {
    const out: Obj[] = []
    for (const inst of instances) {
      const id = str(inst, 'taskId')
      if (!id) {
        out.push(inst)
        continue
      }
      const probe: Obj = {}
      probe['id'] = id
      probe['title'] = str(inst, 'title')
      probe['status'] = str(inst, 'status')
      probe['deletedAt'] = inst['deletedAt'] ?? null
      const overlaid = taskWrites.overlay(probe)
      if (str(overlaid, 'deletedAt') || str(overlaid, 'status') === 'canceled') continue
      if (str(overlaid, 'title') !== str(inst, 'title') || str(overlaid, 'status') !== str(inst, 'status')) {
        const copy: Obj = {}
        for (const key of Object.keys(inst)) copy[key] = inst[key]
        copy['title'] = str(overlaid, 'title')
        copy['status'] = str(overlaid, 'status')
        out.push(copy)
      } else {
        out.push(inst)
      }
    }
    return out
  }

  private applyWriteOverlay(): void {
    if (!this.days.length) return
    const placed = place(this.overlayInstances(this.rawInstances), this.days, (iso: string) => localStamp(iso, this.zone))
    this.setBlocks(placed)
    if (this.view === 'month') this.monthPitches = monthRows(this.days, placed)
  }

  private refresh(): Promise<void> {
    return this.refreshRunner(() => this.runRefresh())
  }

  private async runRefresh(): Promise<void> {
    if (!this.cursor || this.closed) return
    if (!this.paneActive) {
      this.deferredLoad = true
      return
    }
    this.deferredLoad = false
    if (this.isDragging()) {
      this.pendingRefresh = true
      return
    }
    this.pendingRefresh = false
    this.onDraftContext('smart:inbox', this.cursor)
    const token = ++this.generation
    if (!this.draft) this.zone = str(api.user, 'timezone', 'UTC')
    this.first = num(api.user, 'weekStartsOn', 1)
    this.clock()
    const days = calendarDays(this.cursor, this.view, this.first)
    if (days.join() !== this.days.join()) {
      this.days = days
      this.setBlocks([])
      if (this.view === 'month') this.monthPitches = monthRows(days, [])
    }
    this.loading = true
    try {
      const result = await api.get(calendarPath(days, this.zone))
      if (token !== this.generation) return
      const instances = rows(result, 'instances')
      this.rawInstances = instances
      if (this.paneActive) this.applyWriteOverlay()
      else this.overlayPending = true
      if (!this.draft) this.error = ''
    } catch (err) {
      if (token === this.generation) this.error = (err as Error).message
    } finally {
      if (token === this.generation) this.loading = false
    }
  }

  private repositionView(view: string): void {
    clearTimeout(this.reposition)
    if (view === 'month') {
      this.reposition = setTimeout(() => {
        if (!this.closed && !this.draft && this.view === 'month') this.revealMonth()
      }, 32)
      return
    }
    // The same Scroll survives transitions between day and week. Wait for the new
    // columns to be measured before centering on the newly selected weekday.
    this.reposition = setTimeout(() => {
      if (this.closed || this.draft || this.view === 'month') return
      this.hours.scrollTo({ xOffset: 0, yOffset: Math.floor(this.nowMinute / 60) * HOUR_HEIGHT, animation: false })
      this.columns.scrollTo({ xOffset: this.initialColumn(), yOffset: 0, animation: false })
    }, 32)
  }

  private open(day: string, view: string): void {
    clearTimeout(this.reposition)
    this.resetDrag(false)
    this.cursor = day
    this.view = view
    this.refresh()
    this.repositionView(view)
  }

  private clock(): void {
    const wall = localStamp(new Date().toISOString(), this.zone)
    const nextToday = wall.slice(0, 10)
    const prevToday = this.today
    this.today = nextToday
    this.nowMinute = toMinute(wall)
    if (prevToday && nextToday !== prevToday) {
      if (this.cursor === prevToday) this.cursor = nextToday
      this.refresh()
    }
  }

  private allDayItems(day: string): Block[] {
    if (!this.blocks.length) return []
    return this.allDayByDay.get(day) ?? []
  }

  private dayPreview(day: string): Block[] {
    if (!this.blocks.length) return []
    return this.previewByDay.get(day) ?? []
  }

  // A split window can fit fewer than seven 44vp dates. Show complete, swipeable
  // columns with the selected day in view. The drag math uses the same pitch.
  private monthColumns(): number {
    return Math.min(7, Math.max(1, Math.floor((this.paneWidth - 2 * VSpace.md + 2) / (VSize.hit + 2))))
  }

  private dateWidth(): number {
    return Math.max(VSize.hit, (this.paneWidth - 2 * VSpace.md + 2) / this.monthColumns() - 2)
  }

  private monthOffset(): number {
    const index = Math.max(0, this.days.indexOf(this.cursor)) % 7
    return firstColumn(index, this.monthColumns()) * (this.dateWidth() + 2)
  }

  private revealMonth(): void {
    this.monthScroll.scrollTo({ xOffset: this.monthOffset(), yOffset: 0, animation: false })
  }

  private beginDate(day: string): void {
    this.resetDrag(false)
    if (this.busy || this.view === 'day') return
    this.dayFrom = day
    this.dayTo = day
  }

  private dragDate(day: string, event: GestureEvent, index: number = -1): void {
    if (this.dayFrom !== day || this.view === 'day') return
    const month = this.view === 'month'
    const w = month ? this.dateWidth() + 2 : this.columnWidth() + 1
    const origin = index < 0 ? 22 : 44 + PREVIEW_GAP + PREVIEW_HEIGHT / 2 + index * (PREVIEW_HEIGHT + PREVIEW_GAP)
    const from = this.days.indexOf(day)
    const target = month ? dragDay(from, w, event.offsetX, event.offsetY, this.monthPitches, origin) :
      from + weekdayShift(from, event.offsetX, w, this.scrollX, visibleDays(this.paneWidth))
    this.dayTo = this.days[target]
  }

  private daySelected(day: string): boolean {
    return this.dayFrom ? (this.dayFrom <= day && day <= this.dayTo) ||
      (this.dayTo <= day && day <= this.dayFrom) : this.cursor === day
  }

  private dropDate(block?: Block): void {
    const from = this.dayFrom
    const to = this.dayTo
    if (from && to) {
      if (block) {
        const shift = this.days.indexOf(to) - this.days.indexOf(from)
        this.resetDrag(false)
        if (shift) this.commitDrag(block, shift, 0, '')
        return
      } else {
        this.resetDrag(false)
        this.create(from < to ? from : to, -1)
        this.due = (from > to ? from : to) + 'T00:00'
        return
      }
    }
    this.clearDrag()
  }

  private cells(day: string): Block[] {
    if (!this.blocks.length) return []
    return this.blocksByDay.get(day) ?? []
  }

  private timed(day: string): Block[] {
    if (!this.blocks.length) return []
    return this.timedByDay.get(day) ?? []
  }

  private columnWidth(): number {
    const columns = this.view === 'day' ? 1 : visibleDays(this.paneWidth)
    return Math.max(56, (this.paneWidth - 64) / columns - 1)
  }

  private initialColumn(): number {
    if (this.view !== 'week') return 0
    const first = firstColumn(this.days.indexOf(this.cursor), visibleDays(this.paneWidth))
    return first * (this.columnWidth() + 1)
  }

  private periodTitle(): string {
    if (!this.cursor) return ''
    const month = Number(this.cursor.slice(5, 7)) + '月'
    if (this.view === 'month') return this.cursor.slice(0, 4) + '年' + month
    if (this.cursor.slice(0, 4) !== this.today.slice(0, 4)) return this.cursor
    return month + Number(this.cursor.slice(8)) + '日'
  }

  private create(day: string, minute: number, end: number = minute + 15): void {
    if (this.busy) return
    this.error = ''
    try {
      this.start = localStamp(onDay(day, Math.max(0, minute), this.zone), this.zone)
      this.due = minute < 0 ? this.start : localStamp(onDay(day, end, this.zone), this.zone)
      this.editing = ''
      this.original = []
      this.proposed = []
      this.title = ''
      this.allDay = minute < 0
      this.adjustPart = 1
      this.draft = false
      this.createSheetOpen = true
    } catch (err) {
      this.error = (err as Error).message
    }
  }

  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message })
    } catch {
      // Ignore toast errors when window is transitioning.
    }
  }

  private async commitDrag(block: Block, shift: number, minutes: number, edge: string): Promise<void> {
    if (str(block.row, 'calendarKey') || this.busy || (!shift && !minutes)) return
    const id = str(block.row, 'taskId')
    const start = str(block.row, 'occurrenceAt')
    const end = str(block.row, 'endsAt') || start
    const allDay = flag(block.row, 'isAllDay')
    let nextStart = ''
    let nextEnd = ''
    try {
      if (allDay) {
        const fromDay = shiftDay(localStamp(start, this.zone).slice(0, 10), shift)
        const untilDay = shiftDay(localStamp(end, this.zone).slice(0, 10), shift)
        nextStart = atZone(fromDay, this.zone)
        nextEnd = atZone(untilDay, this.zone)
      } else {
        const shifted = shiftBlock(start, end, block.day, this.zone, shift, minutes, edge)
        nextStart = shifted[0]
        nextEnd = shifted[1]
      }
    } catch (err) {
      this.error = (err as Error).message
      this.showToast(this.error)
      return
    }
    const prevInstances = this.rawInstances
    const prevBlocks = this.blocks
    const prevPitches = this.monthPitches
    const nextInstances = applyOptimisticInstance(prevInstances, id, start, nextStart, nextEnd)
    const nextPlaced = place(nextInstances, this.days, (iso: string) => localStamp(iso, this.zone))
    this.rawInstances = nextInstances
    this.setBlocks(nextPlaced)
    if (this.view === 'month') this.monthPitches = monthRows(this.days, nextPlaced)
    this.busy = true
    this.error = ''
    try {
      const task = await api.get('/tasks/' + id)
      if (this.closed) return
      const origin = str(task, 'startAt') || str(task, 'dueAt')
      const finish = str(task, 'dueAt') || origin
      const repeat = Boolean(task.recurrence || task.recurrenceKind)
      const stale = allDay ? Date.parse(origin) !== Date.parse(start) && Date.parse(finish) !== Date.parse(start) :
        Date.parse(origin) !== Date.parse(start) || Date.parse(finish) !== Date.parse(end)
      if (str(task, 'calendarKey') || allDay !== flag(task, 'isAllDay') || (!repeat && stale)) {
        throw new Error('日程已在其他地方修改，请刷新后再试')
      }
      const before = allDay && !repeat ? [origin, finish] : [start, end]
      let finalStart = nextStart
      let finalEnd = nextEnd
      if (allDay) {
        finalStart = atZone(shiftDay(localStamp(repeat ? start : origin, this.zone).slice(0, 10), shift), this.zone)
        finalEnd = atZone(shiftDay(localStamp(repeat ? end : finish, this.zone).slice(0, 10), shift), this.zone)
      }
      const patch = calendarPatch(task, before, finalStart, finalEnd, allDay, this.zone)
      if (Object.keys(patch).length) {
        await taskWrites.enqueue(id, async () => {
          await api.patch('/tasks/' + id, patch)
        })
      }
    } catch (err) {
      if (!this.closed) {
        this.rawInstances = prevInstances
        this.setBlocks(prevBlocks)
        this.monthPitches = prevPitches
        const message = (err as ApiError).status === 409 ? '日程已在其他地方修改，已恢复原时间' : (err as Error).message
        this.error = message
        this.showToast(message)
      }
    } finally {
      this.busy = false
    }
  }

  private async move(block: Block, shift: number = 0, minutes: number = 0, edge: string = ''): Promise<void> {
    if (str(block.row, 'calendarKey') || this.busy) return
    this.busy = true
    const id = str(block.row, 'taskId')
    const start = str(block.row, 'occurrenceAt')
    const end = str(block.row, 'endsAt') || start
    try {
      // The calendar response has only occurrences, not the task revision. Read it
      // before editing to retain both endpoints of multi-day, all-day tasks.
      const task = await api.get('/tasks/' + id)
      if (this.closed) return
      const origin = str(task, 'startAt') || str(task, 'dueAt')
      const finish = str(task, 'dueAt') || origin
      const repeat = Boolean(task.recurrence || task.recurrenceKind)
      const allDay = flag(block.row, 'isAllDay')
      const stale = allDay ? Date.parse(origin) !== Date.parse(start) && Date.parse(finish) !== Date.parse(start) :
        Date.parse(origin) !== Date.parse(start) || Date.parse(finish) !== Date.parse(end)
      if (str(task, 'calendarKey') || allDay !== flag(task, 'isAllDay') || (!repeat && stale)) {
        throw new Error('日程已在其他地方修改，请刷新后再试')
      }
      this.original = allDay && !repeat ? [origin, finish] : [start, end]
      this.proposed = []
      if (allDay) {
        const from = localStamp(repeat ? start : origin, this.zone)
        const until = localStamp(repeat ? end : finish, this.zone)
        this.start = shiftDay(from.slice(0, 10), shift) + 'T00:00'
        this.due = shiftDay(until.slice(0, 10), shift) + 'T00:00'
      } else {
        this.proposed = shiftBlock(start, end, block.day, this.zone, shift, minutes, edge)
        this.start = localStamp(this.proposed[0], this.zone)
        this.due = localStamp(this.proposed[1], this.zone)
      }
      this.source = task
      this.title = str(task, 'title')
      this.allDay = allDay
      this.editing = id
      this.adjustPart = 1
      this.draft = true
      this.error = ''
    } catch (err) {
      if (!this.closed) this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private instant(wall: string, index: number): string {
    if (this.allDay) return atZone(wall.slice(0, 10), this.zone)
    const exact = this.proposed[index]
    if (exact && localStamp(exact, this.zone) === wall) return exact
    return atZone(wall, this.zone)
  }

  private async save(): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      if (!this.title.trim()) throw new Error('请填写标题')
      if (!this.start || !this.due) throw new Error('请设置起止时间')
      const start = this.instant(this.start, 0)
      const end = this.instant(this.due, 1)
      if (Date.parse(end) < Date.parse(start)) throw new Error('结束不能早于开始')
      let wrote = false
      let createdTask: Obj | null = null
      if (this.editing) {
        const patch = calendarPatch(this.source, this.original, start, end, this.allDay, this.zone)
        if (Object.keys(patch).length) {
          await taskWrites.enqueue(this.editing, async () => {
            await api.patch('/tasks/' + this.editing, patch)
          })
          wrote = true
        }
      } else {
        const body: Obj = { startAt: start, dueAt: end, isAllDay: this.allDay, timezone: this.zone }
        const inbox = rows(await api.getShared('/lists')).find((row: Obj) => str(row, 'kind') === 'inbox')
        if (!inbox) throw new Error('没有可用的默认清单')
        body.listId = str(inbox, 'id')
        body.title = this.title.trim()
        createdTask = await api.post('/tasks', body)
        markTask('createdTask')
        wrote = true
      }
      const targetDay = this.start.slice(0, 10)
      const nextDays = calendarDays(targetDay, this.view, this.first)
      if (wrote) {
        let nextInstances = this.rawInstances
        if (this.editing && this.original.length) {
          nextInstances = applyOptimisticInstance(nextInstances, this.editing, this.original[0], start, end)
            .map((item: Obj) => {
              if (str(item, 'taskId') !== this.editing) return item
              const copy: Obj = {}
              for (const k of Object.keys(item)) copy[k] = item[k]
              copy.isAllDay = this.allDay
              return copy
            })
        } else if (createdTask) {
          const newInst: Obj = {}
          newInst['taskId'] = str(createdTask, 'id', 'local-' + Date.now())
          newInst['title'] = this.title.trim()
          newInst['occurrenceAt'] = start
          newInst['endsAt'] = this.allDay || end === start ? null : end
          newInst['isAllDay'] = this.allDay
          nextInstances = nextInstances.concat([newInst])
        }
        this.rawInstances = nextInstances
        this.days = nextDays
        const placed = place(nextInstances, nextDays, (iso: string) => localStamp(iso, this.zone))
        this.setBlocks(placed)
        if (this.view === 'month') this.monthPitches = monthRows(nextDays, placed)
      }
      this.cursor = targetDay
      this.draft = false
      this.createSheetOpen = false
      this.repositionView(this.view)
    } catch (err) {
      this.error = (err as ApiError).status === 409 ? '日程已在其他地方修改，请取消并重新调整。' : (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private blockKey(block: Block): string {
    return block.day + str(block.row, 'taskId') + str(block.row, 'occurrenceAt')
  }

  private clearDrag(): void {
    this.resetDrag(true)
  }

  private resetDrag(flushPending: boolean): void {
    this.dragKey = ''
    this.draggingDay = ''
    this.dayDelta = 0
    this.timeDelta = 0
    this.firstSlice = false
    this.lastSlice = false
    this.dayFrom = ''
    this.dayTo = ''
    this.drawing = ''
    this.edge = ''
    this.dx = 0
    this.dy = 0
    this.dragPreviewText = ''
    this.dragBubbleX = 0
    this.dragBubbleY = 0
    if (flushPending && this.pendingRefresh && !this.closed) {
      this.pendingRefresh = false
      this.refresh()
    }
  }

  private updateDragBubble(block: Block): void {
    let startMin = block.start
    let endMin = block.until
    if (this.edge === 'start') {
      startMin = Math.max(0, Math.min(1440, block.start + this.timeDelta))
    } else if (this.edge === 'end') {
      endMin = Math.max(0, Math.min(1440, block.until + this.timeDelta))
    } else {
      const duration = Math.max(0, block.until - block.start)
      startMin = Math.max(0, Math.min(1440, block.start + this.timeDelta))
      endMin = Math.min(1440, startMin + duration)
    }
    const timePart = endMin > startMin ? labelTime(startMin) + '–' + labelTime(endMin) : labelTime(startMin)
    if (this.dayDelta !== 0) {
      const targetDay = shiftDay(block.day, this.dayDelta)
      this.dragPreviewText = '周' + WEEK[new Date(targetDay + 'T00:00Z').getUTCDay()] + ' ' + timePart
    } else {
      this.dragPreviewText = timePart
    }
    const blockY = block.start * HOUR_HEIGHT / 60 + (this.edge !== 'end' ? this.dy : 0)
    this.dragBubbleY = blockY >= 28 ? blockY - 26 : blockY + this.blockHeight(block) + 4
    this.dragBubbleX = Math.max(0, block.lane * this.columnWidth() / block.lanes + this.dx)
  }

  private pickEdge(block: Block, event: GestureEvent): void {
    this.resetDrag(false)
    if (this.busy || str(block.row, 'calendarKey')) return
    this.dragKey = this.blockKey(block)
    this.draggingDay = block.day
    if (str(block.row, 'endsAt') && event.fingerList.length) {
      const end = localStamp(str(block.row, 'endsAt'), this.zone)
      this.firstSlice = localStamp(str(block.row, 'occurrenceAt'), this.zone).startsWith(block.day)
      this.lastSlice = end.startsWith(block.day) || end === shiftDay(block.day, 1) + 'T00:00'
      const y = event.fingerList[0].localY
      const height = this.blockHeight(block)
      const band = Math.min(16, height / 3)
      if (y <= band && this.firstSlice) this.edge = 'start'
      if (y >= height - band && this.lastSlice) this.edge = 'end'
    }
    this.updateDragBubble(block)
  }

  private blockHeight(block: Block): number {
    const delta = this.dragKey !== this.blockKey(block) ? 0 :
      this.edge === 'start' ? -this.dy : (this.edge === 'end' ? this.dy : 0)
    const end = delta ? block.until : block.end
    return Math.max(16, (end - block.start) * HOUR_HEIGHT / 60 - 2 + delta)
  }

  private begin(day: string, hour: number, event: GestureEvent): void {
    const y = event.fingerList.length ? event.fingerList[0].localY : 0
    this.drawing = day
    this.anchor = quarterAt(hour, y, HOUR_HEIGHT)
    this.range = dragSpan(this.anchor, 0)
  }

  private finishRange(): void {
    if (this.drawing) this.create(this.drawing, this.range[0], this.range[1])
    this.clearDrag()
  }

  private drag(block: Block, event: GestureEvent): void {
    if (this.dragKey !== this.blockKey(block)) return
    const width = this.columnWidth() + 1
    this.dayDelta = this.view === 'day' || this.edge ? 0 : weekdayShift(this.days.indexOf(block.day),
      event.offsetX, width, this.scrollX, visibleDays(this.paneWidth))
    this.timeDelta = dragMinutes(block, event.offsetY * 60 / HOUR_HEIGHT, this.edge, this.firstSlice, this.lastSlice)
    this.dx = this.dayDelta * width
    this.dy = this.timeDelta * HOUR_HEIGHT / 60
    this.updateDragBubble(block)
  }

  private drop(block: Block): void {
    const matched = this.dragKey === this.blockKey(block)
    const dDay = this.dayDelta
    const dMin = this.timeDelta
    const edge = this.edge
    if (matched && (dDay || dMin)) {
      this.resetDrag(false)
      this.commitDrag(block, dDay, dMin, edge)
      return
    }
    this.clearDrag()
  }

  private inlineModes(): boolean {
    return !this.showProfile ? this.paneWidth >= 450 : this.paneWidth >= 560
  }

  private inlineArrows(): boolean {
    return !this.showProfile ? this.paneWidth >= 340 : this.paneWidth >= 420
  }

  @Builder
  navBar() {
    // Unified Schedule top navigation bar: clickable date title + mode (wide) / today / arrows / add / avatar
    Row({ space: 2 }) {
      Row({ space: 4 }) {
        Text(this.periodTitle() || '日程')
          .fontSize(this.paneWidth < 340 ? VType.title : (this.inlineModes() && this.paneWidth < 520 ? 19 : VType.hero))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
      }.layoutWeight(1).constraintSize({ minHeight: VSize.hit }).accessibilityText('选择日期 ' + this.cursor)
        .onClick(() => {
          this.datePickerOpen = true
        })
      if (!this.draft) {
        if (this.inlineModes()) {
          Column() {
            this.modePicker()
          }.width(142).margin({ right: VSpace.xs })
        }
        if (this.paneWidth >= 340) {
          VAction({ mode: 'choice', active: this.cursor === this.today, label: '今', tap: () => this.open(this.today, this.view) })
        }
        if (this.inlineArrows()) {
          VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '上一' + LABELS[MODES.indexOf(this.view)],
            tap: () => this.open(shiftPeriod(this.cursor, this.view, -1), this.view) })
          VIconButton({ glyph: $r('sys.symbol.chevron_right'), label: '下一' + LABELS[MODES.indexOf(this.view)],
            tap: () => this.open(shiftPeriod(this.cursor, this.view, 1), this.view) })
        }
        VIconButton({ glyph: $r('sys.symbol.plus'), label: '新建任务', tap: () => this.go('task', '') })
      }
      if (this.showProfile) {
        Button({ type: ButtonType.Circle }) {
          VAvatar({ name: str(api.user, 'displayName'), url: str(api.user, 'avatarUrl'), small: true })
        }.padding(0).height(VSize.hit).width(VSize.hit).backgroundColor(Color.Transparent).accessibilityText('我的')
          .id('tab-me-schedule').onClick(() => this.go('me', ''))
      }
    }.width('100%').constraintSize({ minHeight: VSize.nav })
      .padding({ left: this.paneWidth < 340 ? VSpace.md : VSpace.lg, right: VSpace.xs })
  }

  @Builder
  period() {
    if (!this.inlineModes()) {
      if (!this.inlineArrows()) {
        Row({ space: VSpace.xs }) {
          Column() {
            this.modePicker()
          }.layoutWeight(1)
          if (this.paneWidth < 340) {
            VAction({ mode: 'choice', active: this.cursor === this.today, label: '今', tap: () => this.open(this.today, this.view) })
          }
          VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '上一' + LABELS[MODES.indexOf(this.view)],
            tap: () => this.open(shiftPeriod(this.cursor, this.view, -1), this.view) })
          VIconButton({ glyph: $r('sys.symbol.chevron_right'), label: '下一' + LABELS[MODES.indexOf(this.view)],
            tap: () => this.open(shiftPeriod(this.cursor, this.view, 1), this.view) })
        }.width('100%')
      } else {
        this.modePicker()
      }
    }
  }

  @Builder
  modePicker() {
    VSegment({ labels: LABELS, selected: MODES.indexOf(this.view),
      select: (index: number) => this.open(this.cursor, MODES[index]) })
  }

  @Builder
  dayItem(block: Block, index: number) {
    Text(str(block.row, 'title')).fontSize(VType.caption).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .fontColor($r('app.color.deep')).backgroundColor(str(block.row, 'calendarKey') ?
        $r('app.color.mutedSurface') : $r('app.color.accentSoft'))
      .width('100%').height(this.view === 'month' ? PREVIEW_HEIGHT : 44).borderRadius(VRadius.small)
      .padding({ left: 4, right: 4 }).accessibilityText(block.day + ' ' + str(block.row, 'title'))
      .onClick(() => this.go('task', str(block.row, 'taskId')))
      .gesture(GestureGroup(GestureMode.Sequence,
        LongPressGesture({ duration: 220 }).onAction(() => {
          if (!str(block.row, 'calendarKey')) this.beginDate(block.day)
        }),
        PanGesture({ direction: PanDirection.All }).onActionUpdate((e: GestureEvent) => {
          if (!str(block.row, 'calendarKey')) this.dragDate(block.day, e, index)
        }).onActionEnd(() => this.dropDate(block))
      ).onCancel(() => this.clearDrag()))
  }

  @Builder
  dateTarget(day: string) {
    Text(this.view === 'month' ? String(Number(day.slice(8))) : '＋')
      .fontSize(this.view === 'month' ? VType.body : VSize.icon).fontWeight(day === this.today ? FontWeight.Bold : FontWeight.Medium)
      .textAlign(TextAlign.Center).height(VSize.hit).width('100%')
      .fontColor(this.daySelected(day) ? $r('app.color.deep') :
        (day === this.today ? $r('app.color.accent') : $r('app.color.ink')))
      .accessibilityText(day + (this.view === 'month' ? ' 查看当天' : ' 添加全天日程'))
      .onClick(() => {
        if (this.view === 'month') this.open(day, 'day')
        else this.create(day, -1)
      })
      .gesture(GestureGroup(GestureMode.Sequence,
        LongPressGesture({ duration: 220 }).onAction(() => this.beginDate(day)),
        PanGesture({ direction: PanDirection.All }).onActionUpdate((e: GestureEvent) => this.dragDate(day, e))
          .onActionEnd(() => this.dropDate())
      ).onCancel(() => this.clearDrag()))
  }

  @Builder
  calendar() {
    Column({ space: VSpace.xs }) {
      Text(this.monthColumns() < 7 ? '左右滑动看整周，长按拖选，拖动日程改期' : '点日期查看当天，长按拖选多天，拖动日程改期')
        .fontSize(VType.caption).fontColor($r('app.color.subtle')).padding({ left: VSpace.xs, top: VSpace.xs })
      Scroll(this.monthScroll) {
        Column({ space: WEEK_GAP }) {
          Row({ space: 2 }) {
            ForEach(COL, (col: number) => {
              Text(WEEK[(col + this.first) % 7]).width(this.dateWidth()).textAlign(TextAlign.Center)
                .fontColor($r('app.color.subtle')).fontSize(VType.caption).fontWeight(FontWeight.Medium).height(VSize.action)
            }, (col: number) => String(col))
          }
          ForEach([0, 1, 2, 3, 4, 5], (week: number) => {
            Row({ space: 2 }) {
              ForEach(this.days.slice(week * 7, week * 7 + 7), (day: string) => {
                Column({ space: PREVIEW_GAP }) {
                  this.dateTarget(day)
                  ForEach(this.dayPreview(day), (item: Block, index: number) => {
                    this.dayItem(item, index)
                  }, (item: Block) => this.blockKey(item) + ':' + str(item.row, 'title'))
                  if (this.cells(day).length > 3) {
                    Text('+' + (this.cells(day).length - 2)).fontSize(VType.micro).fontWeight(FontWeight.Medium)
                      .width('100%').textAlign(TextAlign.Center)
                      .fontColor($r('app.color.deep'))
                      .accessibilityText('查看 ' + day + ' 的全部日程').height(PREVIEW_HEIGHT).onClick(() => {
                        this.daySheetDate = day
                        this.daySheetOpen = true
                      })
                  }
                }.width(this.dateWidth()).height(this.monthPitches[week] - WEEK_GAP).borderRadius(VRadius.control)
                  .padding({ left: 2, right: 2 })
                  .backgroundColor(this.daySelected(day) ? $r('app.color.selected') :
                    (day === this.today ? $r('app.color.accentSoft') : $r('app.color.secondarySurface')))
                  .border({ width: day === this.today || this.daySelected(day) ? 0.75 : 0.5,
                    color: day === this.today ? $r('app.color.accent') : $r('app.color.line') })
                  .opacity(day.slice(0, 7) === this.cursor.slice(0, 7) ? 1 : 0.45)
              }, (day: string) => day)
            }
          }, (week: number) => 'w' + week)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
        .initialOffset({ xOffset: this.monthOffset(), yOffset: 0 })
        .onAreaChange((from: Area, to: Area) => {
          if (Number(from.width) !== Number(to.width)) this.revealMonth()
        })
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: VSpace.xs, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.sm })
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
  }

  @Builder
  agenda() {
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.xs }) {
        VSectionHeader({
          title: Number(this.cursor.slice(5, 7)) + '月' + Number(this.cursor.slice(8)) + '日',
          count: this.cells(this.cursor).length + ' 项',
          tone: 'accent'
        }).layoutWeight(1)
        VAction({ mode: 'plain', label: '＋ 全天', tap: () => this.create(this.cursor, -1) })
        VAction({ mode: 'plain', label: '＋ 时段', tap: () => this.create(this.cursor, 540, 600) })
      }.width('100%').margin({ top: VSpace.sm })
      if (this.cells(this.cursor).length) {
        Column() {
          ForEach(this.cells(this.cursor), (block: Block) => {
            Column() {
              Row({ space: VSpace.sm }) {
                Row({ space: VSpace.md }) {
                  Row().width(3).height(30).borderRadius(2)
                    .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.subtle') : $r('app.color.accent'))
                  Column({ space: 2 }) {
                    Text(flag(block.row, 'isAllDay') ? '全天' : labelTime(block.start))
                      .fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
                    if (!flag(block.row, 'isAllDay') && str(block.row, 'endsAt')) {
                      Text(labelTime(block.until)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                    }
                  }.constraintSize({ minWidth: VSize.timeColumn }).alignItems(HorizontalAlign.Start)
                  Column({ space: 2 }) {
                    Text(str(block.row, 'title')).fontSize(VType.body).fontWeight(FontWeight.Medium)
                      .lineHeight('21fp').fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (str(block.row, 'calendarKey')) {
                      Text('来自' + calendarSource(block.row)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                }.layoutWeight(1).constraintSize({ minHeight: 52 })
                  .onClick(() => this.go('task', str(block.row, 'taskId')))
                if (!str(block.row, 'calendarKey')) {
                  VAction({ mode: 'choice', label: '调整', tap: () => this.move(block) })
                }
              }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
              Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: VSpace.md })
            }.width('100%')
          }, (block: Block) => this.blockKey(block) + ':' + str(block.row, 'title') + ':' + block.start + ':' + block.until)
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card).clip(true)
      } else if (!this.loading) {
        Column({ space: VSpace.xs }) {
          SymbolGlyph($r('sys.symbol.calendar')).fontSize(24).fontColor([$r('app.color.subtle')])
          Text('这一天还没有安排').fontSize(VType.label).fontColor($r('app.color.muted'))
        }.width('100%').padding({ top: VSpace.xl, bottom: VSpace.xl })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .border({ width: 0.5, color: $r('app.color.line') })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private isPointEvent(block: Block): boolean {
    if (block.until - block.start <= 15) return true
    if (!str(block.row, 'endsAt') && (!str(block.row, 'dueAt') || !str(block.row, 'startAt'))) return true
    return false
  }

  private eventLines(block: Block): number {
    const ui = this.getUIContext()
    return VEventText.lines(this.blockHeight(block), ui.px2vp(ui.fp2px(VEventText.lineFp)))
  }

  private eventTimeRange(block: Block): string {
    if (str(block.row, 'endsAt') && block.until > block.start) {
      return labelTime(block.start) + '–' + labelTime(block.until)
    }
    return labelTime(block.start)
  }

  @Builder
  pointChip(block: Block) {
    Row({ space: 4 }) {
      Circle().width(6).height(6)
        .fill(str(block.row, 'calendarKey') ? $r('app.color.subtle') : $r('app.color.accent'))
      Text(str(block.row, 'title'))
        .fontSize('12vp')
        .lineHeight('14vp')
        .fontWeight(FontWeight.Medium)
        .fontColor(str(block.row, 'status') === 'done' ? $r('app.color.subtle') : $r('app.color.deep'))
        .decoration({ type: str(block.row, 'status') === 'done' ? TextDecorationType.LineThrough : TextDecorationType.None })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.columnWidth() / block.lanes >= 120) {
        Text(labelTime(block.start))
          .fontSize('11vp')
          .lineHeight('14vp')
          .fontColor($r('app.color.muted'))
          .maxLines(1)
      }
    }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 6, right: 6 })
      .height(22)
      .width(Math.max(4, this.columnWidth() / block.lanes - 2))
      .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.mutedSurface') : $r('app.color.accentSoft'))
      .borderRadius(VRadius.pill)
      .border({ width: 0.75, color: str(block.row, 'calendarKey') ? $r('app.color.line') : $r('app.color.accent') })
      .opacity(str(block.row, 'status') === 'done' ? 0.6 : 1)
      .clip(true)
      .accessibilityText(this.eventTimeRange(block) + ' ' + str(block.row, 'title'))
      .position({ x: block.lane * this.columnWidth() / block.lanes, y: block.start * HOUR_HEIGHT / 60 })
      .translate({ x: this.dragKey === this.blockKey(block) ? this.dx : 0,
        y: this.dragKey === this.blockKey(block) && this.edge !== 'end' ? this.dy : 0 })
      .zIndex(this.dragKey === this.blockKey(block) ? 3 : 1)
      .onClick(() => this.go('task', str(block.row, 'taskId')))
      .gesture(GestureGroup(GestureMode.Sequence,
        LongPressGesture({ duration: 220 }).onAction((e: GestureEvent) => this.pickEdge(block, e)),
        PanGesture({ direction: PanDirection.All }).onActionUpdate((event: GestureEvent) => this.drag(block, event))
          .onActionEnd(() => this.drop(block))
      ).onCancel(() => this.clearDrag()))
  }

  @Builder
  event(block: Block) {
    if (this.isPointEvent(block) && !(this.dragKey === this.blockKey(block) && this.edge)) {
      this.pointChip(block)
    } else {
      Stack({ alignContent: Alignment.TopStart }) {
        Column() {
          Text(str(block.row, 'title'))
            .fontSize(this.blockHeight(block) < VEventText.compactHeight ? '12vp' : VType.caption)
            .lineHeight(this.blockHeight(block) < VEventText.compactHeight ? '14vp' : VEventText.lineFp + 'fp')
            .fontWeight(FontWeight.Medium)
            .fontColor(str(block.row, 'status') === 'done' ? $r('app.color.subtle') : $r('app.color.deep'))
            .decoration({ type: str(block.row, 'status') === 'done' ? TextDecorationType.LineThrough : TextDecorationType.None })
            .maxLines(this.eventLines(block) >= 2 ? this.eventLines(block) - 1 : 1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.eventLines(block) >= 2) {
            Text(this.eventTimeRange(block))
              .fontSize(VType.micro)
              .lineHeight(VEventText.lineFp + 'fp')
              .fontColor($r('app.color.muted'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.width('100%').height('100%').alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Start)
          .padding({ left: VSpace.xs + 2, right: VSpace.xs,
            top: VEventText.inset(this.blockHeight(block)), bottom: VEventText.inset(this.blockHeight(block)) })
        if (!str(block.row, 'calendarKey') && this.blockHeight(block) >= 36) {
          Column() {
            Row().width(22).height(2.5).borderRadius(1.5)
              .backgroundColor($r('app.color.accent'))
              .opacity(this.dragKey === this.blockKey(block) && this.edge === 'start' ? 0.95 : 0.42)
            Blank()
            Row().width(22).height(2.5).borderRadius(1.5)
              .backgroundColor($r('app.color.accent'))
              .opacity(this.dragKey === this.blockKey(block) && this.edge === 'end' ? 0.95 : 0.42)
          }.width('100%').height('100%').alignItems(HorizontalAlign.Center)
            .padding({ top: 2, bottom: 2 }).hitTestBehavior(HitTestMode.None)
        }
      }
        .accessibilityText(this.eventTimeRange(block) + ' ' + str(block.row, 'title'))
        .height(this.blockHeight(block))
        .width(Math.max(4, this.columnWidth() / block.lanes - 2))
        .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.mutedSurface') : $r('app.color.accentSoft'))
        .opacity(str(block.row, 'status') === 'done' ? 0.6 : 1)
        .borderRadius(VRadius.small).clip(true)
        .border({ width: { left: 3 }, color: str(block.row, 'calendarKey') ? $r('app.color.subtle') : $r('app.color.accent') })
        .position({ x: block.lane * this.columnWidth() / block.lanes, y: block.start * HOUR_HEIGHT / 60 })
        .translate({ x: this.dragKey === this.blockKey(block) ? this.dx : 0,
          y: this.dragKey === this.blockKey(block) && this.edge !== 'end' ? this.dy : 0 })
        .zIndex(this.dragKey === this.blockKey(block) ? 3 : 1)
        .onClick(() => this.go('task', str(block.row, 'taskId')))
        .gesture(GestureGroup(GestureMode.Sequence,
          LongPressGesture({ duration: 220 }).onAction((e: GestureEvent) => this.pickEdge(block, e)),
          PanGesture({ direction: PanDirection.All }).onActionUpdate((event: GestureEvent) => this.drag(block, event))
            .onActionEnd(() => this.drop(block))
        ).onCancel(() => this.clearDrag()))
    }
  }

  @Builder
  grid() {
    Column({ space: VSpace.xs }) {
      if (this.dragPreviewText) {
        Row({ space: VSpace.xs }) {
          SymbolGlyph($r('sys.symbol.clock')).fontSize(13).fontColor([$r('app.color.deep')])
          Text((this.edge ? '调整时段 ' : '移至 ') + this.dragPreviewText)
            .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
        }.padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 })
          .borderRadius(VRadius.pill).backgroundColor($r('app.color.accentSoft'))
      } else {
        Text('点空白新建，长按拖动日程或拉动上下边缘调整时间')
          .fontSize(VType.caption).fontColor($r('app.color.subtle')).padding({ left: VSpace.xs })
      }
      Column() {
        Scroll(this.columns) {
          Column() {
            Row({ space: 1 }) {
              Text('全天').fontSize(VType.micro).fontColor($r('app.color.subtle')).width(40).textAlign(TextAlign.Center)
                .alignSelf(ItemAlign.Stretch).padding({ top: 66 }).backgroundColor($r('app.color.secondarySurface'))
                .translate({ x: this.scrollX }).zIndex(5)
              ForEach(this.days, (day: string) => {
                Column({ space: 2 }) {
                  Column({ space: 2 }) {
                    Text('周' + WEEK[new Date(day + 'T00:00Z').getUTCDay()])
                      .fontSize(VType.micro).fontColor(day === this.today ? $r('app.color.deep') : $r('app.color.subtle'))
                    Text(String(Number(day.slice(8)))).fontSize(VType.label).fontWeight(FontWeight.Medium)
                      .width(28).height(28).borderRadius(14).textAlign(TextAlign.Center)
                      .fontColor(day === this.cursor ? $r('app.color.onAccent') :
                        (day === this.today ? $r('app.color.deep') : $r('app.color.ink')))
                      .backgroundColor(day === this.cursor ? $r('app.color.accent') :
                        (day === this.today ? $r('app.color.accentSoft') : Color.Transparent))
                  }.width('100%').padding({ top: VSpace.xs, bottom: 2 }).constraintSize({ minHeight: VSize.hit })
                    .accessibilityText(day).accessibilitySelected(day === this.cursor)
                    .onClick(() => this.open(day, 'day'))
                  Column({ space: 2 }) {
                    this.dateTarget(day)
                    ForEach(this.allDayItems(day), (item: Block) => {
                      this.dayItem(item, -1)
                    }, (item: Block) => this.blockKey(item) + ':' + str(item.row, 'title'))
                  }.width('100%').borderRadius(VRadius.small).padding({ left: 2, right: 2 })
                    .backgroundColor(this.daySelected(day) ? $r('app.color.selected') : $r('app.color.surface'))
                }.width(this.columnWidth())
              }, (day: string) => day)
            }.alignItems(VerticalAlign.Top).backgroundColor($r('app.color.secondarySurface'))
            Divider().strokeWidth(0.5).color($r('app.color.line'))
            Scroll(this.hours) {
              Row({ space: 1 }) {
                Column() {
                  ForEach(HOURS, (h: number) => {
                    Text(labelTime(h * 60)).fontSize(VType.micro).fontColor($r('app.color.subtle'))
                      .height(HOUR_HEIGHT).align(Alignment.TopStart).padding({ left: 4, top: 2 })
                  }, (h: number) => 'h' + h)
                }.width(40).backgroundColor($r('app.color.secondarySurface')).translate({ x: this.scrollX }).zIndex(5)
                ForEach(this.days, (day: string) => {
                  this.hourColumn(day)
                }, (day: string) => 'col:' + day)
              }
            }.width(40 + this.days.length * (this.columnWidth() + 1)).height(this.chartHeight)
              .edgeEffect(VScroll.edge, VScroll.nested)
              .initialOffset({ xOffset: 0, yOffset: Math.floor(this.nowMinute / 60) * HOUR_HEIGHT })
              .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
          }
        }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
          .initialOffset({ xOffset: this.initialColumn(), yOffset: 0 })
          .onAppear(() => this.scrollX = this.initialColumn())
          .onDidScroll(() => this.scrollX = this.columns.currentOffset().xOffset)
          .onAreaChange((from: Area, to: Area) => {
            if (Number(from.width) !== Number(to.width)) {
              this.columns.scrollTo({ xOffset: this.initialColumn(), yOffset: 0, animation: false })
              this.scrollX = this.columns.currentOffset().xOffset
            }
          })
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card).clip(true)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  hourColumn(day: string) {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        ForEach(HOURS, (h: number) => {
          Row().width('100%').height(HOUR_HEIGHT)
            .backgroundColor(day === this.cursor && this.view === 'week' ? $r('app.color.secondarySurface') : $r('app.color.surface'))
            .border({ width: { top: 0.5 }, color: $r('app.color.line') })
            .onClick((e: ClickEvent) => this.create(day, quarterAt(h, e.y, HOUR_HEIGHT)))
            .gesture(GestureGroup(GestureMode.Sequence,
              LongPressGesture({ duration: 220 }).onAction((e: GestureEvent) => this.begin(day, h, e)),
              PanGesture({ direction: PanDirection.Vertical }).onActionUpdate((e: GestureEvent) => {
                this.range = dragSpan(this.anchor, e.offsetY * 60 / HOUR_HEIGHT)
              }).onActionEnd(() => this.finishRange())
            ).onCancel(() => this.clearDrag()))
        }, (h: number) => 'cell:' + day + ':' + h)
      }.width('100%')
      if (this.drawing === day) {
        Text(labelTime(this.range[0]) + ' – ' + labelTime(this.range[1]))
          .fontColor($r('app.color.onAccent')).fontSize(VType.micro).fontWeight(FontWeight.Medium)
          .width('100%').padding({ left: 4, top: 2 })
          .height((this.range[1] - this.range[0]) * HOUR_HEIGHT / 60)
          .position({ x: 0, y: this.range[0] * HOUR_HEIGHT / 60 }).zIndex(4)
          .backgroundColor($r('app.color.accent')).opacity(0.9).borderRadius(VRadius.small).hitTestBehavior(HitTestMode.None)
      }
      ForEach(this.timed(day), (item: Block) => {
        this.event(item)
      }, (item: Block) => this.blockKey(item) + ':' + item.start + ':' + item.end + ':' + item.lane + ':' + item.lanes + ':' + str(item.row, 'title'))
      if (this.draggingDay === day && this.dragPreviewText) {
        Text(this.dragPreviewText)
          .fontSize(VType.micro).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.onAccent'))
          .backgroundColor($r('app.color.accent'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(VRadius.pill)
          .shadow(VShadow.floating)
          .position({ x: this.dragBubbleX, y: Math.max(2, this.dragBubbleY) })
          .zIndex(6)
          .hitTestBehavior(HitTestMode.None)
      }
      if (day === this.today) {
        Row() {
          Circle().width(6).height(6).fill($r('app.color.danger'))
          Row().layoutWeight(1).height(1.5).backgroundColor($r('app.color.danger'))
        }.width('100%').alignItems(VerticalAlign.Center)
          .position({ x: 0, y: Math.max(0, this.nowMinute * HOUR_HEIGHT / 60 - 3) }).zIndex(2)
          .hitTestBehavior(HitTestMode.None)
      }
    }.width(this.columnWidth()).height(24 * HOUR_HEIGHT).zIndex(this.draggingDay === day ? 4 : 1)
  }

  @Builder
  adjustTime() {
    Column({ space: VSpace.xs }) {
      VSegment({ labels: ['开始', '整体移动', '结束'], selected: this.adjustPart,
        select: (index: number) => this.adjustPart = index })
      Slider({ min: 0, max: 1440, step: 15,
        value: this.adjustPart === 2 ? draftMinutes(this.start, this.due)[1] : toMinute(this.start) })
        .height(VSize.field).width('100%').selectedColor($r('app.color.accent')).blockColor($r('app.color.accent'))
        .trackColor($r('app.color.line')).accessibilityText('按 15 分钟调整时段')
        .onChange((value: number) => {
          const next = adjustDraft(this.start, this.due, this.adjustPart, value)
          if (next.length === 2) {
            this.start = next[0]
            this.due = next[1]
          }
        })
      Text(this.start.slice(11) + ' – ' + (this.start.slice(0, 10) !== this.due.slice(0, 10) ? '次日 ' : '') +
        this.due.slice(11) + '  ·  每格 15 分钟').fontSize(VType.label).fontColor($r('app.color.muted'))
    }.width('100%').padding(12).borderRadius(VRadius.panel).backgroundColor($r('app.color.surface'))
  }

  @Builder
  editor() {
    Column({ space: VSpace.md }) {
      Text(this.editing ? '调整时间' : '新建日程').fontSize(VType.title).fontColor($r('app.color.ink')).fontWeight(FontWeight.Bold)
      Column({ space: VSpace.xs }) {
        if (this.editing) {
          Text(this.title).fontSize(VType.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            .padding({ top: VSpace.xs, bottom: VSpace.xs })
        } else {
          TextInput({ text: this.title, placeholder: '日程标题' }).height(VSize.field).maxLength(500)
            .fontSize(VType.body).fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
            .backgroundColor($r('app.color.field')).borderRadius(VRadius.field).onChange((s: string) => this.title = s)
        }
        Divider().strokeWidth(0.5).color($r('app.color.line'))
        Row() {
          Text('全天').fontSize(VType.label).fontColor($r('app.color.muted')).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.allDay }).selectedColor($r('app.color.accent'))
            .accessibilityText('全天').onChange((value: boolean) => this.allDay = value)
        }.width('100%').constraintSize({ minHeight: VSize.hit })
        DateField({ label: '开始', stamp: this.start, dayOnly: this.allDay, fallback: this.cursor,
          change: (stamp: string) => this.start = stamp })
        DateField({ label: '结束', stamp: this.due, dayOnly: this.allDay, fallback: this.start.slice(0, 10) || this.cursor,
          change: (stamp: string) => this.due = stamp })
      }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md)
        .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
      if (!this.allDay && draftMinutes(this.start, this.due).length === 2) {
        this.adjustTime()
      }
      Row({ space: VSpace.sm }) {
        VAction({ mode: 'secondary', label: '取消', tap: () => {
          this.draft = false
          this.error = ''
        } })
        Blank()
        VAction({ mode: 'primary', label: this.busy ? '保存中…' : '保存', tap: () => this.save() })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy)
  }

  private draftSummary(): string {
    if (!this.start) return ''
    const day = this.start.slice(0, 10)
    const dayLabel = Number(day.slice(5, 7)) + '月' + Number(day.slice(8)) + '日'
    if (this.allDay) {
      const endDay = this.due ? this.due.slice(0, 10) : day
      return endDay && endDay !== day ? dayLabel + ' – ' + Number(endDay.slice(5, 7)) + '月' + Number(endDay.slice(8)) + '日 全天' : dayLabel + ' 全天'
    }
    const endLabel = this.due ? (this.due.slice(0, 10) !== day ? '次日 ' : '') + this.due.slice(11) : ''
    return dayLabel + ' ' + this.start.slice(11) + (endLabel ? '–' + endLabel : '')
  }

  private extendDraft(minutes: number): void {
    if (!this.start) return
    this.allDay = false
    const startMin = toMinute(this.start)
    const nextEnd = Math.min(1440, startMin + minutes)
    const day = this.start.slice(0, 10)
    this.due = nextEnd === 1440 ? shiftDay(day, 1) + 'T00:00' : day + 'T' + labelTime(nextEnd)
  }

  @Builder
  createDockSheet() {
    Column({ space: VSpace.md }) {
      Row({ space: VSpace.sm }) {
        Text('新建日程').fontSize(VType.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text(this.draftSummary()).fontSize(VType.caption).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
          .padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 }).borderRadius(VRadius.pill)
        Blank()
      }.width('100%').alignItems(VerticalAlign.Center)
      TextInput({ text: this.title, placeholder: '输入日程标题' }).height(VSize.field).maxLength(500)
        .fontSize(VType.body).fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
        .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
        .enabled(!this.busy).onChange((s: string) => { this.title = s; this.error = '' })
        .onSubmit(() => this.save())
      if (!this.allDay) {
        Row({ space: VSpace.xs }) {
          ForEach([15, 30, 60, 120], (mins: number) => {
            VAction({ mode: 'choice', label: mins >= 60 ? (mins / 60) + ' 小时' : mins + ' 分钟',
              active: draftMinutes(this.start, this.due).length === 2 &&
                draftMinutes(this.start, this.due)[1] - draftMinutes(this.start, this.due)[0] === mins,
              tap: () => this.extendDraft(mins) })
          }, (mins: number) => String(mins))
        }.width('100%')
      }
      if (this.error) {
        Text(this.error).fontSize(VType.caption).fontColor($r('app.color.danger'))
      }
      Row({ space: VSpace.xs }) {
        VAction({ mode: 'plain', label: '详细调整', disabled: this.busy, tap: () => {
          this.createSheetOpen = false
          this.draft = true
        } })
        Blank()
        VAction({ mode: 'secondary', label: '取消', disabled: this.busy, tap: () => {
          this.createSheetOpen = false
          this.error = ''
        } })
        VAction({ mode: 'primary', label: this.busy ? '保存中…' : '创建',
          disabled: this.busy || !this.title.trim(), tap: () => this.save() })
      }.width('100%')
    }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.md, bottom: VSpace.xl })
      .alignItems(HorizontalAlign.Start)
  }

  @Builder
  monthDaySheet() {
    Column({ space: VSpace.sm }) {
      Row({ space: VSpace.xs }) {
        Text(this.daySheetDate ? Number(this.daySheetDate.slice(5, 7)) + '月' + Number(this.daySheetDate.slice(8)) + '日 周' +
          WEEK[new Date(this.daySheetDate + 'T00:00Z').getUTCDay()] : '当天日程')
          .fontSize(VType.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ mode: 'plain', label: '＋ 新建', tap: () => {
          const target = this.daySheetDate || this.cursor
          this.daySheetOpen = false
          this.create(target, 540, 600)
        } })
        VAction({ mode: 'plain', label: '日视图', tap: () => {
          const target = this.daySheetDate || this.cursor
          this.daySheetOpen = false
          this.open(target, 'day')
        } })
      }.width('100%').padding({ left: VSpace.lg, right: VSpace.sm, top: VSpace.sm })
      List({ space: VSpace.xs }) {
        ForEach(this.cells(this.daySheetDate), (block: Block) => {
          ListItem() {
            Row({ space: VSpace.sm }) {
              Row({ space: VSpace.md }) {
                Row().width(3).height(30).borderRadius(2)
                  .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.subtle') : $r('app.color.accent'))
                Column({ space: 2 }) {
                  Text(flag(block.row, 'isAllDay') ? '全天' : labelTime(block.start))
                    .fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
                  if (!flag(block.row, 'isAllDay') && str(block.row, 'endsAt')) {
                    Text(labelTime(block.until)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                  }
                }.constraintSize({ minWidth: VSize.timeColumn }).alignItems(HorizontalAlign.Start)
                Column({ space: 2 }) {
                  Text(str(block.row, 'title')).fontSize(VType.body).fontWeight(FontWeight.Medium)
                    .lineHeight('21fp').fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (str(block.row, 'calendarKey')) {
                    Text('来自' + calendarSource(block.row)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                  }
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }.layoutWeight(1).constraintSize({ minHeight: 52 })
                .onClick(() => {
                  this.daySheetOpen = false
                  this.go('task', str(block.row, 'taskId'))
                })
              if (!str(block.row, 'calendarKey')) {
                VAction({ mode: 'choice', label: '调整', tap: () => {
                  this.daySheetOpen = false
                  this.move(block)
                } })
              }
            }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
              .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
              .border({ width: 0.5, color: $r('app.color.line') })
          }
        }, (block: Block) => this.blockKey(block) + ':' + str(block.row, 'title') + ':' + block.start + ':' + block.until)
      }.width('100%').layoutWeight(1)
        .padding({ left: VSpace.lg, right: VSpace.lg, bottom: VSpace.xl })
        .nestedScroll({
          scrollForward: NestedScrollMode.PARENT_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').height('100%')
  }

  @Builder
  jumpCalendarSheet() {
    VCalendarSheet({
      selected: this.cursor || this.today,
      weekStartsOn: this.first,
      maxDate: '',
      title: '选择日期',
      pick: (d: string) => {
        this.datePickerOpen = false
        this.open(d, this.view)
      },
      close: () => {
        this.datePickerOpen = false
      }
    })
  }

  private hoverTopHeight(): Length {
    return this.hover.topHeight > 0 ? this.hover.topHeight : '48%'
  }

  @Builder
  hoverLayout() {
    Column() {
      Column() {
        this.navBar()
        Scroll(this.scroller) {
          Column({ space: VSpace.xs }) {
            if (this.error) {
              Text(this.error).fontSize(VType.label).fontColor($r('app.color.danger')).onClick(() => this.refresh())
            }
            this.period()
            if (this.loading && this.blocks.length === 0) {
              LoadingProgress().width(28).height(28).color($r('app.color.accent'))
            }
            if (this.view === 'month') {
              this.calendar()
            } else {
              this.grid()
            }
          }.width('100%').padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs, bottom: VSpace.sm }).alignItems(HorizontalAlign.Start)
        }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
          .onAreaChange((_: Area, area: Area) => {
            this.chartHeight = Math.max(160, Math.min(480, Number(area.height) - 96))
          })
      }.width('100%').height(this.hoverTopHeight()).clip(true)

      Row().width('100%').height(Math.max(0, this.hover.creaseHeight))
        .backgroundColor($r('app.color.canvas'))

      Column({ space: VSpace.xs }) {
        Scroll() {
          Row({ space: VSpace.xs }) {
            VAction({
              mode: 'primary',
              label: '新建日程',
              tap: () => this.create(this.cursor || this.today, 540, 600)
            })
            VAction({
              mode: 'choice',
              active: this.cursor === this.today,
              label: '回到今天',
              tap: () => this.open(this.today, this.view)
            })
            VAction({
              mode: 'secondary',
              label: '切换视图',
              tap: () => {
                const nextIdx = (MODES.indexOf(this.view) + 1) % MODES.length
                this.open(this.cursor, MODES[nextIdx])
              }
            })
          }.padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs })
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
        Scroll() {
          Column() {
            this.agenda()
          }.width('100%').padding({ left: VSpace.md, right: VSpace.md, bottom: VSize.denseHit }).alignItems(HorizontalAlign.Start)
        }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.width('100%').layoutWeight(1).backgroundColor($r('app.color.canvas'))
    }.width('100%').height('100%')
  }

  build() {
    Column() {
      Column() {
        Column() {
          if (this.hover.active && !this.draft) {
            this.hoverLayout()
          } else {
            Column() {
              this.navBar()
            }.width('100%')
            Scroll(this.scroller) {
              Column({ space: VSpace.xs }) {
                if (this.error) {
                  Text(this.error).fontSize(VType.label).fontColor($r('app.color.danger')).onClick(() => this.refresh())
                }
                if (this.draft) {
                  this.editor()
                } else {
                  this.period()
                  if (this.loading && this.blocks.length === 0) {
                    LoadingProgress().width(28).height(28).color($r('app.color.accent'))
                  }
                  if (this.view === 'month') {
                    this.calendar()
                  } else {
                    this.grid()
                  }
                  this.agenda()
                }
              }.width('100%').padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs, bottom: VSize.denseHit }).alignItems(HorizontalAlign.Start)
            }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
              .onAreaChange((_: Area, area: Area) => {
                this.chartHeight = Math.max(240, Math.min(760, Number(area.height) - (this.paneWidth < 560 ? 250 : 210)))
              })
          }
        }.width('100%').height('100%')
          .bindSheet($$this.datePickerOpen, this.jumpCalendarSheet(), {
            detents: [SheetSize.FIT_CONTENT, SheetSize.MEDIUM], showClose: false, dragBar: false,
            preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
            onDisappear: () => { this.datePickerOpen = false }
          })
      }.width('100%').height('100%')
        .bindSheet($$this.daySheetOpen, this.monthDaySheet(), {
          detents: [SheetSize.MEDIUM, SheetSize.LARGE], showClose: false, dragBar: true,
          preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
          onDisappear: () => { this.daySheetOpen = false }
        })
    }.width('100%').height('100%')
      .bindSheet($$this.createSheetOpen, this.createDockSheet(), {
        detents: [SheetSize.FIT_CONTENT], showClose: false, dragBar: true,
        preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
        onWillDismiss: (action: DismissSheetAction) => { if (!this.busy) action.dismiss() },
        onDisappear: () => { this.createSheetOpen = false }
      })
      .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, currentRatio: number) => {
        this.visible = isVisible && currentRatio > 0
        if (this.paneActive && this.visible && this.appForeground) {
          this.clock()
          this.startClock()
        } else {
          this.stopClock()
        }
      })
  }
}
