interface CardTask {
  id: string
  title: string
  time: string
  priority: number
  done: boolean
  overdue: boolean
  inProgress: boolean
  isAllDay: boolean
}

const storage = new LocalStorage()

@Entry(storage)
@Component
struct TodayListCard {
  @LocalStorageProp('dimension') dimension: string = '2*4'
  @LocalStorageProp('signedIn') signedIn: boolean = false
  @LocalStorageProp('dateShort') dateShort: string = ''
  @LocalStorageProp('weekdayLabel') weekdayLabel: string = ''
  @LocalStorageProp('todoCount') todoCount: number = 0
  @LocalStorageProp('doneCount') doneCount: number = 0
  @LocalStorageProp('totalCount') totalCount: number = 0
  @LocalStorageProp('progressPercent') progressPercent: number = 0
  @LocalStorageProp('tasks') tasks: CardTask[] = []

  private isCompact(): boolean {
    return this.dimension === '2*2' || this.dimension === '1*2'
  }

  private isLarge(): boolean {
    return this.dimension === '4*4'
  }

  private maxRows(): number {
    if (this.isCompact()) return 3
    if (this.isLarge()) return 7
    return 4
  }

  private visibleTasks(): CardTask[] {
    return this.tasks.slice(0, this.maxRows())
  }

  private priorityRingColor(priority: number): Resource {
    if (priority === 0) return $r('app.color.danger')
    if (priority === 1) return $r('app.color.amber')
    if (priority === 2) return $r('app.color.blue')
    return $r('app.color.subtle')
  }

  private priorityFillColor(priority: number): Resource {
    if (priority === 0) return $r('app.color.dangerSoft')
    if (priority === 1) return $r('app.color.amberSoft')
    if (priority === 2) return $r('app.color.blueSoft')
    return $r('app.color.surface')
  }

  private openApp(route: string, id: string = ''): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { route: route, id: id }
    })
  }

  private sendEvent(action: string, taskId: string = ''): void {
    postCardAction(this, {
      action: 'message',
      params: { action: action, taskId: taskId }
    })
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Row({ space: 6 }) {
        Column().width(3.5).height(15).borderRadius(2).backgroundColor($r('app.color.accent'))
        Text('今天')
          .fontSize(this.isCompact() ? 15 : 16)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink'))
        if (!this.isCompact() && this.dateShort) {
          Text(this.dateShort + (this.weekdayLabel ? ' ' + this.weekdayLabel : ''))
            .fontSize(12)
            .fontColor($r('app.color.muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.signedIn && this.todoCount > 0) {
          Text(String(this.todoCount))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.deep'))
            .backgroundColor($r('app.color.accentSoft'))
            .borderRadius(9)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }.layoutWeight(1).alignItems(VerticalAlign.Center).onClick(() => this.openApp('today'))

      if (!this.isCompact() && this.signedIn) {
        Stack() {
          Text('↻').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        }
        .width(26).height(26).borderRadius(13)
        .backgroundColor($r('app.color.secondarySurface'))
        .onClick(() => this.sendEvent('refresh'))
      }

      Stack() {
        Text('+').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.onAccent'))
      }
      .width(26).height(26).borderRadius(13)
      .backgroundColor($r('app.color.accent'))
      .onClick(() => this.openApp('quick'))
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  taskRow(item: CardTask, index: number) {
    Column() {
      if (index > 0) {
        Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: 26 })
      }
      Row({ space: 8 }) {
        // TickTick-style interactive priority ring checkbox
        Stack() {
          Stack()
            .width(17)
            .height(17)
            .borderRadius(9)
            .backgroundColor(this.priorityFillColor(item.priority))
            .border({ width: 1.6, color: this.priorityRingColor(item.priority) })
        }
        .width(24)
        .height(26)
        .alignContent(Alignment.Center)
        .onClick(() => this.sendEvent('toggleTask', item.id))

        Text(item.title)
          .fontSize(this.isCompact() ? 12.5 : 13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.isLarge() && item.inProgress) {
          Text('进行中')
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.blue'))
            .backgroundColor($r('app.color.blueSoft'))
            .borderRadius(4)
            .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
        }

        if (!this.isCompact() && item.time) {
          Text(item.time)
            .fontSize(11)
            .fontWeight(item.overdue ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(item.overdue ? $r('app.color.danger') : $r('app.color.muted'))
            .maxLines(1)
        }
      }
      .width('100%')
      .height(this.isCompact() ? 29 : (this.isLarge() ? 33 : 27))
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.openApp('task', item.id))
    }.width('100%')
  }

  @Builder
  emptyBody() {
    Column({ space: 6 }) {
      Stack() {
        Text(this.signedIn ? '✓' : 'V')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.deep'))
      }
      .width(34).height(34).borderRadius(17)
      .backgroundColor($r('app.color.accentSoft'))

      Text(this.signedIn ? '今日待办已清空' : '登录 Vital 同步今日待办')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink'))
      if (this.signedIn && this.doneCount > 0) {
        Text('已完成 ' + this.doneCount + ' 项')
          .fontSize(11)
          .fontColor($r('app.color.muted'))
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => this.openApp('today'))
  }

  @Builder
  quickNavTab(label: string, route: string) {
    Text(label)
      .fontSize(11.5)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.muted'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .padding({ top: 5, bottom: 5 })
      .borderRadius(8)
      .backgroundColor($r('app.color.secondarySurface'))
      .onClick(() => this.openApp(route))
  }

  build() {
    Column({ space: this.isCompact() ? 6 : 8 }) {
      this.header()

      if (this.isLarge() && this.signedIn && this.totalCount > 0) {
        Row({ space: 8 }) {
          Progress({ value: this.progressPercent, total: 100, type: ProgressType.Linear })
            .color($r('app.color.accent'))
            .backgroundColor($r('app.color.accentSoft'))
            .style({ strokeWidth: 4, enableSmoothEffect: true })
            .layoutWeight(1)
          Text('已完成 ' + this.doneCount + '/' + this.totalCount)
            .fontSize(11)
            .fontColor($r('app.color.muted'))
        }.width('100%').alignItems(VerticalAlign.Center)
      }

      if (!this.signedIn || this.visibleTasks().length === 0) {
        this.emptyBody()
      } else {
        Column() {
          ForEach(this.visibleTasks(), (item: CardTask, index: number) => {
            this.taskRow(item, index)
          }, (item: CardTask) => item.id)
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (!this.isLarge() && this.todoCount > this.maxRows()) {
          Row() {
            Blank()
            Text('还有 ' + (this.todoCount - this.maxRows()) + ' 项 ›')
              .fontSize(11)
              .fontColor($r('app.color.deep'))
          }.width('100%').onClick(() => this.openApp('today'))
        }
      }

      if (this.isLarge()) {
        Row({ space: 6 }) {
          this.quickNavTab('今天', 'today')
          this.quickNavTab('待办', 'todos')
          this.quickNavTab('日程', 'schedule')
          this.quickNavTab('收集', 'capture')
        }.width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding(this.isCompact() ? 12 : 14)
    .backgroundColor($r('app.color.surface'))
  }
}
