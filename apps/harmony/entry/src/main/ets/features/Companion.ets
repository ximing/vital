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
  quick(icon: Resource, label: string, hint: string, route: string) {
    Row({ space: 12 }) {
      SymbolGlyph(icon).fontSize(20).fontColor([$r('app.color.accent')])
      Text(label).fontSize(15).fontColor($r('app.color.ink')).layoutWeight(1)
      Text(hint).fontSize(13).fontColor($r('app.color.muted'))
    }.width('100%').constraintSize({ minHeight: 54 })
      .padding({ left: 16, right: 16, top: 10, bottom: 10 }).accessibilityGroup(true).focusable(true)
      .onClick(() => this.go(route, ''))
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Column({ space: 6 }) {
          Text(this.day.slice(0, 4) + ' 年   /   星期' + WEEK[new Date(this.day + 'T00:00Z').getUTCDay()])
            .fontColor($r('app.color.deep')).fontSize(14)
          Text(Number(this.day.slice(5, 7)) + ' 月 ' + Number(this.day.slice(8)) + ' 日')
            .fontSize(30).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        }.alignItems(HorizontalAlign.Start).width('100%').padding(20)
          .backgroundColor($r('app.color.accentSoft')).borderRadius(20)
        Column() {
          this.quick($r('sys.symbol.plus_circle'), '新建任务', '', 'task')
          Divider().color($r('app.color.line')).width('82%')
          this.quick($r('sys.symbol.bookmark'), '快速收集', num(this.summary, 'inboxPending') + ' 条待处理', 'capture')
          Divider().color($r('app.color.line')).width('82%')
          this.quick($r('sys.symbol.bolt'), '记录精力', '', 'energy')
        }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(18)
        Row({ space: 8 }) {
          Text('今天的日程').fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.muted')])
        }.width('100%').constraintSize({ minHeight: 48 }).margin({ top: 6 }).accessibilityGroup(true)
          .accessibilityText('打开今天的日程').focusable(true).onClick(() => this.go('schedule', ''))
        if (this.error) {
          Text(this.error + ' · 点此重试').fontColor($r('app.color.danger')).onClick(() => { this.load() })
        } else if (this.tasks.length === 0) {
          Text('今天没有定时任务').fontSize(14).fontColor($r('app.color.muted'))
        }
        ForEach(this.tasks, (item: Obj) => {
          Row({ space: 12 }) {
            Text(localStamp(str(item, 'dueAt'), this.zone).slice(11)).fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.accent'))
            Text(str(item, 'title')).layoutWeight(1).fontSize(16).lineHeight(23).fontColor($r('app.color.ink')).maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%').constraintSize({ minHeight: 48 }).accessibilityGroup(true).focusable(true)
            .onClick(() => this.go('task', str(item, 'id')))
        }, (item: Obj) => JSON.stringify(item))
      }.width('100%').padding({ top: 24, bottom: 28, left: 16, right: 16 }).alignItems(HorizontalAlign.Start)
    }.height('100%').align(Alignment.Top).backgroundColor($r('app.color.mutedSurface'))
  }
}
