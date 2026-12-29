import { VType, VSpace, VRadius, VSize, VShadow } from '../../design/Tokens'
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
      const mood: string | null = this.mood || null
      const note: string | null = this.note.trim() || null
      const created = await api.post('/energy-logs', { energy: level, mood: mood, note: note })
      if (this.closed) return
      let entry: Obj = created
      if (!str(created, 'id')) {
        const local: Obj = {}
        local['id'] = 'local-' + Date.now()
        local['energy'] = level
        local['mood'] = mood
        local['note'] = note
        local['loggedAt'] = new Date().toISOString()
        entry = local
      }
      this.logs = [entry].concat(this.logs.filter((item: Obj) => str(item, 'id') !== str(entry, 'id')))
      this.note = ''
      this.mood = ''
      this.details = false
      this.error = ''
    } catch (err) {
      if (!this.closed) this.error = (err as Error).message
    } finally {
      if (!this.closed) {
        this.busy = false
        this.report()
      }
    }
  }

  private latestMeta(): string {
    if (!this.logs.length) return ''
    const row = this.logs[0]
    return [localStamp(str(row, 'loggedAt'), this.zone).slice(11), str(row, 'mood'), str(row, 'note')]
      .filter((part: string) => part.length > 0).join(' · ')
  }

  private summary(row: Obj): string {
    return [localStamp(str(row, 'loggedAt'), this.zone).slice(11), '精力 ' + num(row, 'energy'),
      str(row, 'mood'), str(row, 'note')].filter((part: string) => part.length > 0).join(' · ')
  }

  build() {
    Column({ space: VSpace.xs }) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
        Text('精力').fontSize(VType.control).fontColor($r('app.color.subtle')).margin({ right: 2 })
        Row() {
          ForEach([1, 2, 3, 4, 5], (level: number) => {
            Button({ type: ButtonType.Normal }) {
              Text(String(level)).fontSize(VType.control).fontWeight(FontWeight.Medium)
                .width(VSize.action).height(VSize.action).textAlign(TextAlign.Center).borderRadius(VSize.action / 2)
                .backgroundColor(this.logs.length && num(this.logs[0], 'energy') === level ?
                  $r('app.color.accent') : $r('app.color.surface'))
                .fontColor(this.logs.length && num(this.logs[0], 'energy') === level ?
                  $r('app.color.onAccent') : $r('app.color.ink'))
                .border({ width: this.logs.length && num(this.logs[0], 'energy') === level ? 0 : 0.75,
                  color: $r('app.color.line') })
            }.width(VSize.denseHit - 2).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
              .accessibilityText('记录精力 ' + level).onClick(() => this.save(level))
          }, (level: number) => String(level))
        }
        if (this.latestMeta()) {
          Text(this.latestMeta()).fontSize(VType.caption).fontColor($r('app.color.muted'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 140 })
        }
        VAction({ mode: 'plain', label: this.details ? '收起' : this.mood || this.note.trim() ? '续写' : '心情',
          tap: () => this.details = !this.details })
      }.width('100%')
      if (this.details) {
        Column({ space: VSpace.xs }) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) } }) {
            ForEach(['平静', '疲惫', '专注', '焦虑', '开心'], (word: string) => {
              VAction({ mode: 'choice', label: word, active: word === this.mood, tap: () => {
                this.mood = word === this.mood ? '' : word
                this.report()
              } })
            }, (word: string) => word)
          }
          TextInput({ text: this.note, placeholder: '写下感受后，点上方数字保存' }).maxLength(200).height(VSize.field)
            .fontSize(VType.label).fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
            .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
            .onChange((s: string) => { this.note = s; this.report() })
          ForEach(this.logs.slice(1), (item: Obj) => {
            Text(this.summary(item)).fontSize(VType.caption).fontColor($r('app.color.muted'))
          }, (item: Obj) => str(item, 'id') || str(item, 'loggedAt'))
        }.width('100%').padding(VSpace.sm).backgroundColor($r('app.color.surface'))
          .borderRadius(VRadius.field).border({ width: 0.5, color: $r('app.color.line') })
      }
      if (this.error) {
        Text(this.error + ' · 刷新记录').fontSize(VType.caption).fontColor($r('app.color.danger'))
          .constraintSize({ minHeight: VSize.denseHit }).onClick(() => this.load())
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

  private signalText(): string {
    const s = str(this.thread, 'ruleSignal')
    return s === 'alert' ? '需关注' : s === 'up' ? '推进中' : '平稳'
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

  @Builder
  content() {
    Column({ space: VSpace.sm }) {
      Row({ space: VSpace.sm }) {
        Text(str(this.thread, 'name')).fontSize(VType.body).layoutWeight(1).maxLines(2).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink')).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (str(this.thread, 'ruleSignal')) {
          Text(this.signalText())
            .fontSize(VType.micro).fontWeight(FontWeight.Medium)
            .fontColor(str(this.thread, 'ruleSignal') === 'alert' ? $r('app.color.danger') :
              (str(this.thread, 'ruleSignal') === 'up' ? $r('app.color.deep') : $r('app.color.muted')))
            .backgroundColor(str(this.thread, 'ruleSignal') === 'alert' ? $r('app.color.dangerSoft') :
              (str(this.thread, 'ruleSignal') === 'up' ? $r('app.color.accentSoft') : $r('app.color.field')))
            .padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 }).borderRadius(VRadius.pill)
        }
      }.width('100%').alignItems(VerticalAlign.Top)
      if (threadNotice(this.thread)) {
        AiNotice({ label: threadNotice(this.thread) })
      }
      if (str(this.thread, 'agentHeadline')) {
        Text(str(this.thread, 'agentHeadline')).fontSize(VType.label).lineHeight('20fp').maxLines(3)
          .fontColor($r('app.color.ink')).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (str(this.thread, 'ruleNextStep')) {
        Text('下一步 · ' + str(this.thread, 'ruleNextStep')).fontSize(VType.control).lineHeight('19fp').maxLines(2)
          .fontColor($r('app.color.muted')).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (str(this.thread, 'agentState') === 'pending') {
        Text('更新中…').fontSize(VType.caption).fontColor($r('app.color.deep'))
      } else if (str(this.thread, 'agentState') === 'failed') {
        VAction({ label: '重试更新', tap: () => this.act(this.thread, 'refresh') })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: VSpace.sm })
  }

  build() {
    Column() {
      this.content()
      Row({ space: VSpace.xs }) {
        Text(num(this.thread, 'openTaskCount') + ' 项待办').fontSize(VType.caption).fontColor($r('app.color.subtle'))
        Text('·').fontSize(VType.caption).fontColor($r('app.color.subtle'))
        Text(num(this.thread, 'materialCount') + ' 条资料').fontSize(VType.caption).fontColor($r('app.color.subtle'))
      }.width('100%')
    }.width(this.cardWidth).constraintSize({ minHeight: 96 }).padding(VSpace.md)
      .alignSelf(ItemAlign.Stretch).justifyContent(FlexAlign.SpaceBetween)
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
      .onClick(() => this.act(this.thread, 'open')).bindContextMenu(this.actions, ResponseType.LongPress)
  }
}
