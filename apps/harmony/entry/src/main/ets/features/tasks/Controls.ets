import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, flag, num, obj, str, ymd } from '../../core/Json'
import { calendarSource, labelTime, localStamp, overdue, PRIORITY, shiftDay, todayIn, versionedPatch } from './Model'

export function markTask(key: string): void {
  if (flag(obj(api.user, 'onboarding'), key)) return
  const input: Obj = {}
  input[key] = true
  api.patch('/auth/onboarding', input).catch(() => {})
}

export async function toggleTask(task: Obj): Promise<Obj> {
  const path = '/tasks/' + str(task, 'id')
  if (str(task, 'status') === 'done') {
    const completionId = str(task, 'completionId')
    if (completionId) return api.post(path + '/uncomplete', { completionId: completionId })
    return api.patch(path, versionedPatch(task, { status: 'todo' }))
  }
  const result = await api.post(path + '/complete', {})
  markTask('completedTask')
  return result
}

@Component
export struct Chip {
  @Prop label: string
  @Prop active: boolean = false
  @Prop danger: boolean = false
  tap: () => void = () => {}

  build() {
    Button(this.label, { type: ButtonType.Capsule })
      .height(44).constraintSize({ minWidth: 44 }).padding({ left: 12, right: 12 }).fontSize(14)
      .fontColor(this.danger ? $r('app.color.danger') : (this.active ? $r('app.color.onAccent') : $r('app.color.ink')))
      .backgroundColor(this.active ? $r('app.color.accent') : $r('app.color.mutedSurface'))
      .onClick(() => this.tap())
  }
}

@Component
export struct DateField {
  @Prop label: string
  @Prop stamp: string
  @Prop dayOnly: boolean
  @Prop fallback: string
  change: (stamp: string) => void = () => {}

  private current(): string {
    return this.stamp || this.fallback + 'T09:00'
  }

  private pickDate(): void {
    const stamp = this.current()
    this.getUIContext().showDatePickerDialog({
      selected: new Date(stamp + ':00'),
      start: new Date(1900, 0, 1),
      end: new Date(2100, 11, 31),
      onDateAccept: (date: Date) => this.change(ymd(date) + stamp.slice(10))
    })
  }

  private pickTime(): void {
    const stamp = this.current()
    this.getUIContext().showTimePickerDialog({
      selected: new Date(stamp + ':00'),
      useMilitaryTime: true,
      onAccept: (time: TimePickerResult) => {
        this.change(stamp.slice(0, 11) + labelTime((time.hour ?? 0) * 60 + (time.minute ?? 0)))
      }
    })
  }

  build() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) } }) {
      Text(this.label).fontSize(14).fontColor($r('app.color.muted')).width(44)
      Chip({ label: this.stamp ? this.stamp.slice(0, 10) : '选日期', tap: () => this.pickDate() })
      if (!this.dayOnly) {
        Chip({ label: this.stamp ? this.stamp.slice(11) : '时间', tap: () => this.pickTime() })
      }
      if (this.stamp) {
        Button('×').padding(0).fontSize(18).fontColor($r('app.color.muted')).backgroundColor(Color.Transparent)
          .width(44).height(44).accessibilityText('清除' + this.label).onClick(() => this.change(''))
      }
    }
  }
}

@Component
export struct TaskLine {
  @Prop task: Obj
  @Prop selected: boolean = false
  @Prop showMenu: boolean = false
  @Prop zone: string
  @Prop tags: Obj[] = []
  @Prop lists: Obj[] = []
  open: (id: string) => void = () => {}
  check: (task: Obj) => void = () => {}
  shortcut?: (task: Obj, action: string, value: string) => void

  private act(action: string, value: string = ''): void {
    if (this.shortcut) this.shortcut(this.task, action, value)
  }

  @Builder
  priorityMenu() {
    Menu() {
      ForEach(PRIORITY, (name: string, i: number) => {
        MenuItem({ content: name }).selected(num(this.task, 'priority', 3) === i)
          .onClick(() => this.act('priority', i.toString()))
      }, (name: string) => name)
    }
  }

  @Builder
  listMenu() {
    Menu() {
      ForEach(this.lists, (list: Obj) => {
        if (str(list, 'kind') !== 'smart' && !flag(list, 'isArchived')) {
          MenuItem({ content: str(list, 'kind') === 'inbox' ? '收集箱' : str(list, 'name') })
            .selected(str(list, 'id') === str(this.task, 'listId')).onClick(() => this.act('list', str(list, 'id')))
        }
      })
    }
  }

  @Builder
  quickMenu() {
    Menu() {
      MenuItem({ content: '查看详情' }).onClick(() => this.open(str(this.task, 'id')))
      if (str(this.task, 'status') !== 'canceled') {
        MenuItem({ content: this.done() ? '撤销完成' : '完成任务' }).onClick(() => this.check(this.task))
      }
      if (this.shortcut) {
        if (!str(this.task, 'parentId')) {
          MenuItem({ content: flag(this.task, 'pinned') ? '取消置顶' : '置顶' }).onClick(() => this.act('pin'))
        }
        if (!str(this.task, 'calendarKey')) {
          MenuItem({ content: '移至今天' }).onClick(() => this.act('date', todayIn(this.zone)))
          MenuItem({ content: '移至明天' }).onClick(() => this.act('date', shiftDay(todayIn(this.zone), 1)))
          if (this.task.dueAt || this.task.startAt) {
            MenuItem({ content: '清除日期' }).onClick(() => this.act('date'))
          }
        }
        MenuItem({ content: '优先级', builder: this.priorityMenu })
        if (!str(this.task, 'parentId') && this.lists.length) {
          MenuItem({ content: '移至清单', builder: this.listMenu })
        }
        MenuItem({ content: '删除任务' }).contentFontColor($r('app.color.danger')).onClick(() => this.act('delete'))
      }
    }
  }

  private done(): boolean {
    return str(this.task, 'status') === 'done'
  }

  private meta(): string {
    const items: string[] = []
    if (flag(this.task, 'pinned')) items.push('置顶')
    if (str(this.task, 'status') === 'doing') items.push('进行中')
    if (str(this.task, 'status') === 'canceled') items.push('已放弃')
    const due = localStamp(str(this.task, 'dueAt') || str(this.task, 'startAt'), this.zone)
    if (due) items.push((overdue(this.task, this.zone) ? '逾期 ' : '') +
      due.slice(5, 10) + (flag(this.task, 'isAllDay') ? '' : ' ' + due.slice(11)))
    if (str(this.task, 'calendarKey')) items.push('来自' + calendarSource(this.task))
    if (str(this.task, 'recurrence') || str(this.task, 'recurrenceKind')) items.push('重复')
    if (num(this.task, 'estimateMinutes')) items.push(num(this.task, 'estimateMinutes') + ' 分钟')
    if (num(this.task, 'priority', 3) < 3) items.push(PRIORITY[num(this.task, 'priority')])
    const list = this.lists.find((row: Obj) => str(row, 'id') === str(this.task, 'listId'))
    if (list && str(list, 'kind') === 'user') items.push(str(list, 'name'))
    const ids = this.task['tagIds'] as string[]
    if (Array.isArray(ids)) {
      for (const tag of this.tags) if (ids.includes(str(tag, 'id'))) items.push('#' + str(tag, 'name'))
    }
    return items.join(' · ')
  }

  private tint(): Resource {
    const priority = num(this.task, 'priority', 3)
    if (priority === 0) return $r('app.color.danger')
    if (priority === 1) return $r('app.color.amber')
    return priority === 2 ? $r('app.color.blue') : $r('app.color.subtle')
  }

  build() {
    Row({ space: 4 }) {
      Stack() {
        Text(this.done() ? '✓' : (str(this.task, 'status') === 'canceled' ? '−' : ''))
          .width(22).height(22).textAlign(TextAlign.Center).fontSize(14)
          .fontColor($r('app.color.onAccent')).borderRadius(11)
          .backgroundColor(this.done() ? $r('app.color.accent') : $r('app.color.surface'))
          .border({ width: 1.5, color: this.done() ? $r('app.color.accent') : this.tint() })
      }.height(48).width(44).accessibilityText((this.done() ? '撤销完成 ' : '完成 ') + str(this.task, 'title'))
        .enabled(str(this.task, 'status') !== 'canceled').onClick(() => this.check(this.task))
      Column({ space: 5 }) {
        Text(str(this.task, 'title')).fontSize(16).lineHeight('23fp').maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.done() ? $r('app.color.muted') : $r('app.color.ink'))
          .decoration({ type: this.done() ? TextDecorationType.LineThrough : TextDecorationType.None })
        if (this.meta()) {
          Text(this.meta()).fontSize(13).lineHeight('19fp')
            .fontColor(overdue(this.task, this.zone) ? $r('app.color.danger') : $r('app.color.muted'))
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding({ top: 12, bottom: 12, right: 8 })
        .onClick(() => this.open(str(this.task, 'id')))
      if (this.showMenu && this.shortcut) {
        Button('···', { type: ButtonType.Circle }).width(44).height(44)
          .fontSize(18).backgroundColor(Color.Transparent).fontColor($r('app.color.muted'))
          .accessibilityText('任务操作 ' + str(this.task, 'title')).bindMenu(this.quickMenu)
      }
    }.width('100%').padding({ left: str(this.task, 'parentId') ? 24 : 4 })
      .backgroundColor(this.selected ? $r('app.color.accentSoft') : $r('app.color.surface')).borderRadius(16)
      .bindContextMenu(this.quickMenu, ResponseType.LongPress)
  }
}
