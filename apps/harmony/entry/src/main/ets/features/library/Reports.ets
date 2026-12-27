import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction, VSegment, VIconButton, VSectionHeader } from '../../design/Controls'
import { VSkeletonRows } from '../../design/Feedback'
import { VCalendarSheet } from '../../design/CalendarSheet'
import { api } from '../../core/Api'
import { Obj, str, num, flag, rows, obj, ymd } from '../../core/Json'
import { eventTime, formatDay, heatmapCells, heatOpacity, periodCaption, periodNames, periods, reportSnippet, shiftPeriod } from './Model'
import { notice, Issue, markChecklist } from './Controls'

@Component
export struct Reports {
  @Prop paneWidth: number = 360
  @Prop initialPeriod: string = ''
  @Prop initialAt: string = ''
  remember: (period: string, at: string) => void = () => {}
  @State private refreshing: boolean = false
  @Prop selectedId: string = ''
  @State private openedId: string = ''
  @Prop @Watch('refresh') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private selected: number = 0
  @State private data: Obj = {}
  @State private heat: Obj[] = []
  private heatMap: Map<string, Obj> = new Map<string, Obj>()
  @State private error: string = ''
  @State private loading: boolean = false
  @State private opening: boolean = false
  @State private calendarOpen: boolean = false
  @State private currentReportId: string = ''
  @State private currentReportTitle: string = ''
  @State private currentPreview: string = ''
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
    const stamp = formatDay(new Date(), str(api.user, 'timezone', 'UTC'))
    return /^\d{4}-\d{2}-\d{2}$/.test(stamp) ? stamp : ymd()
  }

  private query(): string {
    return '?type=' + periods[this.selected] + (this.at ? '&at=' + this.at : '')
  }

  private async load(index: number, at: string, followEditor: boolean = false): Promise<void> {
    this.currentDay = this.today()
    if (at && at > this.currentDay) {
      this.refreshing = false
      return
    }
    const serial = ++this.sequence
    const changed = this.selected !== index || this.at !== at
    const hadOpen = !!this.openedId && this.openedId === this.selectedId
    const shouldFollow = followEditor || (changed && hadOpen)
    if (changed) {
      this.openSequence++
      this.opening = false
      this.data = {}
      this.openedId = ''
      this.currentReportId = ''
      this.currentReportTitle = ''
      this.currentPreview = ''
    }
    this.selected = index
    this.at = at
    this.remember(periods[index], at)
    this.loading = true
    this.error = ''
    try {
      const result = await api.get('/reports/overview' + this.query())
      if (serial !== this.sequence) return
      const cells = heatmapCells(rows(result, 'heatmap'), str(result, 'heatmapGrain'))
      const nextMap = new Map<string, Obj>()
      for (const cell of cells) {
        const date = str(cell, 'date')
        if (date) nextMap.set(date, cell)
      }
      this.heatMap = nextMap
      this.heat = cells
      this.data = result
      this.loading = false
      this.refreshing = false
      if (index === 1) markChecklist('openedWeekly')
      this.loadCurrentPreview(serial, periods[index], str(obj(result, 'period'), 'start'))
      if (shouldFollow) this.openReport()
    } catch (err) {
      if (serial === this.sequence) this.error = (err as Error).message
    } finally {
      if (serial === this.sequence) {
        this.loading = false
        this.refreshing = false
      }
    }
  }

  private async loadCurrentPreview(serial: number, type: string, periodStart: string): Promise<void> {
    if (!periodStart || !this.hasWrittenCurrent()) {
      if (serial === this.sequence) {
        this.currentReportId = ''
        this.currentReportTitle = ''
        this.currentPreview = ''
      }
      return
    }
    try {
      const listed = await api.get('/reports?type=' + encodeURIComponent(type) + '&limit=20')
      if (serial !== this.sequence) return
      const match = rows(listed).find((item: Obj) => str(item, 'periodStart') === periodStart)
      if (!match || !str(match, 'id')) {
        this.currentReportId = ''
        this.currentReportTitle = ''
        this.currentPreview = ''
        return
      }
      const id = str(match, 'id')
      this.currentReportId = id
      this.currentReportTitle = str(match, 'title')
      const detail = await api.get('/reports/' + encodeURIComponent(id))
      if (serial !== this.sequence) return
      const body = str(detail, 'bodyMd')
      if (str(detail, 'title')) this.currentReportTitle = str(detail, 'title')
      this.currentPreview = reportSnippet(body, type, 120)
    } catch {
      // Non-blocking preview enrichment; fall back to overview summary.
    }
  }

  // The server creates an empty report if the period is new. Do this only on explicit open.
  private async openReport(): Promise<void> {
    if (this.opening || this.loading) return
    if (this.currentReportId && this.hasWrittenCurrent()) {
      this.openedId = this.currentReportId
      this.go('report', this.openedId)
      return
    }
    this.opening = true
    const serial = ++this.openSequence
    const query = this.query()
    try {
      const report = await api.get('/reports/current' + query)
      if (serial === this.openSequence && query === this.query()) {
        this.openedId = str(report, 'id')
        this.currentReportId = this.openedId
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

  private weekStart(): number {
    return num(api.user, 'weekStartsOn', 1) === 0 ? 0 : 1
  }

  private pickedDay(): string {
    const maxDay = this.today()
    const current = this.start()
    return current && current <= maxDay ? current : maxDay
  }

  private pick(): void {
    this.calendarOpen = true
  }

  @Builder
  private datePickerSheet() {
    VCalendarSheet({
      selected: this.pickedDay(),
      weekStartsOn: this.weekStart(),
      maxDate: this.today(),
      title: '选择日期',
      pick: (picked: string) => {
        this.calendarOpen = false
        const limit = this.today()
        this.load(this.selected, picked > limit ? limit : picked)
      },
      close: () => { this.calendarOpen = false }
    })
  }

  private cellFor(date: string): Obj {
    if (!date) return {}
    return this.heatMap.get(date) || {}
  }

  private hasWrittenCurrent(): boolean {
    return num(obj(this.data, 'totals'), 'wrote') > 0 || flag(this.cellFor(this.start()), 'wrote')
  }

  private periodSummary(): string {
    const totals = obj(this.data, 'totals')
    const completed = num(totals, 'completed')
    const captured = num(totals, 'captured')
    const delta = num(totals, 'completedDelta')
    const name = periodNames[this.selected]
    if (this.hasWrittenCurrent()) {
      const deltaText = delta > 0 ? ' · 较上期 +' + delta.toString() + ' 完成' :
        delta < 0 ? ' · 较上期 ' + delta.toString() + ' 完成' : ''
      return '本期已撰写' + name + deltaText
    }
    if (completed > 0 || captured > 0) {
      return '本期尚未撰写' + name + ' · 完成 ' + completed.toString() + ' 件，收集 ' + captured.toString() + ' 条'
    }
    return '本期尚未撰写' + name + '，点此开始记录'
  }

  private selectHeatDate(date: string): void {
    if (!date || date > this.currentDay) return
    if (date === this.start()) {
      this.openReport()
      return
    }
    const follow = (!!this.openedId && this.openedId === this.selectedId) || this.paneWidth >= 600 && flag(this.cellFor(date), 'wrote')
    this.load(this.selected, date, follow)
  }

  private heatText(cell: Obj): string {
    const date = str(cell, 'date')
    const grain = str(this.data, 'heatmapGrain')
    if (grain === 'year') return date.slice(0, 4)
    if (grain === 'month') return Number(date.slice(5, 7)).toString() + '月'
    return Number(date.slice(8)).toString()
  }

  private gutter(): number {
    return this.paneWidth >= 320 ? VSpace.lg : VSpace.sm
  }

  // An unfolded pane can still be only 280 vp wide. Use the side margins
  // before reducing any of the seven dates below a 40 vp hit target.
  private calendarCardPadding(): number {
    if (str(this.data, 'heatmapGrain') !== 'day') return VSpace.md
    return this.paneWidth < 332 ? 0 : VSpace.sm
  }

  private calendarGutter(): number {
    if (str(this.data, 'heatmapGrain') !== 'day') return this.gutter()
    return Math.min(this.gutter(), Math.max(0, (this.paneWidth - VSize.denseHit * 7 - this.calendarCardPadding() * 2) / 2))
  }

  @Builder
  private stat(label: string, key: string, dot: Resource) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Circle().width(7).height(7).fill(dot)
        Text(num(obj(this.data, 'totals'), key).toString()).fontSize(VType.hero)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      }.alignItems(VerticalAlign.Center)
      Text(label).fontSize(VType.caption).fontColor($r('app.color.subtle'))
    }.layoutWeight(1).accessibilityGroup(true)
  }

  @Builder
  private period() {
    Column({ space: VSpace.sm }) {
      Row() {
        VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '上一期',
          tap: () => this.load(this.selected, this.shift(-1)) })
        Row({ space: VSpace.xs }) {
          Text(periodCaption(periods[this.selected], this.start(), str(obj(this.data, 'period'), 'end')))
            .fontWeight(FontWeight.Medium).maxLines(1).minFontSize(VType.caption).maxFontSize(VType.body)
            .fontColor($r('app.color.ink')).textAlign(TextAlign.Center).flexShrink(1)
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
        }.layoutWeight(1).justifyContent(FlexAlign.Center).constraintSize({ minHeight: VSize.hit })
          .accessibilityGroup(true).accessibilityText('选择复盘日期 ' + this.start()).onClick(() => this.pick())
        VIconButton({ glyph: $r('sys.symbol.chevron_right'), label: '下一期', disabled: this.shift(1) > this.currentDay,
          tap: () => this.load(this.selected, this.shift(1)) })
      }.width('100%')

      Column({ space: VSpace.md }) {
        Row() {
          this.stat('完成', 'completed', $r('app.color.accent'))
          Divider().vertical(true).height(28).color($r('app.color.line'))
          this.stat('结转', 'carried', $r('app.color.blue'))
          Divider().vertical(true).height(28).color($r('app.color.line'))
          this.stat('收集', 'captured', $r('app.color.amber'))
        }.width('100%').padding({ top: VSpace.sm, bottom: VSpace.xs })
        Column({ space: VSpace.xs }) {
          Row({ space: VSpace.sm }) {
            Circle().width(7).height(7)
              .fill(this.hasWrittenCurrent() ? $r('app.color.accent') : $r('app.color.subtle'))
            Text(this.hasWrittenCurrent() ?
              (this.currentReportTitle || '本期' + periodNames[this.selected] + '已记录') :
              '本期尚未撰写' + periodNames[this.selected])
              .fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.hasWrittenCurrent() ? '继续编辑' : '写复盘')
              .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
          }.width('100%').alignItems(VerticalAlign.Center)
          if (this.currentPreview) {
            Text(this.currentPreview)
              .fontSize(VType.label).lineHeight('20fp').fontColor($r('app.color.muted'))
              .width('100%').maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Text(this.periodSummary())
            .fontSize(VType.caption).fontColor($r('app.color.subtle'))
            .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%').alignItems(HorizontalAlign.Start).constraintSize({ minHeight: VSize.denseHit })
          .padding({ left: VSpace.sm, right: VSpace.sm, top: VSpace.sm, bottom: VSpace.sm })
          .backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.control)
          .enabled(!this.opening && !this.loading)
          .accessibilityGroup(true)
          .accessibilityText((this.currentPreview || this.periodSummary()) + '，点按打开' + periodNames[this.selected])
          .onClick(() => this.openReport())
        Divider().color($r('app.color.line')).strokeWidth(0.5)
        Row({ space: VSpace.xs }) {
          VAction({ label: '回到当期', mode: 'plain', tap: () => this.load(this.selected, '') })
          Blank()
          VAction({ label: this.opening ? '打开中…' : this.openedId && this.openedId === this.selectedId ?
            '正在阅读' + periodNames[this.selected] : this.hasWrittenCurrent() ? '继续编辑' : '写复盘',
            mode: this.openedId && this.openedId === this.selectedId ? 'soft' : 'primary',
            active: !!this.openedId && this.openedId === this.selectedId,
            disabled: this.opening || this.loading, tap: () => this.openReport() })
        }.width('100%')
      }.width('100%').padding({ left: VSpace.md, right: VSpace.md, top: VSpace.sm, bottom: VSpace.sm })
        .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
    }.width('100%')
  }

  @Builder
  private heatCell(date: string) {
    Column() {
      if (date) {
        Stack() {
          Row().width('100%').height('100%').borderRadius(VRadius.control)
            .backgroundColor($r('app.color.accent'))
            .opacity(date === this.start() ? 1 : heatOpacity(num(this.cellFor(date), 'completed')))
          Column({ space: 1 }) {
            Text(this.heatText(this.cellFor(date))).fontSize(VType.control)
              .fontWeight(date === this.start() ? FontWeight.Bold : FontWeight.Regular)
              .fontColor(date === this.start() ? $r('app.color.onAccent') : $r('app.color.ink'))
            Circle().width(3.5).height(3.5).opacity(flag(this.cellFor(date), 'wrote') ? 1 : 0)
              .fill(date === this.start() ? $r('app.color.onAccent') : $r('app.color.deep'))
          }.justifyContent(FlexAlign.Center).padding({ top: VSpace.xs })
        }.width(this.paneWidth < 304 ? '78%' : '90%')
          .constraintSize({ maxWidth: str(this.data, 'heatmapGrain') === 'day' ? VSize.denseHit : 88 })
          .height(this.paneWidth < 304 ? VSize.action : 34).borderRadius(VRadius.control)
          .border({ width: date === this.currentDay && this.currentDay !== this.start() ? 1.25 : 0,
            color: $r('app.color.accent') })
          .opacity(date > this.currentDay ? 0.38 : 1)
      }
    }.width(str(this.data, 'heatmapGrain') === 'day' ? '14.28%' : '25%')
      .height(VSize.denseHit).justifyContent(FlexAlign.Center)
      .focusable(!!date && date <= this.currentDay)
      .accessibilityGroup(true).accessibilityLevel(date ? 'auto' : 'no')
      .accessibilitySelected(date === this.start())
      .accessibilityText(date +
        (date === this.start() ? '，已选中' : '') +
        (date === this.currentDay ? '，今天' : '') +
        '，完成 ' + num(this.cellFor(date), 'completed').toString() + ' 件' +
        (flag(this.cellFor(date), 'wrote') ? '，已写复盘' : ''))
      .enabled(!!date && date <= this.currentDay)
      .onClick(() => this.selectHeatDate(date))
  }

  @Builder
  private legend() {
    Row({ space: VSpace.xs }) {
      Text('完成数').fontSize(VType.caption).fontColor($r('app.color.muted')).margin({ right: VSpace.xs })
      Text('少').fontSize(VType.micro).fontColor($r('app.color.subtle'))
      ForEach([1, 2, 3, 5], (count: number) => {
        Row().width(10).height(10).borderRadius(3).backgroundColor($r('app.color.accent')).opacity(heatOpacity(count))
      }, (count: number) => count.toString())
      Text('多').fontSize(VType.micro).fontColor($r('app.color.subtle'))
      Blank()
      Circle().width(4).height(4).fill($r('app.color.deep'))
      Text('已写复盘').fontSize(VType.caption).fontColor($r('app.color.subtle'))
    }.width('100%').padding({ left: VSpace.sm, right: VSpace.sm })
  }

  @Builder
  private calendar() {
    Column({ space: VSpace.sm }) {
      Column() {
        VSectionHeader({
          title: '历史复盘',
          rightText: str(this.data, 'heatmapGrain') !== 'year' ?
            this.start().slice(0, str(this.data, 'heatmapGrain') === 'day' ? 7 : 4) : ''
        })
      }.width('100%').padding({ left: this.gutter(), right: this.gutter() })

      Column() {
        Column({ space: VSpace.sm }) {
          if (str(this.data, 'heatmapGrain') === 'day') {
            Row() {
              ForEach(['一', '二', '三', '四', '五', '六', '日'], (d: string) => {
                Text(d).fontSize(VType.caption).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.subtle')).layoutWeight(1).textAlign(TextAlign.Center)
              }, (d: string) => d)
            }.width('100%')
          }
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.heat, (cell: Obj) => {
              this.heatCell(str(cell, 'date'))
            }, (cell: Obj, index: number) => str(cell, 'date') || ('pad-' + index.toString()))
          }.width('100%')
          Divider().color($r('app.color.line')).strokeWidth(0.5)
          this.legend()
          Row({ space: VSpace.xs }) {
            SymbolGlyph($r('sys.symbol.flame')).fontSize(13).fontColor([$r('app.color.amber')])
            Text('连续完成 ' + num(obj(this.data, 'streaks'), 'completedDays') + ' 天 · 连续记录 ' +
              num(obj(this.data, 'streaks'), 'wroteDays') + ' 天')
              .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
              .layoutWeight(1).maxLines(2)
          }.width('100%').padding({ left: VSpace.sm, right: VSpace.sm, top: 2 })
        }.width('100%').padding({ left: this.calendarCardPadding(), right: this.calendarCardPadding(),
          top: VSpace.md, bottom: VSpace.md })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
      }.width('100%').padding({ left: this.calendarGutter(), right: this.calendarGutter() })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private recent() {
    Column({ space: VSpace.sm }) {
      VSectionHeader({
        title: '最近完成',
        count: rows(this.data, 'recentDone').length ? String(rows(this.data, 'recentDone').length) : ''
      })
      Column() {
        if (!rows(this.data, 'recentDone').length) {
          Text('本期还没有完成记录').fontColor($r('app.color.subtle')).fontSize(VType.control)
            .width('100%').padding(VSpace.md)
        }
        ForEach(rows(this.data, 'recentDone'), (item: Obj, index: number) => {
          Column() {
            Row({ space: VSpace.sm }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontColor([$r('app.color.accent')]).fontSize(17)
              Text(str(item, 'title')).layoutWeight(1).fontSize(VType.label).lineHeight('21fp')
                .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(eventTime(str(item, 'completedAt'), str(api.user, 'timezone', 'UTC'), false))
                .fontSize(VType.caption).fontColor($r('app.color.subtle'))
            }.width('100%').constraintSize({ minHeight: VSize.hit })
              .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs, bottom: VSpace.xs })
              .onClick(() => this.go('task', str(item, 'taskId')))
            if (index + 1 < rows(this.data, 'recentDone').length) {
              Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: 42 })
            }
          }.width('100%')
        }, (item: Obj) => str(item, 'taskId') + str(item, 'completedAt') + str(item, 'title'))
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle).clip(true)
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: this.gutter(), right: this.gutter() })
  }

  @Builder
  private page() {
    Scroll() {
      Column({ space: VSpace.md }) {
        Column({ space: VSpace.sm }) {
          VSegment({ labels: periodNames, selected: this.selected, select: (index: number) => {
            if (index !== this.selected) this.load(index, '')
          } })
          if (this.error) {
            Issue({ message: this.error, retry: () => this.refresh() })
          }
          if (this.start()) {
            this.period()
          }
        }.width('100%').padding({ left: this.gutter(), right: this.gutter() })
        if (this.start()) {
          this.calendar()
          this.recent()
        } else if (this.loading) {
          Column() {
            VSkeletonRows({ count: 4 })
          }.width('100%').padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs })
        }
      }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
        .padding({ top: VSpace.xs, bottom: this.paneWidth < 600 ? VSpace.lg : VSpace.xxl })
    }.width('100%').height('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      .scrollBar(this.paneWidth < 304 ? BarState.Off : BarState.Auto)
  }

  build() {
    Refresh({ refreshing: $$this.refreshing }) {
      this.page()
    }.width('100%').height('100%').onRefreshing(() => this.refresh())
      .bindSheet($$this.calendarOpen, this.datePickerSheet(), {
        detents: [SheetSize.FIT_CONTENT, SheetSize.MEDIUM],
        showClose: false,
        dragBar: true,
        preferType: SheetType.BOTTOM,
        backgroundColor: $r('app.color.elevated'),
        onDisappear: () => { this.calendarOpen = false }
      })
  }
}
