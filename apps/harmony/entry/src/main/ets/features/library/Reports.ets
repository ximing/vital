import { api } from '../../core/Api'
import { Obj, str, num, flag, rows, obj, ymd } from '../../core/Json'
import { eventTime, heatmapCells, heatOpacity, periodCaption, periodNames, periods, shiftPeriod } from './Model'
import { notice, Chip, ChoiceStrip, Issue, markChecklist } from './Controls'

@Component
export struct Reports {
  @Prop initialPeriod: string = ''
  @Prop initialAt: string = ''
  remember: (period: string, at: string) => void = () => {}
  @Prop compact: boolean = false
  @State private refreshing: boolean = false
  @Prop selectedId: string = ''
  @State private openedId: string = ''
  @Prop @Watch('refresh') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private selected: number = 0
  @State private data: Obj = {}
  @State private heat: Obj[] = []
  @State private error: string = ''
  @State private loading: boolean = false
  @State private opening: boolean = false
  private at: string = ''
  private sequence: number = 0
  private openSequence: number = 0
  @State private currentDay: string = ''

  aboutToAppear(): void {
    this.selected = Math.max(0, periods.indexOf(this.initialPeriod))
    this.at = this.initialAt <= this.today() ? this.initialAt : ''
    this.refresh()
  }

  aboutToDisappear(): void {
    this.sequence++
    this.openSequence++
  }

  private refresh(): void {
    this.load(this.selected, this.at)
  }

  private today(): string {
    const stamp = new Intl.DateTimeFormat('sv-SE', {
      timeZone: str(api.user, 'timezone', 'UTC'), year: 'numeric', month: '2-digit', day: '2-digit'
    }).format(new Date())
    return /^\d{4}-\d{2}-\d{2}$/.test(stamp) ? stamp : ymd()
  }

  private query(): string {
    return '?type=' + periods[this.selected] + (this.at ? '&at=' + this.at : '')
  }

  private async load(index: number, at: string): Promise<void> {
    this.currentDay = this.today()
    if (at && at > this.currentDay) {
      this.refreshing = false
      return
    }
    const serial = ++this.sequence
    if (this.selected !== index || this.at !== at) {
      this.openSequence++
      this.opening = false
      this.data = {}
      this.openedId = ''
    }
    this.selected = index
    this.at = at
    this.remember(periods[index], at)
    this.loading = true
    this.error = ''
    try {
      const result = await api.get('/reports/overview' + this.query())
      if (serial !== this.sequence) return
      this.heat = heatmapCells(rows(result, 'heatmap'), str(result, 'heatmapGrain'))
      this.data = result
      if (index === 1) markChecklist('openedWeekly')
    } catch (err) {
      if (serial === this.sequence) this.error = (err as Error).message
    } finally {
      if (serial === this.sequence) {
        this.loading = false
        this.refreshing = false
      }
    }
  }

  // The server creates an empty report if the period is new. Do this only on explicit open.
  private async openReport(): Promise<void> {
    if (this.opening || this.loading) return
    this.opening = true
    const serial = ++this.openSequence
    const query = this.query()
    try {
      const report = await api.get('/reports/current' + query)
      if (serial === this.openSequence && query === this.query()) {
        this.openedId = str(report, 'id')
        this.go('report', this.openedId)
      }
    } catch (err) {
      if (serial === this.openSequence) notice(this.getUIContext(), (err as Error).message)
    } finally {
      if (serial === this.openSequence) this.opening = false
    }
  }

  private start(): string {
    return str(obj(this.data, 'period'), 'start')
  }

  private shift(by: number): string {
    return shiftPeriod(this.start(), periods[this.selected], by)
  }

  private pick(): void {
    this.getUIContext().showDatePickerDialog({
      selected: new Date(this.start() + 'T12:00:00'), start: new Date(1900, 0, 1),
      end: new Date(this.today() + 'T23:59:59'), onDateAccept: (date: Date) => this.load(this.selected, ymd(date))
    })
  }

  private heatText(cell: Obj): string {
    const date = str(cell, 'date')
    const grain = str(this.data, 'heatmapGrain')
    if (grain === 'year') return date.slice(0, 4)
    if (grain === 'month') return Number(date.slice(5, 7)).toString() + '月'
    return Number(date.slice(8)).toString()
  }

  @Builder
  private stat(label: string, key: string) {
    Column({ space: 3 }) {
      Text(num(obj(this.data, 'totals'), key).toString()).fontSize(26).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.deep'))
      Text(label).fontWeight(FontWeight.Medium).fontSize(13).fontColor($r('app.color.muted'))
    }.layoutWeight(1)
  }

  @Builder
  private period() {
    Column({ space: 14 }) {
      Row({ space: 6 }) {
        Button('‹').padding(0).width(44).height(44).fontSize(22).fontColor($r('app.color.deep'))
          .accessibilityText('上一期').backgroundColor($r('app.color.mutedSurface'))
          .onClick(() => this.load(this.selected, this.shift(-1)))
        Text(periodCaption(periods[this.selected], this.start(), str(obj(this.data, 'period'), 'end')) + ' ▾').layoutWeight(1)
          .fontWeight(FontWeight.Medium).maxLines(1).minFontSize(11).maxFontSize(16)
          .fontColor($r('app.color.ink')).textAlign(TextAlign.Center)
          .constraintSize({ minHeight: 44 }).accessibilityText('选择复盘日期 ' + this.start())
          .onClick(() => this.pick())
        Button('›').padding(0).width(44).height(44).fontSize(22).fontColor($r('app.color.deep'))
          .accessibilityText('下一期').backgroundColor($r('app.color.mutedSurface'))
          .enabled(this.shift(1) <= this.currentDay).onClick(() => this.load(this.selected, this.shift(1)))
      }.width('100%')
      Row() {
        this.stat('完成', 'completed')
        this.stat('结转', 'carried')
        this.stat('收集', 'captured')
      }.width('100%')
      Row({ space: 8 }) {
        Chip({ label: '回到当期', action: () => this.load(this.selected, '') })
        Button(this.opening ? '打开中…' : this.openedId && this.openedId === this.selectedId ?
          '正在阅读' + periodNames[this.selected] : '打开' + periodNames[this.selected] + '  →')
          .fontSize(14).padding({ left: 4, right: 4 }).height(44).layoutWeight(1).fontColor($r('app.color.onAccent'))
          .backgroundColor($r('app.color.accent')).enabled(!this.opening && !this.loading)
          .onClick(() => this.openReport())
      }.width('100%')
    }.width('100%').padding(16).borderRadius(18)
    .backgroundColor(this.openedId && this.openedId === this.selectedId ? $r('app.color.accentSoft') : $r('app.color.surface'))
  }

  @Builder
  private calendar() {
    Column({ space: 10 }) {
      if (str(this.data, 'heatmapGrain') === 'day') {
        Row() {
          ForEach(['一', '二', '三', '四', '五', '六', '日'], (d: string) => {
            Text(d).fontSize(12).fontColor($r('app.color.muted')).layoutWeight(1).textAlign(TextAlign.Center)
          }, (d: string) => d)
        }.width('100%')
      }
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.heat, (cell: Obj) => {
          Column() {
            if (str(cell, 'date')) {
              Stack() {
                Row().width('100%').height(44).borderRadius(14).backgroundColor($r('app.color.accent'))
                  .opacity(str(cell, 'date') === this.start() ? 1 : heatOpacity(num(cell, 'completed')))
                Column({ space: 2 }) {
                  Text(this.heatText(cell)).fontSize(13).fontWeight(FontWeight.Medium)
                    .fontColor(str(cell, 'date') === this.start() ? $r('app.color.onAccent') : $r('app.color.ink'))
                  if (flag(cell, 'wrote')) {
                    Circle().width(4).height(4)
                      .fill(str(cell, 'date') === this.start() ? $r('app.color.onAccent') : $r('app.color.ink'))
                  }
                }.justifyContent(FlexAlign.Center)
              }.width('94%').height(44).borderRadius(14)
              .backgroundColor($r('app.color.canvas'))
              .border({ width: str(cell, 'date') === this.currentDay ? 1 : 0, color: $r('app.color.accent') })
              .opacity(str(cell, 'date') > this.currentDay ? 0.42 : 1)
              .accessibilityGroup(true).accessibilityText(str(cell, 'date') +
                (str(cell, 'date') === this.start() ? '，已选中' : '') +
                (str(cell, 'date') === this.currentDay ? '，今天' : '') +
                '，完成 ' + num(cell, 'completed').toString() + ' 件' + (flag(cell, 'wrote') ? '，已写复盘' : ''))
              .enabled(str(cell, 'date') <= this.currentDay).onClick(() => this.load(this.selected, str(cell, 'date')))
            }
          }.width(str(this.data, 'heatmapGrain') === 'day' ? '14.28%' : '25%').height(46)
        }, (cell: Obj, index: number) => index.toString() + str(cell, 'date') +
          num(cell, 'completed').toString() + flag(cell, 'wrote').toString() + this.start() + this.currentDay)
      }.width('100%')
      Text('颜色越深，完成越多。圆点表示写过复盘。').fontSize(12).fontColor($r('app.color.muted'))
      Text('连续完成 ' + num(obj(this.data, 'streaks'), 'completedDays') + ' 天  ·  连续记录 ' +
        num(obj(this.data, 'streaks'), 'wroteDays') + ' 天').fontSize(13).fontColor($r('app.color.deep'))
    }.width('100%').padding(14).alignItems(HorizontalAlign.Start).borderRadius(18).backgroundColor($r('app.color.surface'))
  }

  @Builder
  private page() {
    Scroll() {
      Column({ space: 14 }) {
        ChoiceStrip({ labels: periodNames, selected: this.selected, select: (index: number) => {
          if (index !== this.selected) this.load(index, '')
        } })
        if (this.error) {
          Issue({ message: this.error, retry: () => this.refresh() })
        }
        if (this.start()) {
          this.period()
          Row() {
            Text('历史复盘').fontColor($r('app.color.ink')).fontSize(17).fontWeight(FontWeight.Medium).layoutWeight(1)
            if (str(this.data, 'heatmapGrain') !== 'year') {
              Text(this.start().slice(0, str(this.data, 'heatmapGrain') === 'day' ? 7 : 4)).fontSize(14)
                .fontColor($r('app.color.muted'))
            }
          }.width('100%')
          this.calendar()
          Text('最近完成').fontColor($r('app.color.ink')).fontSize(17).fontWeight(FontWeight.Medium)
          if (!rows(this.data, 'recentDone').length) {
            Text('本期还没有完成记录').fontColor($r('app.color.muted')).fontSize(14)
          }
          ForEach(rows(this.data, 'recentDone'), (item: Obj) => {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle')).fontColor([$r('app.color.accent')]).fontSize(18)
              Text(str(item, 'title')).layoutWeight(1).fontSize(15).fontColor($r('app.color.ink')).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(eventTime(str(item, 'completedAt'), str(api.user, 'timezone', 'UTC'), false)).fontSize(12).fontColor($r('app.color.muted'))
            }.width('100%').constraintSize({ minHeight: 48 }).padding(12).borderRadius(14).backgroundColor($r('app.color.surface'))
            .onClick(() => this.go('task', str(item, 'taskId')))
          }, (item: Obj) => str(item, 'taskId') + str(item, 'completedAt') + str(item, 'title'))
        } else if (this.loading) {
          LoadingProgress().height(34).width(34).color($r('app.color.accent'))
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 14, right: 14, top: 6, bottom: this.compact ? 84 : 24 })
    }.width('100%').height('100%').align(Alignment.Top)
  }

  build() {
    Refresh({ refreshing: $$this.refreshing }) {
      this.page()
    }.width('100%').height('100%').onRefreshing(() => this.refresh())
  }
}
