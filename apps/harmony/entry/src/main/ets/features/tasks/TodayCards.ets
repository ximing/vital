import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, num, rows, str } from '../../core/Json'
import { AiNotice } from '../AiNotice'
import { canUndoThread, threadNotice } from './Briefing'
import { localStamp, todayIn } from './Model'

@Component
export struct EnergyPad {
  @Prop @Watch('load') revision: number
  @Prop zone: string
  changed: (dirty: boolean, saving: boolean) => void = () => {}
  @State private logs: Obj[] = []
  @State private mood: string = ''
  @State private note: string = ''
  @State private details: boolean = false
  @State private busy: boolean = false
  @State private error: string = ''
  private generation: number = 0
  private closed: boolean = false

  aboutToAppear(): void {
    this.closed = false
    this.load()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.generation++
  }

  private report(): void {
    this.changed(Boolean(this.mood || this.note.trim()), this.busy)
  }

  private async load(): Promise<void> {
    const seq = ++this.generation
    const day = todayIn(this.zone)
    try {
      const result = await api.get('/energy-logs?date=' + day)
      if (seq !== this.generation || this.closed) return
      this.logs = rows(result).sort((a: Obj, b: Obj) => str(b, 'loggedAt').localeCompare(str(a, 'loggedAt')))
      this.error = ''
    } catch (err) {
      if (seq === this.generation && !this.closed) this.error = (err as Error).message
    }
  }

  private async save(level: number): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.report()
    try {
      await api.post('/energy-logs', { energy: level, mood: this.mood || null, note: this.note.trim() || null })
      if (this.closed) return
      this.note = ''
      this.mood = ''
      this.details = false
      await this.load()
    } catch (err) {
      if (!this.closed) this.error = (err as Error).message
    } finally {
      if (!this.closed) {
        this.busy = false
        this.report()
      }
    }
  }

  private summary(row: Obj): string {
    return [localStamp(str(row, 'loggedAt'), this.zone).slice(11), '精力 ' + num(row, 'energy'),
      str(row, 'mood'), str(row, 'note')].filter((part: string) => part.length > 0).join(' · ')
  }

  build() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
        Row({ space: VSpace.xs }) {
          SymbolGlyph($r('sys.symbol.bolt')).fontSize(VType.label).fontColor([$r('app.color.deep')])
          Text('精力').fontSize(VType.label).fontColor($r('app.color.ink')).fontWeight(FontWeight.Medium)
        }
        Row() {
          ForEach([1, 2, 3, 4, 5], (level: number) => {
            Button({ type: ButtonType.Normal }) {
              Text(String(level)).fontSize(VType.label).fontWeight(FontWeight.Medium)
                .width(VSize.action).height(VSize.action).textAlign(TextAlign.Center).borderRadius(VRadius.control)
                .backgroundColor(this.logs.length && num(this.logs[0], 'energy') === level ?
                  $r('app.color.accentSoft') : $r('app.color.surface'))
                .fontColor(this.logs.length && num(this.logs[0], 'energy') === level ?
                  $r('app.color.deep') : $r('app.color.muted'))
            }.width(VSize.denseHit).height(VSize.hit).padding(0).backgroundColor(Color.Transparent)
              .accessibilityText('记录精力 ' + level).onClick(() => this.save(level))
          })
        }
      }.width('100%')
      Row({ space: VSpace.sm }) {
        Text(this.busy ? '正在记录…' : this.logs.length ? this.summary(this.logs[0]) : '点按数字记录当前精力')
          .fontSize(VType.caption).fontColor($r('app.color.subtle')).layoutWeight(1).maxLines(this.details ? 12 : 2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        VAction({ mode: 'plain', label: this.details ? '收起' : this.mood || this.note.trim() ? '继续填写' : '补充心情',
          tap: () => this.details = !this.details })
      }.width('100%')
      if (this.details) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) } }) {
          ForEach(['平静', '疲惫', '专注', '焦虑', '开心'], (word: string) => {
            VAction({ mode: 'choice', label: word, active: word === this.mood, tap: () => {
              this.mood = word === this.mood ? '' : word
              this.report()
            } })
          })
        }
        TextInput({ text: this.note, placeholder: '写下感受后，点上方数字保存' }).maxLength(200).height(VSize.field)
          .fontSize(VType.body).fontColor($r('app.color.ink')).backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
          .onChange((s: string) => { this.note = s; this.report() })
        ForEach(this.logs.slice(1), (item: Obj) => {
          Text(this.summary(item)).fontSize(VType.label).fontColor($r('app.color.muted'))
        })
      }
      if (this.error) {
        Text(this.error + ' · 刷新记录').fontSize(VType.label).fontColor($r('app.color.danger'))
          .constraintSize({ minHeight: VSize.hit }).onClick(() => this.load())
      }
    }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy)
  }
}

@Component
export struct ThreadCard {
  @Prop thread: Obj
  @Prop cardWidth: number
  act: (item: Obj, command: string) => void = () => {}

  private undo(): void {
    this.getUIContext().showAlertDialog({
      title: '撤销助手创建的线程？',
      message: '将移除「' + str(this.thread, 'name') + '」，已关联的任务和资料会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '撤销创建', action: () => this.act(this.thread, 'undo') }
    })
  }

  @Builder
  actions() {
    Menu() {
      MenuItem({ content: '查看详情' }).onClick(() => this.act(this.thread, 'open'))
      if (str(this.thread, 'status') === 'closed') {
        MenuItem({ content: '重开线程' }).onClick(() => this.act(this.thread, 'reopen'))
      } else {
        MenuItem({ content: '关闭线程' }).onClick(() => this.act(this.thread, 'close'))
      }
      MenuItem({ content: '刷新建议' }).onClick(() => this.act(this.thread, 'refresh'))
      if (canUndoThread(this.thread)) {
        MenuItem({ content: '撤销创建' }).contentFontColor($r('app.color.danger')).onClick(() => this.undo())
      }
    }
  }

  build() {
    Column({ space: VSpace.sm }) {
      Row({ space: VSpace.xs }) {
        Text(str(this.thread, 'name')).fontSize(VType.body).layoutWeight(1).maxLines(2).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink')).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (str(this.thread, 'ruleSignal')) {
          Text(str(this.thread, 'ruleSignal') === 'alert' ? '需关注' : str(this.thread, 'ruleSignal') === 'up' ? '推进中' : '平稳')
            .fontSize(VType.caption).fontColor(str(this.thread, 'ruleSignal') === 'alert' ?
              $r('app.color.danger') : $r('app.color.accent'))
        }
      }.width('100%')
      if (threadNotice(this.thread)) {
        AiNotice({ label: threadNotice(this.thread) })
      }
      if (str(this.thread, 'agentHeadline')) {
        Text(str(this.thread, 'agentHeadline')).fontSize(VType.label).maxLines(3)
          .fontColor($r('app.color.ink')).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (str(this.thread, 'ruleNextStep')) {
        Text('下一步 · ' + str(this.thread, 'ruleNextStep')).fontSize(VType.label).maxLines(3)
          .fontColor($r('app.color.muted')).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Text(num(this.thread, 'openTaskCount') + ' 项待办  ·  ' + num(this.thread, 'materialCount') + ' 条资料' +
        (str(this.thread, 'agentState') === 'pending' ? '  ·  更新中' : ''))
        .fontSize(VType.control).fontColor($r('app.color.muted'))
      if (str(this.thread, 'agentState') === 'failed') {
        VAction({ label: '重试更新', tap: () => this.act(this.thread, 'refresh') })
      }
    }.width(this.cardWidth).constraintSize({ minHeight: 88 }).padding(VSpace.md).alignItems(HorizontalAlign.Start)
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
      .onClick(() => this.act(this.thread, 'open')).bindContextMenu(this.actions, ResponseType.LongPress)
  }
}
