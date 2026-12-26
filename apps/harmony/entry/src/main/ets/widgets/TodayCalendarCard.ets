interface CalendarTask {
  id: string
  title: string
  time: string
  priority: number
  done: boolean
  overdue: boolean
  inProgress: boolean
  isAllDay: boolean
}

interface CalendarCell {
  day: string
  num: string
  inMonth: boolean
  isToday: boolean
  hasTask: boolean
}

const calendarStorage = new LocalStorage()

@Entry(calendarStorage)
@Component
struct TodayCalendarCard {
  @LocalStorageProp('dimension') dimension: string = '2*4'
  @LocalStorageProp('signedIn') signedIn: boolean = false
  @LocalStorageProp('monthLabel') monthLabel: string = ''
  @LocalStorageProp('dayNum') dayNum: string = ''
  @LocalStorageProp('weekdayLabel') weekdayLabel: string = ''
  @LocalStorageProp('dateShort') dateShort: string = ''
  @LocalStorageProp('todoCount') todoCount: number = 0
  @LocalStorageProp('schedule') schedule: CalendarTask[] = []
  @LocalStorageProp('weekdays') weekdays: string[] = ['一', '二', '三', '四', '五', '六', '日']
  @LocalStorageProp('calendarCells') calendarCells: CalendarCell[] = []

  private isCompact(): boolean {
    return this.dimension === '2*2' || this.dimension === '1*2'
  }

  private isLarge(): boolean {
    return this.dimension === '4*4'
  }

  private barColor(priority: number): Resource {
    if (priority === 0) return $r('app.color.danger')
    if (priority === 1) return $r('app.color.amber')
    if (priority === 2) return $r('app.color.blue')
    return $r('app.color.accent')
  }

  private openApp(route: string, id: string = ''): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { route: route, id: id }
    })
  }

  private refresh(): void {
    postCardAction(this, {
      action: 'message',
      params: { action: 'refresh' }
    })
  }

  private weekRows(): CalendarCell[][] {
    const rows: CalendarCell[][] = []
    for (let i = 0; i < this.calendarCells.length; i += 7) {
      rows.push(this.calendarCells.slice(i, i + 7))
    }
    return rows
  }

  @Builder
  scheduleRow(item: CalendarTask, compact: boolean) {
    Row({ space: 6 }) {
      Column()
        .width(3)
        .height(compact ? 14 : 18)
        .borderRadius(1.5)
        .backgroundColor(this.barColor(item.priority))
      if (item.time) {
        Text(item.time)
          .fontSize(compact ? 10.5 : 11)
          .fontWeight(FontWeight.Medium)
          .fontColor(item.overdue ? $r('app.color.danger') : $r('app.color.deep'))
          .maxLines(1)
      }
      Text(item.title)
        .fontSize(compact ? 11.5 : 12.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: compact ? 3 : 4, bottom: compact ? 3 : 4 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => this.openApp('task', item.id))
  }

  @Builder
  compactView() {
    Column({ space: 6 }) {
      Row() {
        Column({ space: 1 }) {
          Text(this.monthLabel || '日程')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.deep'))
          Row({ space: 5 }) {
            Text(this.dayNum || '—')
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.ink'))
            Text(this.weekdayLabel)
              .fontSize(12)
              .fontColor($r('app.color.muted'))
              .margin({ bottom: 4 })
          }.alignItems(VerticalAlign.Bottom)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1).onClick(() => this.openApp('schedule'))

        Stack() {
          Text('+').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.onAccent'))
        }
        .width(26).height(26).borderRadius(13)
        .backgroundColor($r('app.color.accent'))
        .onClick(() => this.openApp('quick'))
      }.width('100%').alignItems(VerticalAlign.Top)

      Divider().strokeWidth(0.5).color($r('app.color.line'))

      if (!this.signedIn) {
        Text('登录查看今日日程')
          .fontSize(12)
          .fontColor($r('app.color.muted'))
          .layoutWeight(1)
          .onClick(() => this.openApp('schedule'))
      } else if (this.schedule.length === 0) {
        Text('今日暂无日程安排')
          .fontSize(12)
          .fontColor($r('app.color.muted'))
          .layoutWeight(1)
          .onClick(() => this.openApp('schedule'))
      } else {
        Column({ space: 2 }) {
          ForEach(this.schedule.slice(0, 2), (item: CalendarTask) => {
            this.scheduleRow(item, true)
          }, (item: CalendarTask) => item.id)
        }.width('100%').layoutWeight(1)
      }
    }.width('100%').height('100%').padding(12)
  }

  @Builder
  wideView() {
    Row({ space: 12 }) {
      // Left date highlight panel (TickTick 2x4 calendar split)
      Column({ space: 4 }) {
        Column().width(22).height(3).borderRadius(1.5).backgroundColor($r('app.color.accent'))
        Text(this.monthLabel || '本月')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
          .margin({ top: 2 })
        Text(this.dayNum || '—')
          .fontSize(34)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink'))
        Text(this.weekdayLabel)
          .fontSize(12)
          .fontColor($r('app.color.muted'))
        Blank()
        Text(this.signedIn ? (this.todoCount > 0 ? '剩余 ' + this.todoCount + ' 项' : '已清空') : '去登录')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
          .backgroundColor($r('app.color.accentSoft'))
          .borderRadius(9)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      }
      .width('34%')
      .height('100%')
      .padding({ left: 10, right: 10, top: 10, bottom: 10 })
      .borderRadius(14)
      .backgroundColor($r('app.color.secondarySurface'))
      .alignItems(HorizontalAlign.Start)
      .onClick(() => this.openApp('schedule'))

      // Right today schedule list
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text('今日日程')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink'))
            .layoutWeight(1)
            .onClick(() => this.openApp('schedule'))
          if (this.signedIn) {
            Stack() {
              Text('↻').fontSize(13).fontColor($r('app.color.muted'))
            }
            .width(24).height(24).borderRadius(12)
            .backgroundColor($r('app.color.secondarySurface'))
            .onClick(() => this.refresh())
          }
          Stack() {
            Text('+').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.onAccent'))
          }
          .width(24).height(24).borderRadius(12)
          .backgroundColor($r('app.color.accent'))
          .onClick(() => this.openApp('quick'))
        }.width('100%').alignItems(VerticalAlign.Center)

        if (!this.signedIn || this.schedule.length === 0) {
          Column() {
            Text(this.signedIn ? '今天没有日程安排' : '登录 Vital 同步日程')
              .fontSize(12.5)
              .fontColor($r('app.color.muted'))
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .onClick(() => this.openApp('schedule'))
        } else {
          Column({ space: 1 }) {
            ForEach(this.schedule.slice(0, 4), (item: CalendarTask) => {
              this.scheduleRow(item, false)
            }, (item: CalendarTask) => item.id)
          }.width('100%').layoutWeight(1).margin({ top: 2 })
        }
      }.layoutWeight(1).height('100%')
    }.width('100%').height('100%').padding(12)
  }

  @Builder
  largeMonthView() {
    Column({ space: 8 }) {
      // Month header
      Row({ space: 6 }) {
        Row({ space: 6 }) {
          Text(this.monthLabel || '日程')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink'))
          if (this.signedIn) {
            Text(this.todoCount > 0 ? '今日 ' + this.todoCount + ' 项' : '今日已清空')
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.deep'))
              .backgroundColor($r('app.color.accentSoft'))
              .borderRadius(9)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          }
        }.layoutWeight(1).onClick(() => this.openApp('schedule'))

        if (this.signedIn) {
          Stack() {
            Text('↻').fontSize(14).fontColor($r('app.color.muted'))
          }
          .width(26).height(26).borderRadius(13)
          .backgroundColor($r('app.color.secondarySurface'))
          .onClick(() => this.refresh())
        }
        Stack() {
          Text('+').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.onAccent'))
        }
        .width(26).height(26).borderRadius(13)
        .backgroundColor($r('app.color.accent'))
        .onClick(() => this.openApp('quick'))
      }.width('100%').alignItems(VerticalAlign.Center)

      // Weekday header row
      Row() {
        ForEach(this.weekdays, (label: string) => {
          Text(label)
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.subtle'))
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
        }, (label: string) => label)
      }.width('100%')

      // Month grid
      Column({ space: 2 }) {
        ForEach(this.weekRows(), (week: CalendarCell[], rIdx: number) => {
          Row() {
            ForEach(week, (cell: CalendarCell) => {
              Column({ space: 1.5 }) {
                Stack() {
                  Text(cell.num)
                    .fontSize(11.5)
                    .fontWeight(cell.isToday ? FontWeight.Bold : FontWeight.Medium)
                    .fontColor(cell.isToday ? $r('app.color.onAccent') :
                      (cell.inMonth ? $r('app.color.ink') : $r('app.color.subtle')))
                }
                .width(22)
                .height(22)
                .borderRadius(11)
                .backgroundColor(cell.isToday ? $r('app.color.accent') : Color.Transparent)

                Column()
                  .width(4)
                  .height(4)
                  .borderRadius(2)
                  .backgroundColor(cell.hasTask ?
                    (cell.isToday ? $r('app.color.deep') : $r('app.color.accent')) : Color.Transparent)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
            }, (cell: CalendarCell) => cell.day)
          }.width('100%')
        }, (_week: CalendarCell[], idx: number) => 'w' + idx)
      }.width('100%').onClick(() => this.openApp('schedule'))

      Divider().strokeWidth(0.5).color($r('app.color.line'))

      // Bottom today agenda strip
      Column({ space: 2 }) {
        Row() {
          Text((this.dateShort || '今天') + ' ' + this.weekdayLabel)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.muted'))
          Blank()
          Text('查看日程 ›')
            .fontSize(11)
            .fontColor($r('app.color.deep'))
        }.width('100%').onClick(() => this.openApp('schedule'))

        if (!this.signedIn || this.schedule.length === 0) {
          Text(this.signedIn ? '今天没有日程安排' : '登录 Vital 同步日程')
            .fontSize(12)
            .fontColor($r('app.color.muted'))
            .margin({ top: 6 })
            .onClick(() => this.openApp('schedule'))
        } else {
          ForEach(this.schedule.slice(0, 3), (item: CalendarTask) => {
            this.scheduleRow(item, false)
          }, (item: CalendarTask) => item.id)
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').padding(14)
  }

  build() {
    Column() {
      if (this.isCompact()) {
        this.compactView()
      } else if (this.isLarge()) {
        this.largeMonthView()
      } else {
        this.wideView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }
}
