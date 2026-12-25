import { api } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, flag, num, rows, str } from '../../core/Json'
import { Block, dragSpan, place } from './Calendar'
import { Chip, DateField, markTask } from './Controls'
import {
  atZone, calendarDays, calendarPath, labelTime, localStamp, onDay, shiftDay, shiftPeriod, todayIn, WEEK
} from './Model'

const HOURS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]
const MODES = ['day', 'week', 'month']
const LABELS = ['日', '周', '月']
const COL = [0, 1, 2, 3, 4, 5, 6]
const HOUR_HEIGHT = 64

@Component
export struct Schedule {
  @Prop @Watch('refresh') revision: number
  @Prop paneWidth: number
  @Prop entityId: string
  go: (route: string, id: string) => void = () => {}
  @State private view: string = 'week'
  @State private cursor: string = ''
  @State private days: string[] = []
  @State private blocks: Block[] = []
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
  @State private busy: boolean = false
  @State private dragKey: string = ''
  @State private dx: number = 0
  @State private dy: number = 0
  @State private edge: string = ''
  @State private drawing: string = ''
  @State private range: number[] = [0, 15]
  private anchor: number = 0
  private generation: number = 0
  private scroller: Scroller = new Scroller()

  aboutToAppear(): void {
    this.cursor = todayIn(str(api.user, 'timezone', 'UTC'))
    guard.set('schedule', this.entityId, () => this.checkLeave())
    this.refresh()
  }

  aboutToDisappear(): void {
    this.generation++
    guard.clear('schedule', this.entityId)
  }

  private async checkLeave(): Promise<boolean> {
    if (!this.draft) return true
    if (this.busy) return false
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '放弃日程草稿？', message: this.title || '尚未保存日程时间。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃', action: () => resolve(true) }, cancel: () => resolve(false)
      })
    })
  }

  private async refresh(): Promise<void> {
    if (!this.cursor) return
    const token = ++this.generation
    if (!this.draft) this.zone = str(api.user, 'timezone', 'UTC')
    this.first = num(api.user, 'weekStartsOn', 1)
    this.today = todayIn(this.zone)
    const days = calendarDays(this.cursor, this.view, this.first)
    if (days.join() !== this.days.join()) {
      this.days = days
      this.blocks = []
    }
    this.loading = true
    try {
      const result = await api.get(calendarPath(days, this.zone))
      if (token !== this.generation) return
      this.blocks = place(rows(result, 'instances'), days, (iso: string) => localStamp(iso, this.zone))
      if (!this.draft) this.error = ''
    } catch (err) {
      if (token === this.generation) this.error = (err as Error).message
    } finally {
      if (token === this.generation) this.loading = false
    }
  }

  private open(day: string, view: string): void {
    this.cursor = day
    this.view = view
    this.refresh()
  }

  private cells(day: string): Block[] {
    return this.blocks.filter((block: Block) => block.day === day)
  }

  private timed(day: string): Block[] {
    return this.cells(day).filter((block: Block) => !flag(block.row, 'isAllDay'))
  }

  private columnWidth(): number {
    return Math.max(72, Math.floor((this.paneWidth - 70) / (this.view === 'day' ? 1 : 7)))
  }

  private create(day: string, minute: number, end: number = minute + 60): void {
    try {
      this.start = localStamp(onDay(day, Math.max(0, minute), this.zone), this.zone)
      this.due = minute < 0 ? this.start : localStamp(onDay(day, end, this.zone), this.zone)
      this.editing = ''
      this.title = ''
      this.allDay = minute < 0
      this.draft = true
    } catch (err) {
      this.error = (err as Error).message
    }
  }

  private move(block: Block, shift: number = 0, minutes: number = 0, edge: string = ''): void {
    if (str(block.row, 'calendarKey')) return
    const start = str(block.row, 'occurrenceAt')
    const end = str(block.row, 'endsAt') || start
    const a = localStamp(start, this.zone)
    const b = localStamp(end, this.zone)
    try {
      const moved = atZone(shiftDay(a.slice(0, 10), shift) + a.slice(10), this.zone)
      const delta = Date.parse(moved) - Date.parse(start) + minutes * 60000
      const from = Date.parse(start) + (edge === 'end' ? 0 : delta)
      const until = Date.parse(end) + (edge === 'start' ? 0 : delta)
      if (edge && until - from < 900000) throw new Error('调整后的时段至少需要 15 分钟')
      this.start = delta ? localStamp(new Date(from).toISOString(), this.zone) : a
      this.due = delta ? localStamp(new Date(until).toISOString(), this.zone) : b
      this.title = str(block.row, 'title')
      this.allDay = flag(block.row, 'isAllDay')
      this.editing = str(block.row, 'taskId')
      this.draft = true
    } catch (err) {
      this.error = (err as Error).message
    }
  }

  private async save(): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      if (!this.title.trim()) throw new Error('请填写标题')
      if (!this.start || !this.due) throw new Error('请设置起止时间')
      const start = atZone(this.allDay ? this.start.slice(0, 10) : this.start, this.zone)
      const end = atZone(this.allDay ? this.due.slice(0, 10) : this.due, this.zone)
      if (end < start) throw new Error('结束不能早于开始')
      const body: Obj = { startAt: start, dueAt: end, isAllDay: this.allDay, timezone: this.zone }
      if (this.editing) {
        await api.patch('/tasks/' + this.editing, body)
      } else {
        const inbox = rows(await api.get('/lists')).find((row: Obj) => str(row, 'kind') === 'inbox')
        if (!inbox) throw new Error('没有可用的默认清单')
        body.listId = str(inbox, 'id')
        body.title = this.title.trim()
        await api.post('/tasks', body)
        markTask('createdTask')
      }
      this.draft = false
      this.open(this.start.slice(0, 10), this.view)
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private blockKey(block: Block): string {
    return block.day + str(block.row, 'taskId') + str(block.row, 'occurrenceAt')
  }

  private clearDrag(): void {
    this.dragKey = ''
    this.drawing = ''
    this.edge = ''
    this.dx = 0
    this.dy = 0
  }

  private pickEdge(block: Block, event: GestureEvent): void {
    this.edge = ''
    if (str(block.row, 'calendarKey') || !str(block.row, 'endsAt') || !event.fingerList.length) return
    const y = event.fingerList[0].localY
    const height = (block.end - block.start) * HOUR_HEIGHT / 60
    const band = Math.min(12, height / 4)
    if (y <= band && localStamp(str(block.row, 'occurrenceAt'), this.zone).startsWith(block.day)) this.edge = 'start'
    if (y >= height - band && localStamp(str(block.row, 'endsAt'), this.zone).startsWith(block.day)) this.edge = 'end'
  }

  private blockHeight(block: Block): number {
    const delta = this.dragKey !== this.blockKey(block) ? 0 :
      this.edge === 'start' ? -this.dy : (this.edge === 'end' ? this.dy : 0)
    return Math.max(16, (block.end - block.start) * HOUR_HEIGHT / 60 - 2 + delta)
  }

  private begin(day: string, hour: number, event: GestureEvent): void {
    const y = event.fingerList.length ? event.fingerList[0].localY : 0
    this.drawing = day
    this.anchor = hour * 60 + Math.min(3, Math.max(0, Math.floor(y * 4 / HOUR_HEIGHT))) * 15
    this.range = dragSpan(this.anchor, 0)
  }

  private finishRange(): void {
    if (this.drawing) this.create(this.drawing, this.range[0], this.range[1])
    this.clearDrag()
  }

  private drag(block: Block, event: GestureEvent): void {
    if (str(block.row, 'calendarKey')) return
    this.dragKey = this.blockKey(block)
    const w = this.columnWidth()
    this.dx = this.view === 'day' || this.edge ? 0 : Math.round(event.offsetX / w) * w
    this.dy = Math.round(event.offsetY / (HOUR_HEIGHT / 4)) * (HOUR_HEIGHT / 4)
  }

  private drop(block: Block): void {
    if (this.dragKey === this.blockKey(block)) {
      this.move(block, Math.round(this.dx / this.columnWidth()), this.dy * 60 / HOUR_HEIGHT, this.edge)
    }
    this.clearDrag()
  }

  @Builder
  period() {
    Row({ space: 6 }) {
      ForEach(MODES, (mode: string, index: number) => {
        Chip({ label: LABELS[index], active: mode === this.view, tap: () => this.open(this.cursor, mode) })
      })
      Blank()
      Chip({ label: '今天', tap: () => this.open(this.today, this.view) })
    }.width('100%')
    Row() {
      Chip({ label: '‹', tap: () => this.open(shiftPeriod(this.cursor, this.view, -1), this.view) })
      Text(this.view === 'month' ? this.cursor.slice(0, 7) : this.cursor)
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
        .textAlign(TextAlign.Center).onClick(() => {
          this.getUIContext().showDatePickerDialog({
            selected: new Date(this.cursor + 'T12:00:00'),
            onDateAccept: (d: Date) => this.open(d.getFullYear() + '-' + (d.getMonth() + 1).toString().padStart(2, '0')
              + '-' + d.getDate().toString().padStart(2, '0'), this.view)
          })
        })
      Chip({ label: '›', tap: () => this.open(shiftPeriod(this.cursor, this.view, 1), this.view) })
    }.width('100%')
  }

  @Builder
  calendar() {
    Row() {
      ForEach(COL, (col: number) => {
        Text(WEEK[(col + this.first) % 7]).layoutWeight(1).textAlign(TextAlign.Center)
          .fontColor($r('app.color.muted')).fontSize(13)
      })
    }.width('100%')
    ForEach(this.view === 'month' ? [0, 1, 2, 3, 4, 5] : [0], (week: number) => {
      Row({ space: 2 }) {
        ForEach(this.days.slice(week * 7, week * 7 + 7), (day: string) => {
          Column({ space: 5 }) {
            Text(String(Number(day.slice(8)))).fontSize(15).fontWeight(day === this.today ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.cursor === day ? $r('app.color.onAccent') :
                (day === this.today ? $r('app.color.accent') : $r('app.color.ink')))
            if (this.cells(day).length) {
              Text(this.paneWidth >= 558 && this.view === 'month' ? str(this.cells(day)[0].row, 'title') :
                this.cells(day).length + ' 项').fontSize(10).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontColor(day === this.cursor ? $r('app.color.onAccent') : $r('app.color.deep'))
              if (this.paneWidth >= 558 && this.view === 'month' && this.cells(day).length > 1) {
                Text('+' + (this.cells(day).length - 1)).fontSize(10)
                  .fontColor(day === this.cursor ? $r('app.color.onAccent') : $r('app.color.deep'))
              }
            }
          }.height(this.paneWidth >= 558 && this.view === 'month' ? 78 : 54)
            .layoutWeight(1).borderRadius(11).padding({ top: 8, left: 2, right: 2 })
            .backgroundColor(this.cursor === day ? $r('app.color.accent') :
              (day === this.today ? $r('app.color.accentSoft') : $r('app.color.surface')))
            .opacity(this.view !== 'month' || day.slice(0, 7) === this.cursor.slice(0, 7) ? 1 : 0.5)
            .onClick(() => this.open(day, day === this.cursor ? 'day' : this.view))
        })
      }.width('100%')
    })
  }

  @Builder
  agenda() {
    Row() {
      Text(this.cursor.slice(5) + '  ·  ' + this.cells(this.cursor).length + ' 项').fontColor($r('app.color.ink'))
        .fontSize(16).fontWeight(FontWeight.Bold)
      Blank()
      Chip({ label: '＋ 全天', tap: () => this.create(this.cursor, -1) })
      Chip({ label: '＋ 时段', tap: () => this.create(this.cursor, 540) })
    }.width('100%')
    ForEach(this.cells(this.cursor), (block: Block) => {
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(str(block.row, 'title')).fontSize(16).fontColor($r('app.color.ink'))
          Text((flag(block.row, 'isAllDay') ? '全天' : labelTime(block.start) +
            (str(block.row, 'endsAt') ? ' – ' + labelTime(block.until) : '')) +
            (str(block.row, 'calendarKey') ? ' · 来自日历' : '')).fontColor($r('app.color.muted')).fontSize(13)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          .onClick(() => this.go('task', str(block.row, 'taskId')))
        if (!str(block.row, 'calendarKey')) {
          Chip({ label: '调整', tap: () => this.move(block) })
        }
      }.width('100%').padding(12).borderRadius(12).backgroundColor($r('app.color.surface'))
    })
    if (!this.cells(this.cursor).length && !this.loading) {
      Text('这一天还没有安排').fontSize(14).fontColor($r('app.color.muted')).padding(8)
    }
  }

  @Builder
  event(block: Block) {
    Text(str(block.row, 'title')).fontSize(12).fontColor($r('app.color.deep'))
      .height(this.blockHeight(block))
      .width(Math.max(4, this.columnWidth() / block.lanes - 2)).padding(4)
      .backgroundColor(str(block.row, 'calendarKey') ? $r('app.color.mutedSurface') : $r('app.color.accentSoft'))
      .borderRadius(6).align(Alignment.TopStart).clip(true)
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
    Text('长按空白拖选时段，拖动日程中部或边缘调整时间').fontSize(12).fontColor($r('app.color.muted'))
    Scroll() {
      Row({ space: 1 }) {
        Column() {
          Text('').height(38)
          ForEach(HOURS, (h: number) => {
            Text(labelTime(h * 60)).fontSize(11).fontColor($r('app.color.muted'))
              .height(HOUR_HEIGHT).align(Alignment.TopStart)
          })
        }.width(34)
        ForEach(this.days, (day: string) => {
          Column() {
            Text(day.slice(5)).height(38).fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(day === this.cursor ? $r('app.color.accent') : $r('app.color.ink'))
              .onClick(() => this.open(day, 'day'))
            Stack({ alignContent: Alignment.TopStart }) {
              Column() {
                ForEach(HOURS, (h: number) => {
                  Row().width('100%').height(HOUR_HEIGHT).backgroundColor($r('app.color.surface'))
                    .border({ width: { top: 1 }, color: $r('app.color.line') })
                    .onClick((e: ClickEvent) => this.create(day, h * 60 + Math.max(0, Math.min(3,
                      Math.floor(e.y * 4 / HOUR_HEIGHT))) * 15))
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
                  .fontColor($r('app.color.onAccent')).fontSize(11).width('100%')
                  .height((this.range[1] - this.range[0]) * HOUR_HEIGHT / 60)
                  .position({ x: 0, y: this.range[0] * HOUR_HEIGHT / 60 }).zIndex(4)
                  .backgroundColor($r('app.color.accent')).opacity(0.9).borderRadius(6).hitTestBehavior(HitTestMode.None)
              }
              ForEach(this.timed(day), (item: Block) => {
                this.event(item)
              })
            }.width('100%').height(24 * HOUR_HEIGHT)
          }.width(this.columnWidth())
        })
      }
    }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
  }

  @Builder
  editor() {
    Column({ space: 14 }) {
      Text(this.editing ? '调整时间' : '新建日程').fontSize(20).fontColor($r('app.color.ink')).fontWeight(FontWeight.Bold)
      if (this.editing) {
        Text(this.title).fontSize(16).fontColor($r('app.color.ink'))
      } else {
        TextInput({ text: this.title, placeholder: '日程标题' }).maxLength(500)
          .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface')).onChange((s: string) => this.title = s)
      }
      Chip({ label: '全天', active: this.allDay, tap: () => this.allDay = !this.allDay })
      DateField({ label: '开始', stamp: this.start, dayOnly: this.allDay, fallback: this.cursor,
        change: (stamp: string) => this.start = stamp })
      DateField({ label: '结束', stamp: this.due, dayOnly: this.allDay, fallback: this.start.slice(0, 10) || this.cursor,
        change: (stamp: string) => this.due = stamp })
      Row({ space: 8 }) {
        Chip({ label: '取消', tap: () => {
          this.draft = false
          this.error = ''
        } })
        Chip({ label: this.busy ? '保存中…' : '保存', active: true, tap: () => this.save() })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy)
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 10 }) {
        if (this.error) {
          Text(this.error).fontSize(14).fontColor($r('app.color.danger')).onClick(() => this.refresh())
        }
        if (this.draft) {
          this.editor()
        } else {
          this.period()
          if (this.view !== 'day') {
            this.calendar()
          }
          if (this.loading && this.blocks.length === 0) {
            LoadingProgress().width(28).height(28).color($r('app.color.accent'))
          }
          this.agenda()
          if (this.view !== 'month') {
            this.grid()
          }
        }
      }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 40 }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
  }
}
