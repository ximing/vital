import { VType, VSpace, VSize } from '../../design/Tokens'
import { VAction, VIconButton } from '../../design/Controls'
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
    Row({ space: VSpace.xs }) {
      Text(this.label).fontSize(VType.label).fontColor($r('app.color.muted'))
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
        VAction({ mode: this.stamp ? 'soft' : 'plain', label: this.stamp ? this.stamp.slice(0, 10) : '选日期',
          tap: () => this.pickDate() })
        if (!this.dayOnly) {
          VAction({ mode: this.stamp ? 'soft' : 'plain', label: this.stamp ? this.stamp.slice(11) : '时间',
            tap: () => this.pickTime() })
        }
        if (this.stamp) {
          VIconButton({ glyph: $r('sys.symbol.xmark'), label: '清除' + this.label, tap: () => this.change('') })
        }
      }.layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: VSize.hit })
  }
}

@Component
export struct TaskLine {
  @Prop task: Obj
  @Prop selected: boolean = false
  @Prop inToday: boolean = false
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
    if (due) {
      const date = due.slice(0, 10) === todayIn(this.zone) ? '今天' : due.slice(5, 10).replace('-', '/')
      items.push((overdue(this.task, this.zone) ? '逾期 ' : '') +
        (this.inToday && date === '今天' ? '' : date + ' ') + (flag(this.task, 'isAllDay') ? '全天' : due.slice(11)))
    }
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
    Row() {
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph(this.done() ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(VSize.icon).fontColor([this.done() ? $r('app.color.accent') : this.tint()])
      }.height(VSize.hit).width(VSize.hit).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText((this.done() ? '撤销完成 ' : '完成 ') + str(this.task, 'title'))
        .enabled(str(this.task, 'status') !== 'canceled').onClick(() => this.check(this.task))
      Column({ space: 2 }) {
        Text(str(this.task, 'title')).fontSize(VType.body).lineHeight('21fp')
          .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.done() ? $r('app.color.subtle') : $r('app.color.ink'))
          .decoration({ type: this.done() ? TextDecorationType.LineThrough : TextDecorationType.None })
        if (this.meta()) {
          Text(this.meta()).fontSize(VType.caption).lineHeight('17fp')
            .fontColor(overdue(this.task, this.zone) ? $r('app.color.danger') : $r('app.color.subtle'))
        }
      }.alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center).layoutWeight(1)
        .padding({ top: VSpace.sm, bottom: VSpace.sm, right: VSpace.sm })
        .constraintSize({ minHeight: 56 }).onClick(() => this.open(str(this.task, 'id')))
      if (this.showMenu && this.shortcut) {
        Button({ type: ButtonType.Normal }) {
          Text('⋯').fontSize(VType.title).fontColor($r('app.color.subtle'))
        }.width(VSize.hit).height(VSize.hit).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText('任务操作 ' + str(this.task, 'title')).bindMenu(this.quickMenu)
      }
    }.width('100%').padding({ left: str(this.task, 'parentId') ? VSpace.xxl : 0 })
      .backgroundColor(this.selected ? $r('app.color.selected') : $r('app.color.surface'))
      .border({ width: { bottom: 0.5 }, color: $r('app.color.line') })
      .bindContextMenu(this.quickMenu, ResponseType.LongPress)
  }
}
