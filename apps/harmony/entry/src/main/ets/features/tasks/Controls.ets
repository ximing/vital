import { VType, VSpace, VSize, VRadius } from '../../design/Tokens'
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

  private isOverdue(): boolean {
    return !this.done() && overdue(this.task, this.zone)
  }

  private notePreview(): string {
    const raw = str(this.task, 'notes')
    if (!raw) return ''
    return raw.replace(/^\s*[-*]\s+/gm, '').replace(/^\s*#{1,6}\s*/gm, '')
      .replace(/\*\*/g, '').replace(/\s+/g, ' ').trim()
  }

  private dueLabel(): string {
    const due = localStamp(str(this.task, 'dueAt') || str(this.task, 'startAt'), this.zone)
    if (!due) return ''
    const today = todayIn(this.zone)
    const date = due.slice(0, 10) === today ? '今天' : due.slice(5, 10).replace('-', '/')
    const time = flag(this.task, 'isAllDay') ? '' : due.slice(11)
    if (this.inToday && date === '今天') return time || '今天'
    return (this.isOverdue() ? '逾期 ' : '') + date + (time ? ' ' + time : '')
  }

  private dueTone(): Resource {
    if (this.isOverdue()) return $r('app.color.danger')
    const due = localStamp(str(this.task, 'dueAt') || str(this.task, 'startAt'), this.zone)
    if (due && due.slice(0, 10) === todayIn(this.zone)) {
      return flag(this.task, 'isAllDay') ? $r('app.color.blue') : $r('app.color.amber')
    }
    return $r('app.color.subtle')
  }

  private secondaryMeta(): string {
    const items: string[] = []
    if (str(this.task, 'calendarKey')) items.push('来自' + calendarSource(this.task))
    if (str(this.task, 'recurrence') || str(this.task, 'recurrenceKind')) items.push('重复')
    if (num(this.task, 'estimateMinutes')) items.push(num(this.task, 'estimateMinutes') + ' 分钟')
    const list = this.lists.find((row: Obj) => str(row, 'id') === str(this.task, 'listId'))
    if (list && str(list, 'kind') === 'user') items.push(str(list, 'name'))
    return items.join(' · ')
  }

  private tagLabels(): string[] {
    const ids = this.task['tagIds'] as string[]
    if (!Array.isArray(ids) || !ids.length) return []
    const out: string[] = []
    for (const tag of this.tags) {
      if (ids.includes(str(tag, 'id'))) out.push('#' + str(tag, 'name'))
    }
    return out
  }

  private hasMeta(): boolean {
    return Boolean(this.dueLabel() || str(this.task, 'status') === 'doing' || str(this.task, 'status') === 'canceled' ||
      this.secondaryMeta() || this.tagLabels().length)
  }

  private ringTint(): Resource {
    if (this.isOverdue()) return $r('app.color.danger')
    const priority = num(this.task, 'priority', 3)
    if (priority === 0) return $r('app.color.danger')
    if (priority === 1) return $r('app.color.amber')
    return priority === 2 ? $r('app.color.blue') : $r('app.color.subtle')
  }

  build() {
    Column() {
      Row() {
        if (this.selected) {
          Row().width(3).backgroundColor($r('app.color.accent')).alignSelf(ItemAlign.Stretch)
        }
        Button({ type: ButtonType.Normal }) {
          Stack() {
            if (this.done()) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(12).fontWeight(FontWeight.Bold)
                .fontColor([$r('app.color.onAccent')])
            }
          }.width(22).height(22).borderRadius(11)
            .backgroundColor(this.done() ? $r('app.color.accent') : Color.Transparent)
            .border({ width: this.done() ? 0 : 1.75, color: this.ringTint() })
        }.height(VSize.hit).width(VSize.hit).padding(0).backgroundColor(Color.Transparent)
          .margin({ left: this.selected ? 1 : 4, top: 4 })
          .accessibilityText((this.done() ? '撤销完成 ' : '完成 ') + str(this.task, 'title'))
          .enabled(str(this.task, 'status') !== 'canceled').onClick(() => this.check(this.task))

        Column({ space: 3 }) {
          Row({ space: 5 }) {
            if (flag(this.task, 'pinned')) {
              SymbolGlyph($r('sys.symbol.pin_fill')).fontSize(12).fontColor([$r('app.color.accent')]).margin({ top: 5 })
            }
            if (!this.done() && num(this.task, 'priority', 3) < 3) {
              SymbolGlyph($r('sys.symbol.flag_fill')).fontSize(12).fontColor([this.ringTint()]).margin({ top: 5 })
            }
            Text(str(this.task, 'title')).fontSize(VType.body).lineHeight('22fp')
              .fontWeight(this.done() ? FontWeight.Regular : FontWeight.Medium)
              .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor(this.done() ? $r('app.color.subtle') : $r('app.color.ink'))
              .decoration({ type: this.done() ? TextDecorationType.LineThrough : TextDecorationType.None })
          }.width('100%').alignItems(VerticalAlign.Top)

          if (this.notePreview()) {
            Text(this.notePreview()).fontSize(VType.control).lineHeight('18fp')
              .fontColor($r('app.color.subtle')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .opacity(this.done() ? 0.7 : 1)
          }

          if (this.hasMeta()) {
            Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
              space: { main: LengthMetrics.vp(VSpace.sm), cross: LengthMetrics.vp(2) } }) {
              if (str(this.task, 'status') === 'doing') {
                Text('进行中').fontSize(VType.micro).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.blue')).backgroundColor($r('app.color.blueSoft'))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(VRadius.small)
              } else if (str(this.task, 'status') === 'canceled') {
                Text('已放弃').fontSize(VType.micro).fontColor($r('app.color.muted'))
                  .backgroundColor($r('app.color.field'))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(VRadius.small)
              }
              if (this.dueLabel()) {
                Text(this.dueLabel()).fontSize(VType.caption).lineHeight('17fp').fontWeight(FontWeight.Medium)
                  .fontColor(this.dueTone())
              }
              if (this.secondaryMeta()) {
                Text(this.secondaryMeta()).fontSize(VType.caption).lineHeight('17fp')
                  .fontColor($r('app.color.subtle'))
              }
              ForEach(this.tagLabels().slice(0, 2), (label: string) => {
                Text(label).fontSize(VType.caption).lineHeight('17fp').fontColor($r('app.color.deep'))
              }, (label: string) => label)
              if (this.tagLabels().length > 2) {
                Text('+' + (this.tagLabels().length - 2)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
              }
            }.width('100%')
          }
        }.alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center).layoutWeight(1)
          .padding({ top: VSpace.sm + 2, bottom: VSpace.sm + 2, right: this.showMenu && this.shortcut ? VSpace.xs : VSpace.md })
          .constraintSize({ minHeight: 56 }).onClick(() => this.open(str(this.task, 'id')))

        if (this.showMenu && this.shortcut) {
          Button({ type: ButtonType.Normal }) {
            Text('⋯').fontSize(VType.title).fontColor($r('app.color.subtle'))
          }.width(VSize.hit).height(VSize.hit).padding(0).backgroundColor(Color.Transparent)
            .margin({ top: 4 })
            .accessibilityText('任务操作 ' + str(this.task, 'title')).bindMenu(this.quickMenu)
        }
      }.width('100%').alignItems(VerticalAlign.Top)
        .padding({ left: str(this.task, 'parentId') ? VSpace.xl : 0 })
      Divider().strokeWidth(0.5).color($r('app.color.line'))
        .margin({ left: str(this.task, 'parentId') ? 68 : 48 })
    }.width('100%')
      .backgroundColor(this.selected ? $r('app.color.selected') : $r('app.color.surface'))
      .bindContextMenu(this.quickMenu, ResponseType.LongPress)
  }
}
