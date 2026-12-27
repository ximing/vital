import { ymd } from '../core/Json'
import { VAction, VIconButton } from './Controls'
import { VScroll } from './Scrolling'
import { VRadius, VSize, VSpace, VType } from './Tokens'

const WEEKDAYS_SUN: string[] = ['日', '一', '二', '三', '四', '五', '六']
const WEEKDAYS_MON: string[] = ['一', '二', '三', '四', '五', '六', '日']
const MONTH_ROWS: number[][] = [
  [1, 2, 3, 4],
  [5, 6, 7, 8],
  [9, 10, 11, 12]
]

function pad2(n: number): string {
  return String(n).padStart(2, '0')
}

function formatYmd(year: number, month: number, day: number): string {
  return String(year).padStart(4, '0') + '-' + pad2(month) + '-' + pad2(day)
}

function parseYmd(value: string): number[] | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec((value || '').trim())
  if (!match) return null
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  if (month < 1 || month > 12 || day < 1 || day > 31) return null
  return [year, month, day]
}

function shiftYmd(base: string, deltaDays: number): string {
  const parts = parseYmd(base)
  if (!parts) return base
  const date = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2] + deltaDays))
  return date.toISOString().slice(0, 10)
}

function nextMondayYmd(today: string): string {
  const parts = parseYmd(today)
  if (!parts) return today
  const dow = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2])).getUTCDay()
  const delta = dow === 0 ? 1 : 8 - dow
  return shiftYmd(today, delta)
}

function buildMonthRows(year: number, month: number, weekStartsOn: number): string[][] {
  const firstDow = new Date(Date.UTC(year, month - 1, 1)).getUTCDay()
  const firstCol = weekStartsOn === 0 ? 0 : 1
  const lead = (firstDow - firstCol + 7) % 7
  const start = shiftYmd(formatYmd(year, month, 1), -lead)
  const rows: string[][] = []
  for (let row = 0; row < 6; row++) {
    const line: string[] = []
    for (let col = 0; col < 7; col++) {
      line.push(shiftYmd(start, row * 7 + col))
    }
    rows.push(line)
  }
  return rows
}

@Component
export struct VCalendarSheet {
  @Prop @Watch('syncMonth') selected: string = '' // YYYY-MM-DD
  @Prop weekStartsOn: number = 1 // 0=周日 1=周一
  @Prop maxDate: string = '' // 可选最大日期 YYYY-MM-DD
  @Prop title: string = '选择日期'
  pick: (ymd: string) => void = () => {}
  close: () => void = () => {}

  @State private viewYear: number = 2026
  @State private viewMonth: number = 1
  @State private pickingYearMonth: boolean = false

  aboutToAppear(): void {
    this.syncMonth()
  }

  private today(): string {
    return ymd(new Date())
  }

  private syncMonth(): void {
    const parsed = parseYmd(this.selected) ?? parseYmd(this.today())
    if (parsed) {
      this.viewYear = parsed[0]
      this.viewMonth = parsed[1]
    }
  }

  private currentMonthPrefix(): string {
    return String(this.viewYear).padStart(4, '0') + '-' + pad2(this.viewMonth)
  }

  private monthPrefix(year: number, month: number): string {
    return String(year).padStart(4, '0') + '-' + pad2(month)
  }

  private isDisabledDay(day: string): boolean {
    return Boolean(this.maxDate && day > this.maxDate)
  }

  private isDisabledMonth(year: number, month: number): boolean {
    return Boolean(this.maxDate && this.monthPrefix(year, month) > this.maxDate.slice(0, 7))
  }

  private canStepNextMonth(): boolean {
    const nextYear = this.viewMonth === 12 ? this.viewYear + 1 : this.viewYear
    const nextMonth = this.viewMonth === 12 ? 1 : this.viewMonth + 1
    return !this.isDisabledMonth(nextYear, nextMonth)
  }

  private canStepNextYear(): boolean {
    return !this.maxDate || this.viewYear + 1 <= Number(this.maxDate.slice(0, 4))
  }

  private shiftMonth(delta: number): void {
    let month = this.viewMonth + delta
    let year = this.viewYear
    while (month < 1) {
      month += 12
      year -= 1
    }
    while (month > 12) {
      month -= 12
      year += 1
    }
    if (year < 1900 || year > 2100) return
    if (delta > 0 && this.isDisabledMonth(year, month)) return
    this.viewYear = year
    this.viewMonth = month
  }

  private shiftYear(delta: number): void {
    const next = this.viewYear + delta
    if (next < 1900 || next > 2100) return
    if (delta > 0 && !this.canStepNextYear()) return
    this.viewYear = next
  }

  private chooseDay(day: string): void {
    if (this.isDisabledDay(day)) return
    this.pick(day)
  }

  private weekdayHeaders(): string[] {
    return this.weekStartsOn === 0 ? WEEKDAYS_SUN : WEEKDAYS_MON
  }

  @Builder
  quickChips() {
    Row({ space: VSpace.sm }) {
      VAction({
        mode: 'soft',
        label: '今天',
        active: this.selected === this.today(),
        disabled: this.isDisabledDay(this.today()),
        tap: () => this.chooseDay(this.today())
      })
      VAction({
        mode: 'soft',
        label: '明天',
        active: this.selected === shiftYmd(this.today(), 1),
        disabled: this.isDisabledDay(shiftYmd(this.today(), 1)),
        tap: () => this.chooseDay(shiftYmd(this.today(), 1))
      })
      VAction({
        mode: 'soft',
        label: '下周一',
        active: this.selected === nextMondayYmd(this.today()),
        disabled: this.isDisabledDay(nextMondayYmd(this.today())),
        tap: () => this.chooseDay(nextMondayYmd(this.today()))
      })
    }.width('100%').justifyContent(FlexAlign.Start)
  }

  @Builder
  yearMonthPanel() {
    Column({ space: VSpace.md }) {
      Row() {
        VIconButton({
          glyph: $r('sys.symbol.chevron_left'),
          label: '上一年',
          disabled: this.viewYear <= 1900,
          tap: () => this.shiftYear(-1)
        })
        Text(this.viewYear + '年')
          .fontSize(VType.section)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        VIconButton({
          glyph: $r('sys.symbol.chevron_right'),
          label: '下一年',
          disabled: this.viewYear >= 2100 || !this.canStepNextYear(),
          tap: () => this.shiftYear(1)
        })
      }.width('100%').alignItems(VerticalAlign.Center)

      ForEach(MONTH_ROWS, (row: number[]) => {
        Row({ space: VSpace.sm }) {
          ForEach(row, (month: number) => {
            Column() {
              VAction({
                mode: 'soft',
                label: month + '月',
                active: this.viewMonth === month,
                disabled: this.isDisabledMonth(this.viewYear, month),
                fill: true,
                tap: () => {
                  this.viewMonth = month
                  this.pickingYearMonth = false
                }
              })
            }.layoutWeight(1)
          }, (month: number) => String(month))
        }.width('100%')
      }, (row: number[]) => row.join('-'))
    }.width('100%').padding({ top: VSpace.xs, bottom: VSpace.sm })
  }

  @Builder
  dayCell(day: string, today: string, monthPrefix: string) {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        Text(String(Number(day.slice(8))))
          .fontSize(VType.label)
          .fontWeight(day === this.selected || day === today ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(day === this.selected ? $r('app.color.onAccent') :
            day === today ? $r('app.color.deep') :
            day.startsWith(monthPrefix) ? $r('app.color.ink') : $r('app.color.subtle'))
          .opacity(!day.startsWith(monthPrefix) && day !== this.selected ? 0.45 : 1)
      }
      .width(34)
      .height(34)
      .borderRadius(VRadius.pill)
      .backgroundColor(day === this.selected ? $r('app.color.accent') :
        day === today ? $r('app.color.accentSoft') : Color.Transparent)
    }
    .layoutWeight(1)
    .height(VSize.denseHit)
    .padding(0)
    .backgroundColor(Color.Transparent)
    .borderRadius(VRadius.control)
    .opacity(this.isDisabledDay(day) ? 0.3 : 1)
    .enabled(!this.isDisabledDay(day))
    .accessibilityText(day)
    .accessibilitySelected(day === this.selected)
    .onClick(() => this.chooseDay(day))
  }

  @Builder
  monthGrid() {
    Column({ space: VSpace.xs }) {
      Row() {
        ForEach(this.weekdayHeaders(), (label: string) => {
          Text(label)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .fontSize(VType.caption)
            .fontColor($r('app.color.subtle'))
            .height(24)
        }, (label: string) => label)
      }.width('100%')

      ForEach(buildMonthRows(this.viewYear, this.viewMonth, this.weekStartsOn), (week: string[], rowIndex: number) => {
        Row() {
          ForEach(week, (day: string) => {
            this.dayCell(day, this.today(), this.currentMonthPrefix())
          }, (day: string) => day)
        }.width('100%')
      }, (_: string[], rowIndex: number) => this.currentMonthPrefix() + ':' + rowIndex)
    }.width('100%')
  }

  build() {
    Scroll() {
      Column({ space: VSpace.sm }) {
        Row().width(36).height(4).borderRadius(2).backgroundColor($r('app.color.line'))
          .margin({ top: VSpace.sm, bottom: VSpace.xs })

        Row() {
          Text(this.title)
            .fontSize(VType.section)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink'))
            .layoutWeight(1)
          VIconButton({
            glyph: $r('sys.symbol.xmark'),
            label: '关闭',
            tap: () => this.close()
          })
        }.width('100%').alignItems(VerticalAlign.Center)

        this.quickChips()

        Row() {
          VIconButton({
            glyph: $r('sys.symbol.chevron_left'),
            label: '上个月',
            disabled: this.pickingYearMonth || (this.viewYear <= 1900 && this.viewMonth === 1),
            tap: () => this.shiftMonth(-1)
          })
          Row() {
            VAction({
              mode: 'plain',
              active: this.pickingYearMonth,
              label: this.viewYear + '年' + this.viewMonth + '月' + (this.pickingYearMonth ? ' ▲' : ' ▼'),
              tap: () => { this.pickingYearMonth = !this.pickingYearMonth }
            })
          }.layoutWeight(1).justifyContent(FlexAlign.Center)
          VIconButton({
            glyph: $r('sys.symbol.chevron_right'),
            label: '下个月',
            disabled: this.pickingYearMonth || !this.canStepNextMonth(),
            tap: () => this.shiftMonth(1)
          })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.pickingYearMonth) {
          this.yearMonthPanel()
        } else {
          this.monthGrid()
        }
      }
      .width('100%')
      .padding({ left: VSpace.lg, right: VSpace.lg, bottom: VSpace.xl })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(VScroll.edge, VScroll.nested)
  }
}
