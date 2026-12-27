import { VScroll } from '../design/Scrolling'
import { VRadius, VShadow, VSize, VSpace, VType } from '../design/Tokens'
import { VSectionHeader } from '../design/Controls'
import { VMenuRow } from '../design/Rows'
import { api } from '../core/Api'
import { CoalescedRunner, createCoalescedRunner } from '../core/Coalesce'
import { taskWrites } from '../core/TaskWrites'
import { Obj, str, num, rows, obj, flag } from '../core/Json'
import { localStamp, todayIn, WEEK } from './tasks/Model'

@Component
export struct Companion {
  @Prop @Watch('load') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private tasks: Obj[] = []
  @State private summary: Obj = {}
  @State private error: string = ''
  @State private day: string = ''
  private rawTasks: Obj[] = []
  private zone: string = str(api.user, 'timezone', 'UTC')
  private request: number = 0
  private closed: boolean = false
  private runner: CoalescedRunner = createCoalescedRunner()
  private unsubWrites: () => void = () => {}

  aboutToAppear(): void {
    this.closed = false
    this.unsubWrites = taskWrites.subscribe(() => {
      if (!this.closed) this.rebuild()
    })
    this.load()
  }

  private rebuild(): void {
    this.tasks = this.rawTasks
      .map((t: Obj) => taskWrites.overlay(t))
      .filter((t: Obj) => !flag(t, 'isAllDay') && !str(t, 'deletedAt') && !!str(t, 'dueAt') &&
        str(t, 'status') !== 'done' && str(t, 'status') !== 'canceled' &&
        localStamp(str(t, 'dueAt'), this.zone).startsWith(this.day))
      .sort((a: Obj, b: Obj) => Date.parse(str(a, 'dueAt')) - Date.parse(str(b, 'dueAt')))
  }

  load(): Promise<void> {
    return this.runner(() => this.doLoad())
  }

  private async doLoad(): Promise<void> {
    if (this.closed) return
    const request = ++this.request
    this.zone = str(api.user, 'timezone', 'UTC')
    this.day = todayIn(this.zone)
    try {
      const board = await api.getShared('/today')
      if (this.closed || request !== this.request) return
      this.summary = obj(board, 'pulse')
      this.rawTasks = rows(board, 'tasks')
      this.rebuild()
      this.error = ''
    } catch (e) {
      if (!this.closed && request === this.request) this.error = (e as Error).message
    }
  }

  aboutToDisappear(): void {
    this.closed = true
    this.request++
    this.unsubWrites()
    this.unsubWrites = () => {}
  }

  @Builder
  calendarLink() {
    Row({ space: VSpace.sm }) {
      Text(Number(this.day.slice(5, 7)) + '月' + Number(this.day.slice(8)) + '日')
        .fontSize(VType.title).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text('星期' + WEEK[new Date(this.day + 'T00:00Z').getUTCDay()])
        .fontSize(VType.control).fontColor($r('app.color.deep')).layoutWeight(1)
      Stack() {
        SymbolGlyph($r('sys.symbol.calendar')).fontSize(16).fontColor([$r('app.color.deep')])
      }.width(32).height(32).borderRadius(VRadius.control).backgroundColor($r('app.color.accentSoft'))
    }.width('100%').constraintSize({ minHeight: VSize.nav }).accessibilityGroup(true)
      .accessibilityText(this.day + '，打开今天的日程').focusable(true).onClick(() => this.go('schedule', ''))
  }

  @Builder
  agendaItem(item: Obj, index: number) {
    Row({ space: VSpace.sm }) {
      Text(localStamp(str(item, 'dueAt'), this.zone).slice(11)).fontSize(VType.control)
        .fontWeight(FontWeight.Medium).fontColor($r('app.color.deep')).maxLines(1)
        .constraintSize({ minWidth: VSize.timeColumn })
      Stack() {
        Column() {
          Row().width(1).layoutWeight(1)
            .backgroundColor(index > 0 ? $r('app.color.line') : Color.Transparent)
          Circle().width(7).height(7).fill($r('app.color.accent'))
          Row().width(1).layoutWeight(1)
            .backgroundColor(index + 1 < this.tasks.length ? $r('app.color.line') : Color.Transparent)
        }.height(56)
      }.width(VSpace.sm)
      Text(str(item, 'title')).layoutWeight(1).fontSize(VType.label).lineHeight('20fp')
        .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ top: VSpace.xs, bottom: VSpace.xs })
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: VSpace.md, right: VSpace.md })
      .accessibilityGroup(true).focusable(true)
      .onClick(() => this.go('task', str(item, 'id')))
  }

  build() {
    Row() {
      Divider().vertical(true).strokeWidth(0.5).color($r('app.color.line')).height('100%')
      Scroll() {
        Column({ space: VSpace.md }) {
          this.calendarLink()
          Column() {
            VMenuRow({ glyph: $r('sys.symbol.plus_circle'), label: '新建任务', chevron: false,
              tap: () => this.go('task', '') })
            Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: 46 })
            VMenuRow({ glyph: $r('sys.symbol.bookmark'), label: '快速收集', chevron: false,
              hint: num(this.summary, 'inboxPending') ? num(this.summary, 'inboxPending') + ' 条待处理' : '',
              tap: () => this.go('capture', '') })
            Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: 46 })
            VMenuRow({ glyph: $r('sys.symbol.bolt'), label: '记录精力', chevron: false,
              tap: () => this.go('energy', '') })
          }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
            .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle).clip(true)

          VSectionHeader({ title: '今天的日程', count: this.tasks.length ? String(this.tasks.length) : '',
            actionLabel: '查看', actionTap: () => this.go('schedule', '') })

          if (this.error) {
            Text(this.error + ' · 点此重试').fontSize(VType.control).fontColor($r('app.color.danger'))
              .constraintSize({ minHeight: VSize.hit }).focusable(true).onClick(() => { this.load() })
          } else if (this.tasks.length === 0) {
            Text('今天没有定时任务').fontSize(VType.control).fontColor($r('app.color.muted'))
              .width('100%').padding(VSpace.md).backgroundColor($r('app.color.surface'))
              .borderRadius(VRadius.panel).border({ width: 0.5, color: $r('app.color.line') })
          } else {
            Column() {
              ForEach(this.tasks, (item: Obj, index: number) => {
                this.agendaItem(item, index)
              }, (item: Obj) => str(item, 'id') + ':' + str(item, 'status') + ':' + str(item, 'updatedAt'))
            }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
              .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle).clip(true)
          }
        }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, bottom: VSpace.xxl })
          .alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).height('100%').align(Alignment.Top)
        .edgeEffect(VScroll.edge, VScroll.page)
    }.width('100%').height('100%').backgroundColor($r('app.color.secondarySurface'))
  }
}
