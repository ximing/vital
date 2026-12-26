import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VEventText, VShadow } from '../../design/Tokens'
import { VAction, VIconButton, VSegment, VSectionHeader } from '../../design/Controls'
import { VAvatar } from '../../design/Rows'
import { api, ApiError } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, flag, num, rows, str } from '../../core/Json'
import {
  Block, dragDay, dragMinutes, dragSpan, firstColumn, monthPreview, monthRows, place, PREVIEW_GAP, PREVIEW_HEIGHT, quarterAt,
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
  @Prop @Watch('refresh') revision: number
  @Prop @Watch('clearDrag') paneWidth: number
  @Prop entityId: string
  @Prop showProfile: boolean = false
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
  @State private drawing: string = ''
  @State private range: number[] = [0, 15]
  @State private scrollX: number = 0
  @State private nowMinute: number = 0
  @State private chartHeight: number = 410
  @State private dayFrom: string = ''
  @State private dayTo: string = ''
  @State private draggingDay: string = ''
  private source: Obj = {}
  private original: string[] = []
  private proposed: string[] = []
  private firstSlice: boolean = false
  private lastSlice: boolean = false
  private dayDelta: number = 0
  private timeDelta: number = 0
  private closed: boolean = false
  private timer: number = -1
  private reposition: number = -1
  private columns: Scroller = new Scroller()
  private hours: Scroller = new Scroller()
  private monthScroll: Scroller = new Scroller()
  private anchor: number = 0
  private generation: number = 0
  private scroller: Scroller = new Scroller()

  aboutToAppear(): void {
    this.closed = false
    this.timer = setInterval(() => this.clock(), 60000)
    this.cursor = todayIn(str(api.user, 'timezone', 'UTC'))
    guard.set('schedule', this.entityId, () => this.checkLeave())
    this.refresh()
  }

  aboutToDisappear(): void {
    this.closed = true
    clearInterval(this.timer)
    clearTimeout(this.reposition)
    this.generation++
    guard.clear('schedule', this.entityId)
  }

  private async checkLeave(): Promise<boolean> {
    if (this.busy) return false
    if (!this.draft) return true
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '放弃日程草稿？', message: this.title || '尚未保存日程时间。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃', action: () => resolve(true) }, cancel: () => resolve(false)
      })
    })
  }

  private async refresh(): Promise<void> {
    if (!this.cursor || this.closed) return
    this.onDraftContext('smart:inbox', this.cursor)
    const token = ++this.generation
    if (!this.draft) this.zone = str(api.user, 'timezone', 'UTC')
    this.first = num(api.user, 'weekStartsOn', 1)
    this.clock()
    const days = calendarDays(this.cursor, this.view, this.first)
    if (days.join() !== this.days.join()) {
      this.days = days
      this.blocks = []
      if (this.view === 'month') this.monthPitches = monthRows(days, [])
    }
    this.loading = true
    try {
      const result = await api.get(calendarPath(days, this.zone))
      if (token !== this.generation) return
      this.blocks = place(rows(result, 'instances'), days, (iso: string) => localStamp(iso, this.zone))
      if (this.view === 'month') this.monthPitches = monthRows(days, this.blocks)
      if (!this.draft) this.error = ''
    } catch (err) {
      if (token === this.generation) this.error = (err as Error).message
    } finally {
      if (token === this.generation) this.loading = false
    }
  }

  private open(day: string, view: string): void {
    clearTimeout(this.reposition)
    this.clearDrag()
    this.cursor = day
    this.view = view
    this.refresh()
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

  private clock(): void {
    const wall = localStamp(new Date().toISOString(), this.zone)
    this.today = wall.slice(0, 10)
    this.nowMinute = toMinute(wall)
  }

  private allDayItems(day: string): Block[] {
    return this.cells(day).filter((item: Block) => flag(item.row, 'isAllDay'))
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
    this.clearDrag()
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
    if (this.dayFrom && this.dayTo) {
      if (block) {
        const shift = this.days.indexOf(this.dayTo) - this.days.indexOf(this.dayFrom)
        if (shift) this.move(block, shift)
      } else {
        this.create(this.dayFrom < this.dayTo ? this.dayFrom : this.dayTo, -1)
        this.due = (this.dayFrom > this.dayTo ? this.dayFrom : this.dayTo) + 'T00:00'
      }
    }
    this.clearDrag()
  }

  private cells(day: string): Block[] {
    return this.blocks.filter((block: Block) => block.day === day)
  }

  private timed(day: string): Block[] {
    return this.cells(day).filter((block: Block) => !flag(block.row, 'isAllDay'))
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
      this.draft = true
    } catch (err) {
      this.error = (err as Error).message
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
      if (this.editing) {
        const patch = calendarPatch(this.source, this.original, start, end, this.allDay, this.zone)
        if (Object.keys(patch).length) await api.patch('/tasks/' + this.editing, patch)
      } else {
        const body: Obj = { startAt: start, dueAt: end, isAllDay: this.allDay, timezone: this.zone }
        const inbox = rows(await api.get('/lists')).find((row: Obj) => str(row, 'kind') === 'inbox')
        if (!inbox) throw new Error('没有可用的默认清单')
        body.listId = str(inbox, 'id')
        body.title = this.title.trim()
        await api.post('/tasks', body)
        markTask('createdTask')
      }
      this.open(this.start.slice(0, 10), this.view)
      this.draft = false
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
  }

  private pickEdge(block: Block, event: GestureEvent): void {
    this.clearDrag()
    if (this.busy || str(block.row, 'calendarKey')) return
    this.dragKey = this.blockKey(block)
    this.draggingDay = block.day
    if (!str(block.row, 'endsAt') || !event.fingerList.length) return
    const end = localStamp(str(block.row, 'endsAt'), this.zone)
    this.firstSlice = localStamp(str(block.row, 'occurrenceAt'), this.zone).startsWith(block.day)
    this.lastSlice = end.startsWith(block.day) || end === shiftDay(block.day, 1) + 'T00:00'
    const y = event.fingerList[0].localY
    const height = this.blockHeight(block)
    const band = Math.min(16, height / 3)
    if (y <= band && this.firstSlice) this.edge = 'start'
    if (y >= height - band && this.lastSlice) this.edge = 'end'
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
  }

  private drop(block: Block): void {
    if (this.dragKey === this.blockKey(block) && (this.dayDelta || this.timeDelta)) {
      this.move(block, this.dayDelta, this.timeDelta, this.edge)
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
          this.getUIContext().showDatePickerDialog({
            selected: new Date(this.cursor + 'T12:00:00'),
            onDateAccept: (d: Date) => this.open(d.getFullYear() + '-' + (d.getMonth() + 1).toString().padStart(2, '0')
              + '-' + d.getDate().toString().padStart(2, '0'), this.view)
          })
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
        LongPressGesture({ duration: 380 }).onAction(() => {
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
        LongPressGesture({ duration: 380 }).onAction(() => this.beginDate(day)),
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
            })
          }
          ForEach([0, 1, 2, 3, 4, 5], (week: number) => {
            Row({ space: 2 }) {
              ForEach(this.days.slice(week * 7, week * 7 + 7), (day: string) => {
                Column({ space: PREVIEW_GAP }) {
                  this.dateTarget(day)
                  ForEach(monthPreview(this.cells(day)), (item: Block, index: number) => {
                    this.dayItem(item, index)
                  })
                  if (this.cells(day).length > 3) {
                    Text('+' + (this.cells(day).length - 2)).fontSize(VType.micro).fontWeight(FontWeight.Medium)
                      .width('100%').textAlign(TextAlign.Center)
                      .fontColor($r('app.color.deep'))
                      .accessibilityText('查看 ' + day + ' 的全部日程').height(PREVIEW_HEIGHT).onClick(() => this.open(day, 'day'))
                  }
                }.width(this.dateWidth()).height(this.monthPitches[week] - WEEK_GAP).borderRadius(VRadius.control)
                  .padding({ left: 2, right: 2 })
                  .backgroundColor(this.daySelected(day) ? $r('app.color.selected') :
                    (day === this.today ? $r('app.color.accentSoft') : $r('app.color.secondarySurface')))
                  .border({ width: day === this.today || this.daySelected(day) ? 0.75 : 0.5,
                    color: day === this.today ? $r('app.color.accent') : $r('app.color.line') })
                  .opacity(day.slice(0, 7) === this.cursor.slice(0, 7) ? 1 : 0.45)
              })
            }
          })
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
          })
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

  private eventLines(block: Block): number {
    const ui = this.getUIContext()
    return VEventText.lines(this.blockHeight(block), ui.px2vp(ui.fp2px(VEventText.lineFp)))
  }

  @Builder
  event(block: Block) {
    Text(str(block.row, 'title'))
      .fontSize(this.blockHeight(block) < VEventText.compactHeight ? '12vp' : VType.caption)
      .lineHeight(this.blockHeight(block) < VEventText.compactHeight ? '14vp' : VEventText.lineFp + 'fp')
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.deep')).maxLines(this.eventLines(block))
      .textOverflow({ overflow: TextOverflow.Ellipsis }).accessibilityText(labelTime(block.start) + ' ' + str(block.row, 'title'))
      .height(this.blockHeight(block))
      .width(Math.max(4, this.columnWidth() / block.lanes - 2))
      .padding({ left: VSpace.xs + 2, right: VSpace.xs,
        top: VEventText.inset(this.blockHeight(block)), bottom: VEventText.inset(this.blockHeight(block)) })
      .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.mutedSurface') : $r('app.color.accentSoft'))
      .borderRadius(VRadius.small).align(Alignment.TopStart).clip(true)
      .border({ width: { left: 3 }, color: str(block.row, 'calendarKey') ? $r('app.color.subtle') : $r('app.color.accent') })
      .position({ x: block.lane * this.columnWidth() / block.lanes, y: block.start * HOUR_HEIGHT / 60 })
      .translate({ x: this.dragKey === this.blockKey(block) ? this.dx : 0,
        y: this.dragKey === this.blockKey(block) && this.edge !== 'end' ? this.dy : 0 })
      .zIndex(this.dragKey === this.blockKey(block) ? 3 : 1)
      .onClick(() => this.go('task', str(block.row, 'taskId')))
      .gesture(GestureGroup(GestureMode.Sequence,
        LongPressGesture({ duration: 380 }).onAction((e: GestureEvent) => this.pickEdge(block, e)),
        PanGesture({ direction: PanDirection.All }).onActionUpdate((event: GestureEvent) => this.drag(block, event))
          .onActionEnd(() => this.drop(block))
      ).onCancel(() => this.clearDrag()))
  }

  @Builder
  grid() {
    Column({ space: VSpace.xs }) {
      Text('长按空白或 ＋ 拖选，拖动日程或边缘调整时间')
        .fontSize(VType.caption).fontColor($r('app.color.subtle')).padding({ left: VSpace.xs })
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
                    })
                  }.width('100%').borderRadius(VRadius.small).padding({ left: 2, right: 2 })
                    .backgroundColor(this.daySelected(day) ? $r('app.color.selected') : $r('app.color.surface'))
                }.width(this.columnWidth())
              })
            }.alignItems(VerticalAlign.Top).backgroundColor($r('app.color.secondarySurface'))
            Divider().strokeWidth(0.5).color($r('app.color.line'))
            Scroll(this.hours) {
              Row({ space: 1 }) {
                Column() {
                  ForEach(HOURS, (h: number) => {
                    Text(labelTime(h * 60)).fontSize(VType.micro).fontColor($r('app.color.subtle'))
                      .height(HOUR_HEIGHT).align(Alignment.TopStart).padding({ left: 4, top: 2 })
                  })
                }.width(40).backgroundColor($r('app.color.secondarySurface')).translate({ x: this.scrollX }).zIndex(5)
                ForEach(this.days, (day: string) => {
                  this.hourColumn(day)
                })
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
              LongPressGesture({ duration: 380 }).onAction((e: GestureEvent) => this.begin(day, h, e)),
              PanGesture({ direction: PanDirection.Vertical }).onActionUpdate((e: GestureEvent) => {
                this.range = dragSpan(this.anchor, e.offsetY * 60 / HOUR_HEIGHT)
              }).onActionEnd(() => this.finishRange())
            ).onCancel(() => this.clearDrag()))
        })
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
      })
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

  build() {
    Column() {
      this.navBar()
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
    }.width('100%').height('100%')
  }
}
