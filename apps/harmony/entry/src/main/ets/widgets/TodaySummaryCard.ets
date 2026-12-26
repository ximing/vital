interface SummaryTask {
  id: string
  title: string
  time: string
  priority: number
  done: boolean
  overdue: boolean
  inProgress: boolean
  isAllDay: boolean
}

const summaryStorage = new LocalStorage()

@Entry(summaryStorage)
@Component
struct TodaySummaryCard {
  @LocalStorageProp('dimension') dimension: string = '2*2'
  @LocalStorageProp('signedIn') signedIn: boolean = false
  @LocalStorageProp('dateShort') dateShort: string = ''
  @LocalStorageProp('weekdayLabel') weekdayLabel: string = ''
  @LocalStorageProp('todoCount') todoCount: number = 0
  @LocalStorageProp('doneCount') doneCount: number = 0
  @LocalStorageProp('totalCount') totalCount: number = 0
  @LocalStorageProp('progressPercent') progressPercent: number = 0
  @LocalStorageProp('habitDone') habitDone: number = 0
  @LocalStorageProp('habitTotal') habitTotal: number = 0
  @LocalStorageProp('tasks') tasks: SummaryTask[] = []

  private isWide(): boolean {
    return this.dimension === '2*4' || this.dimension === '4*4'
  }

  private nextTask(): SummaryTask | null {
    return this.tasks.length > 0 ? this.tasks[0] : null
  }

  private priorityRingColor(priority: number): Resource {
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

  private toggleNext(taskId: string): void {
    postCardAction(this, {
      action: 'message',
      params: { action: 'toggleTask', taskId: taskId }
    })
  }

  @Builder
  progressRing(size: number) {
    Stack() {
      Progress({ value: this.signedIn ? this.progressPercent : 0, total: 100, type: ProgressType.Ring })
        .width(size)
        .height(size)
        .color($r('app.color.accent'))
        .backgroundColor($r('app.color.accentSoft'))
        .style({ strokeWidth: 5.5, enableSmoothEffect: true })

      Column({ space: 1 }) {
        Text(this.signedIn ? (this.totalCount > 0 ? this.doneCount + '/' + this.totalCount : '✓') : 'V')
          .fontSize(size >= 60 ? 14 : 12.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink'))
        if (size >= 60 && this.signedIn && this.totalCount > 0) {
          Text(this.progressPercent + '%')
            .fontSize(10)
            .fontColor($r('app.color.muted'))
        }
      }.alignItems(HorizontalAlign.Center)
    }.width(size).height(size)
  }

  @Builder
  compactView() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        this.progressRing(52)
        Column({ space: 3 }) {
          Text('今天')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink'))
          Text(this.signedIn ? (this.todoCount > 0 ? '待办 ' + this.todoCount + ' 项' : '全部完成') : '未登录')
            .fontSize(12)
            .fontColor($r('app.color.deep'))
            .maxLines(1)
          if (this.signedIn && this.habitTotal > 0) {
            Text('习惯 ' + this.habitDone + '/' + this.habitTotal)
              .fontSize(11)
              .fontColor($r('app.color.muted'))
          } else if (this.dateShort) {
            Text(this.dateShort)
              .fontSize(11)
              .fontColor($r('app.color.muted'))
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }
      .width('100%')
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.openApp('today'))

      Row({ space: 6 }) {
        Text('+ 任务')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.onAccent'))
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .height(30)
          .borderRadius(15)
          .backgroundColor($r('app.color.accent'))
          .onClick(() => this.openApp('quick'))

        Text('+ 收集')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .height(30)
          .borderRadius(15)
          .backgroundColor($r('app.color.accentSoft'))
          .onClick(() => this.openApp('capture'))
      }.width('100%')
    }.width('100%').height('100%').padding(12)
  }

  @Builder
  wideView() {
    Row({ space: 12 }) {
      // Left progress ring & stats
      Column({ space: 6 }) {
        this.progressRing(62)
        Text(this.dateShort || '今天')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink'))
        Text(this.signedIn ?
          (this.habitTotal > 0 ? '习惯 ' + this.habitDone + '/' + this.habitTotal : '剩余 ' + this.todoCount + ' 项') :
          '点击登录')
          .fontSize(11)
          .fontColor($r('app.color.muted'))
          .maxLines(1)
      }
      .width('34%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(14)
      .backgroundColor($r('app.color.secondarySurface'))
      .onClick(() => this.openApp('today'))

      // Right next focus task + quick action bar
      Column({ space: 8 }) {
        Column({ space: 4 }) {
          Row() {
            Text('下一项专注')
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.deep'))
            Blank()
            if (this.signedIn && this.todoCount > 0) {
              Text('共 ' + this.todoCount + ' 项待办')
                .fontSize(10.5)
                .fontColor($r('app.color.muted'))
            }
          }.width('100%')

          if (this.signedIn && this.nextTask()) {
            Row({ space: 8 }) {
              Stack() {
                Stack()
                  .width(18)
                  .height(18)
                  .borderRadius(9)
                  .border({ width: 1.8, color: this.priorityRingColor(this.nextTask()!.priority) })
              }
              .width(24)
              .height(26)
              .onClick(() => this.toggleNext(this.nextTask()!.id))

              Column({ space: 2 }) {
                Text(this.nextTask()!.title)
                  .fontSize(13.5)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.ink'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.nextTask()!.time) {
                  Text(this.nextTask()!.time)
                    .fontSize(11)
                    .fontColor(this.nextTask()!.overdue ? $r('app.color.danger') : $r('app.color.muted'))
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .onClick(() => this.openApp('task', this.nextTask()!.id))
          } else {
            Text(this.signedIn ? '今日待办已全部完成' : '登录 Vital 开始今日计划')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.ink'))
              .margin({ top: 4 })
              .onClick(() => this.openApp('today'))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .borderRadius(12)
        .backgroundColor($r('app.color.secondarySurface'))
        .justifyContent(FlexAlign.Center)

        Row({ space: 6 }) {
          Text('+ 任务')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.onAccent'))
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(28)
            .borderRadius(14)
            .backgroundColor($r('app.color.accent'))
            .onClick(() => this.openApp('quick'))

          Text('+ 收集')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.deep'))
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(28)
            .borderRadius(14)
            .backgroundColor($r('app.color.accentSoft'))
            .onClick(() => this.openApp('capture'))

          Text('复盘')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink'))
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(28)
            .borderRadius(14)
            .backgroundColor($r('app.color.secondarySurface'))
            .onClick(() => this.openApp('reports'))
        }.width('100%')
      }.layoutWeight(1).height('100%')
    }.width('100%').height('100%').padding(12)
  }

  build() {
    Column() {
      if (this.isWide()) {
        this.wideView()
      } else {
        this.compactView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }
}
