import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { api } from '../../core/Api'
import { Obj, rows, flag, str, num } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Segment, ProposalText, Caption, Heading, SectionTitle, Feedback, RequestState, strings, stamp, confirmChange } from './Controls'
import { RhythmProfile, executionNotice, memoryGenerated, proposalBody, proposalNotice, toggleScope } from './Models'
import { AiNotice } from '../AiNotice'

import { KINDS, SCOPES, LABELS } from './Copy'

function labelOf(key: string): string {
  return LABELS[key] || key
}

function memoryInfo(item: Obj): string {
  const scope = strings(item, 'scope').map((v: string) => SCOPES[v] || v).join('、')
  const source = item['manual'] === true ? '手动' :
    memoryGenerated(item) ? '提炼自 ' + num(item, 'sourceCount') + ' 条活动' : '来源未记录'
  return source + '  ·  ' + scope
}

@Component
export struct AssistantPanel {
  @Prop paneWidth: number
  @Prop entityId: string
  @Prop @Watch('load') revision: number
  @Prop @Watch('load') memory: boolean
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State items: Obj[] = []
  @State executions: Obj[] = []
  @State schedule: Obj[] = []
  @State area: string = '提议'
  @State editing: boolean = false
  @State keyId: string = ''
  @State kind: string = ''
  @State scopes: string[] = []
  @State content: string = ''
  @State private generatedOriginal: string = ''
  @State refreshing: boolean = false
  private scroll: Scroller = new Scroller()

  private original: string = ''

  private draftState(): string {
    return JSON.stringify([this.content, this.kind, this.scopes.join(',')])
  }

  aboutToAppear(): void {
    if (!this.memory && this.entityId === 'runs') this.area = '执行记录'
    if (this.memory) {
      guard.set('memory', this.entityId, () =>
        allowLeave(this.getUIContext(), this.editing && this.original !== this.draftState(), this.phase.saving))
    }
    this.load()
  }

  aboutToDisappear(): void {
    if (this.memory) guard.clear('memory', this.entityId)
  }

  private load(): void {
    const area = this.area
    const path = this.memory ? '/agent/memory' : area === '提议' ? '/agent/actions?days=7' :
      area === '执行记录' ? '/agent/executions?days=7' : '/agent/schedule'
    this.phase.load(() => Promise.all([api.get(path)]), (result: Obj[]) => {
      if (this.memory) {
        const order = Object.keys(KINDS)
        this.items = rows(result[0]).sort((a: Obj, b: Obj) =>
          order.indexOf(str(a, 'kind')) - order.indexOf(str(b, 'kind')) ||
          str(b, 'updatedAt').localeCompare(str(a, 'updatedAt')))
      } else if (area === '提议') {
        this.items = rows(result[0]).sort((a: Obj, b: Obj) =>
          Number(str(b, 'feedback') === 'pending') - Number(str(a, 'feedback') === 'pending'))
      } else if (area === '执行记录') {
        this.executions = rows(result[0])
      } else {
        this.schedule = rows(result[0])
      }
    }).finally(() => { this.refreshing = false })
  }

  private memories(profile: boolean): Obj[] {
    return this.items.filter((item: Obj) => strings(item, 'scope').includes('profile') === profile)
  }

  private remove(item: Obj, profile: boolean): void {
    const subject = profile ? '这条节奏画像' : '这条记忆'
    confirmChange(this.getUIContext(), '确定删除' + subject + '？', '删除', () => {
      this.phase.save(async () => { await api.del('/agent/memory/' + str(item, 'id')) }, '已删除')
    })
  }

  private edit(item: Obj): void {
    this.phase.clear()
    this.keyId = str(item, 'id')
    this.kind = str(item, 'kind', 'preference')
    this.scopes = strings(item, 'scope').length ? strings(item, 'scope') : ['all']
    this.content = str(item, 'content')
    this.generatedOriginal = memoryGenerated(item) ? this.content : ''
    this.original = this.draftState()
    this.editing = true
    this.scroll.scrollEdge(Edge.Top)
  }

  private save(): void {
    this.phase.save(async () => {
      if (!this.content.trim()) throw new Error('请输入记忆内容')
      const data: Obj = { kind: this.kind, scope: this.scopes, content: this.content.trim() }
      if (this.keyId) await api.patch('/agent/memory/' + this.keyId, data)
      else await api.post('/agent/memory', data)
      this.editing = false
    })
  }

  private run(capability: string): void {
    this.phase.save(async () => {
      const res = await api.post(capability === 'outcome.cluster' ? '/agent/cluster' : '/agent/memory/distill')
      if (str(res, 'status') !== 'queued') throw new Error('任务未排队，请检查 AI 模型配置')
    }, '已加入队列，可在执行记录中查看进度')
  }

  private decide(item: Obj, state: string): void {
    this.phase.save(async () => {
      await api.post('/agent/actions/' + str(item, 'id') + '/feedback', { feedback: state })
    }, labelOf(state))
  }

  private openTarget(row: Obj): void {
    const target = str(row, 'targetType')
    const route = target === 'outcome' ? 'thread' : target === 'habit' ? 'habits' : target
    if (['thread', 'habits', 'task', 'report'].includes(route)) this.go(route, str(row, 'targetId'))
  }

  @Builder
  Editor() {
    Heading({ label: this.keyId ? '编辑记忆' : '新记忆' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(KINDS), (key: string) => {
        VAction({ label: KINDS[key], tap: () => { this.kind = key }, mode: 'choice', active: this.kind === key })
      })
    }
    if (this.generatedOriginal && this.generatedOriginal === this.content) {
      AiNotice()
    }
    TextArea({ text: this.content, placeholder: '希望助手记住什么？' })
      .height(140).borderRadius(VRadius.field).fontSize(VType.body).fontColor($r('app.color.ink')).backgroundColor($r('app.color.field'))
      .maxLength(300).onChange((text: string) => { this.content = text })
    Caption({ label: '使用范围' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(SCOPES), (key: string) => {
        VAction({
          label: SCOPES[key],
          tap: () => { this.scopes = toggleScope(this.scopes, key) },
          mode: 'choice', active: this.scopes.includes(key)
        })
      })
    }
    Row() {
      Blank()
      VAction({ mode: 'plain', label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
      VAction({ label: '保存', tap: () => this.save(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  Memories() {
    SectionTitle({ label: '节奏画像', icon: $r('sys.symbol.waveform') })
    if (!this.memories(true).length && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '助手会从近期活动中总结你的工作节奏。持续记录约两周后再来看看。' })
    }
    ForEach(this.memories(true), (item: Obj) => {
      this.ProfileCard(item, new RhythmProfile(str(item, 'content')))
    })
    Divider().color($r('app.color.line'))
    Row() {
      Column() {
        SectionTitle({ label: '记忆', icon: $r('sys.symbol.bookmark') })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      VAction({ mode: 'plain', label: '提炼记忆', tap: () => this.run('memory.distill') })
      VAction({ label: '新建记忆', tap: () => this.edit({}) })
    }.width('100%')
    if (this.memories(false).length === 0 && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '添加一条偏好或纠正，让助手了解你的习惯。' })
    }
    ForEach(this.memories(false), (item: Obj) => {
      Column({ space: VSpace.sm }) {
        Caption({ label: KINDS[str(item, 'kind')] + ' · ' + memoryInfo(item) })
        if (memoryGenerated(item)) {
          AiNotice()
        }
        Text(str(item, 'content')).fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('23fp').wordBreak(WordBreak.BREAK_WORD)
        Row() {
          Blank()
          VAction({ mode: 'plain', label: '编辑', tap: () => this.edit(item) })
          VAction({ mode: 'plain', label: '删除', tap: () => this.remove(item, false), danger: true })
        }.width('100%')
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    })
  }

  @Builder
  ProfileCard(item: Obj, profile: RhythmProfile) {
    Column({ space: VSpace.sm }) {
      Text(profile.title).fontColor($r('app.color.deep')).fontSize(VType.body).fontWeight(FontWeight.Medium)
      if (memoryGenerated(item)) {
        AiNotice()
      }
      Text(profile.text).fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('23fp').wordBreak(WordBreak.BREAK_WORD)
      Row({ space: 6 }) {
        Text('样本 ' + num(item, 'sourceCount') + ' 条 · 更新于 ' + stamp(str(item, 'updatedAt')))
          .layoutWeight(1).fontSize(VType.control).fontColor($r('app.color.muted'))
        VAction({ mode: 'plain', label: '删除', tap: () => this.remove(item, true), danger: true })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.secondarySurface'))
  }

  @Builder
  Proposals() {
    if (!this.items.length && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '近 7 天没有提议。' })
    }
    ForEach(this.items, (item: Obj) => {
      Column({ space: VSpace.sm }) {
        Row({ space: VSpace.sm }) {
          Text(labelOf(str(item, 'actionType'))).fontColor($r('app.color.muted')).fontSize(VType.control).layoutWeight(1)
          Text(stamp(str(item, 'createdAt'))).fontColor($r('app.color.subtle')).fontSize(VType.caption)
        }.width('100%')
        if (str(item, 'targetName')) {
          Row({ space: VSpace.sm }) {
            Text(str(item, 'targetName')).fontColor($r('app.color.ink')).fontSize(VType.section)
              .fontWeight(FontWeight.Medium).lineHeight('24fp').wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
            if (['outcome', 'habit', 'task', 'report'].includes(str(item, 'targetType'))) {
              SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([$r('app.color.subtle')]).fontSize(VType.control)
            }
          }.width('100%').constraintSize({ minHeight: VSize.denseHit }).focusable(true)
            .accessibilityGroup(true).accessibilityText(str(item, 'targetName')).onClick(() => this.openTarget(item))
        }
        if (proposalNotice(item)) {
          AiNotice({ label: proposalNotice(item) })
        }
        if (proposalBody(item) && proposalBody(item) !== str(item, 'targetName')) {
          ProposalText({ body: proposalBody(item) })
        } else if (!str(item, 'targetName')) {
          Caption({ label: '目标已移除' })
        }
        if (str(item, 'feedback') === 'pending') {
          Row({ space: VSpace.xs }) {
            Blank()
            VAction({ mode: 'plain', label: '忽略', tap: () => this.decide(item, 'dismissed') })
            VAction({ label: '采纳', tap: () => this.decide(item, 'accepted') })
          }.width('100%')
        } else {
          Caption({ label: labelOf(str(item, 'feedback')) })
        }
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    })
  }

  @Builder
  Status(item: Obj) {
    Row({ space: VSpace.sm }) {
      Text(labelOf(str(item, 'capability'))).fontSize(VType.body).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
      Text(labelOf(str(item, 'status'))).fontSize(VType.control)
        .fontColor(str(item, 'status') === 'failed' ? $r('app.color.danger') :
          ['running', 'succeeded', 'due'].includes(str(item, 'status')) ? $r('app.color.deep') : $r('app.color.muted'))
    }.width('100%')
  }

  @Builder
  Runs() {
    if (!this.executions.length && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '近 7 天没有执行记录。' })
    }
    ForEach(this.executions, (item: Obj) => {
      Column({ space: 7 }) {
        this.Status(item)
        if (executionNotice(item)) {
          AiNotice({ label: executionNotice(item) })
        }
        Caption({ label: str(item, 'resultSummary') || str(item, 'reason') || '暂无结果摘要' })
        Caption({
          label: stamp(str(item, 'createdAt')) + '  ' + (typeof item['durationMs'] === 'number' ? num(item, 'durationMs') + ' ms' : '')
        })
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    })
  }

  @Builder
  Schedules() {
    if (this.schedule.length === 0 && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '暂无自动调度' })
    }
    ForEach(this.schedule, (item: Obj) => {
      Column({ space: VSpace.sm }) {
        this.Status(item)
        Caption({
          label: '待处理 ' + num(item, 'pendingCount') + ' · 上次成功 ' + (stamp(str(item, 'lastSucceededAt')) || '无')
        })
        if (str(item, 'dueAt') && str(item, 'status') !== 'idle') {
          Caption({ label: (flag(item, 'urgent') ? '优先执行 · ' : '') + '计划于 ' + stamp(str(item, 'dueAt')) })
        }
        if (str(item, 'status') === 'cooldown') {
          Caption({ label: '冷却至 ' + stamp(str(item, 'cooldownUntil')) })
        }
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End }) {
          VAction({ label: '立即执行', tap: () => this.run(str(item, 'capability')) })
          if (str(item, 'status') !== 'idle') {
            VAction({
              label: '取消待处理',
              tap: () => {
                confirmChange(this.getUIContext(), '取消这项待处理调度？', '确认', () => {
                  this.phase.save(async () => {
                    await api.post('/agent/schedule/' + str(item, 'capability') + '/cancel')
                  }, '已取消待处理调度')
                })
              },
              mode: 'plain',
              danger: true
            })
          }
        }
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    })
  }

  build() {
    Column() {
      if (!this.memory) {
        Column() {
          Segment({ labels: ['提议', '执行记录', '调度'], selected: this.area, choose: (area: string) => {
            this.area = area
            this.phase.clear()
            this.phase.loadError = ''
            this.phase.resetLoading()
            this.scroll.scrollEdge(Edge.Top)
            this.load()
          } })
        }.width('100%').constraintSize({ maxWidth: 760 }).padding({ top: VSpace.sm, left: VSpace.lg, right: VSpace.lg })
          .enabled(!this.phase.saving)
      }
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: VSpace.md }) {
            if (this.memory) {
              if (this.editing) {
                this.Editor()
              } else {
                this.Memories()
              }
            } else {
              if (this.area === '提议') {
                this.Proposals()
              } else if (this.area === '执行记录') {
                this.Runs()
              } else {
                this.Schedules()
              }
            }
          }.padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg).width('100%').constraintSize({ maxWidth: 760 })
            .alignItems(HorizontalAlign.Start).enabled(!this.phase.saving)
        }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.editing && !this.phase.saving)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
  }
}
