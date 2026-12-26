import { VScroll } from '../design/Scrolling'
import { VRadius, VSize, VSpace, VType } from '../design/Tokens'
import { VMenuRow } from '../design/Rows'
import { api } from '../core/Api'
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
  private zone: string = str(api.user, 'timezone', 'UTC')
  private request: number = 0

  aboutToAppear(): void { this.load() }

  async load(): Promise<void> {
    const request = ++this.request
    this.zone = str(api.user, 'timezone', 'UTC')
    this.day = todayIn(this.zone)
    try {
      const board = await api.get('/today')
      if (request !== this.request) return
      this.summary = obj(board, 'pulse')
      this.tasks = rows(board, 'tasks')
        .filter((t: Obj) => !flag(t, 'isAllDay') && !!str(t, 'dueAt') && str(t, 'status') !== 'done' &&
          str(t, 'status') !== 'canceled' && localStamp(str(t, 'dueAt'), this.zone).startsWith(this.day))
        .sort((a: Obj, b: Obj) => Date.parse(str(a, 'dueAt')) - Date.parse(str(b, 'dueAt')))
      this.error = ''
    } catch (e) {
      if (request === this.request) this.error = (e as Error).message
    }
  }

  aboutToDisappear(): void { this.request++ }

  @Builder
  calendarLink() {
    Row({ space: VSpace.sm }) {
      Text(Number(this.day.slice(5, 7)) + '月' + Number(this.day.slice(8)) + '日')
        .fontSize(VType.title).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      Text('星期' + WEEK[new Date(this.day + 'T00:00Z').getUTCDay()])
        .fontSize(VType.control).fontColor($r('app.color.deep')).layoutWeight(1)
      SymbolGlyph($r('sys.symbol.calendar')).fontSize(VSize.icon).fontColor([$r('app.color.deep')])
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
          Circle().width(6).height(6).fill($r('app.color.accent'))
          Row().width(1).layoutWeight(1)
            .backgroundColor(index + 1 < this.tasks.length ? $r('app.color.line') : Color.Transparent)
        }.height(48)
      }.width(VSpace.sm)
      Text(str(item, 'title')).layoutWeight(1).fontSize(VType.label).lineHeight('21fp')
        .fontColor($r('app.color.ink')).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ top: VSpace.sm, bottom: VSpace.sm })
    }.width('100%').constraintSize({ minHeight: 48 }).accessibilityGroup(true).focusable(true)
      .onClick(() => this.go('task', str(item, 'id')))
  }

  build() {
    Scroll() {
      Column() {
        this.calendarLink()
        Column() {
          VMenuRow({ glyph: $r('sys.symbol.plus_circle'), label: '新建任务', chevron: false,
            tap: () => this.go('task', '') })
          VMenuRow({ glyph: $r('sys.symbol.bookmark'), label: '快速收集', chevron: false,
            hint: num(this.summary, 'inboxPending') ? num(this.summary, 'inboxPending') + ' 条待处理' : '',
            tap: () => this.go('capture', '') })
          VMenuRow({ glyph: $r('sys.symbol.bolt'), label: '记录精力', chevron: false,
            tap: () => this.go('energy', '') })
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .margin({ top: VSpace.sm, bottom: VSpace.lg })
        Row({ space: VSpace.sm }) {
          Text('今天的日程').fontSize(VType.body).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.caption).fontColor([$r('app.color.muted')])
        }.width('100%').constraintSize({ minHeight: VSize.hit }).accessibilityGroup(true)
          .accessibilityText('打开今天的日程').focusable(true).onClick(() => this.go('schedule', ''))
        if (this.error) {
          Text(this.error + ' · 点此重试').fontSize(VType.control).fontColor($r('app.color.danger'))
            .constraintSize({ minHeight: VSize.hit }).focusable(true).onClick(() => { this.load() })
        } else if (this.tasks.length === 0) {
          Text('今天没有定时任务').fontSize(VType.control).fontColor($r('app.color.muted'))
        }
        ForEach(this.tasks, (item: Obj, index: number) => {
          this.agendaItem(item, index)
        }, (item: Obj, index: number) => index + ':' + this.tasks.length + ':' + JSON.stringify(item))
      }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, bottom: VSpace.xxl })
        .alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.secondarySurface'))
      .edgeEffect(VScroll.edge, VScroll.page)
  }
}
