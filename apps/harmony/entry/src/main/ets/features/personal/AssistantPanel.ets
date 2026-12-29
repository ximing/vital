import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VSegment } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { api } from '../../core/Api'
import { Obj, rows, flag, str, num } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, ProposalText, Caption, Heading, SectionTitle, Feedback, RequestState, strings, stamp, confirmChange } from './Controls'
import { RhythmProfile, executionNotice, formatDuration, memoryGenerated, proposalBody, proposalNotice, toggleScope } from './Models'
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
  @Prop pageKey: number = 0
  @Prop paneWidth: number
  @Prop @Watch('onRouteChange') entityId: string
  @Prop @Watch('load') revision: number
  @Prop @Watch('onRouteChange') memory: boolean
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State memoryItems: Obj[] = []
  @State private profileMemories: Obj[] = []
  @State private generalMemories: Obj[] = []
  @State proposals: Obj[] = []
  @State executions: Obj[] = []
  @State schedule: Obj[] = []
  @State private loadedActivity: boolean = false
  @State areaIndex: number = 0
  @State editing: boolean = false
  @State keyId: string = ''
  @State kind: string = ''
  @State scopes: string[] = []
  @State content: string = ''
  @State private generatedOriginal: string = ''
  @State private pendingActionId: string = ''
  @State refreshing: boolean = false
  private scroll: Scroller = new Scroller()
  private guardedMemory: boolean = false
  private guardedId: string = ''
  private original: string = ''

  private draftState(): string {
    return JSON.stringify([this.content, this.kind, this.scopes.join(',')])
  }

  private isEditorDirty(): boolean {
    return this.editing && this.original !== this.draftState()
  }

  private clearGuard(): void {
    if (this.guardedMemory) {
      guard.clear('memory', this.guardedId, this.pageKey)
      this.guardedMemory = false
      this.guardedId = ''
    }
  }

  private syncGuard(): void {
    this.clearGuard()
    if (this.memory) {
      this.guardedMemory = true
      this.guardedId = this.entityId
      guard.set('memory', this.guardedId, () =>
        allowLeave(this.getUIContext(), this.isEditorDirty(), this.phase.saving), undefined, this.pageKey)
    }
  }

  aboutToAppear(): void {
    this.areaIndex = !this.memory && this.entityId === 'runs' ? 1 : 0
    this.syncGuard()
    this.load()
  }

  aboutToDisappear(): void {
    this.phase.dispose()
    this.clearGuard()
  }

  private onRouteChange(): void {
    this.syncGuard()
    this.editing = false
    this.keyId = ''
    this.kind = ''
    this.scopes = []
    this.content = ''
    this.generatedOriginal = ''
    this.original = ''
    this.pendingActionId = ''
    this.loadedActivity = false
    this.profileMemories = []
    this.generalMemories = []
    this.phase.clear()
    this.phase.loadError = ''
    this.phase.resetLoading()
    if (!this.memory) this.areaIndex = this.entityId === 'runs' ? 1 : 0
    this.scroll.scrollEdge(Edge.Top)
    this.load()
  }

  private rebuildMemoryCaches(): void {
    const profiles: Obj[] = []
    const general: Obj[] = []
    for (const item of this.memoryItems) {
      if (strings(item, 'scope').includes('profile')) profiles.push(item)
      else general.push(item)
    }
    this.profileMemories = profiles
    this.generalMemories = general
  }

  private load(): void {
    if (this.memory) {
      this.phase.load(() => Promise.all([api.get('/agent/memory')]), (result: Obj[]) => {
        const order = Object.keys(KINDS)
        this.memoryItems = rows(result[0]).sort((a: Obj, b: Obj) =>
          order.indexOf(str(a, 'kind')) - order.indexOf(str(b, 'kind')) ||
          str(b, 'updatedAt').localeCompare(str(a, 'updatedAt')))
        this.rebuildMemoryCaches()
      }).finally(() => { if (!this.phase.isDisposed()) this.refreshing = false })
      return
    }
    this.phase.load(() => Promise.all([
      api.get('/agent/actions?days=7'),
      api.get('/agent/executions?days=7'),
      api.get('/agent/schedule')
    ]), (result: Obj[]) => {
      this.proposals = rows(result[0]).sort((a: Obj, b: Obj) =>
        Number(str(b, 'feedback') === 'pending') - Number(str(a, 'feedback') === 'pending'))
      this.executions = rows(result[1])
      this.schedule = rows(result[2])
      this.loadedActivity = true
    }).finally(() => { if (!this.phase.isDisposed()) this.refreshing = false })
  }

  private areaLabels(): string[] {
    if (!this.loadedActivity) return ['提议', '执行记录', '调度']
    return [
      '提议 ' + this.proposals.length,
      '执行记录 ' + this.executions.length,
      '调度 ' + this.schedule.length
    ]
  }

  private remove(item: Obj, profile: boolean): void {
    const id = str(item, 'id')
    const subject = profile ? '这条节奏画像' : '这条记忆'
    confirmChange(this.getUIContext(), '确定删除' + subject + '？', '删除', () => {
      this.pendingActionId = id
      this.phase.save(async () => { await api.del('/agent/memory/' + id) }, '')
        .then(() => {
          if (this.phase.isDisposed()) return
          if (this.phase.error) {
            vToast.error(this.phase.error)
            this.phase.clear()
          } else {
            vToast.success(profile ? '已删除节奏画像' : '已删除记忆')
          }
        })
        .finally(() => { if (!this.phase.isDisposed() && this.pendingActionId === id) this.pendingActionId = '' })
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
  }

  private save(): void {
    const isEdit = !!this.keyId
    this.phase.save(async () => {
      if (!this.content.trim()) throw new Error('请输入记忆内容')
      const data: Obj = { kind: this.kind, scope: this.scopes, content: this.content.trim() }
      if (this.keyId) await api.patch('/agent/memory/' + this.keyId, data)
      else await api.post('/agent/memory', data)
      this.editing = false
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
      } else {
        vToast.success(isEdit ? '记忆已更新' : '已保存记忆')
      }
    })
  }

  private run(capability: string): void {
    this.pendingActionId = capability
    this.phase.save(async () => {
      const res = await api.post(capability === 'outcome.cluster' ? '/agent/cluster' : '/agent/memory/distill')
      if (str(res, 'status') !== 'queued') throw new Error('任务未排队，请检查 AI 模型配置')
    }, '')
      .then(() => {
        if (this.phase.isDisposed()) return
        if (this.phase.error) {
          vToast.error(this.phase.error)
          this.phase.clear()
        } else {
          vToast.success('已加入队列，可在执行记录中查看进度')
        }
      })
      .finally(() => { if (!this.phase.isDisposed() && this.pendingActionId === capability) this.pendingActionId = '' })
  }

  private decide(item: Obj, state: string): void {
    const id = str(item, 'id')
    this.pendingActionId = id
    this.phase.save(async () => {
      await api.post('/agent/actions/' + id + '/feedback', { feedback: state })
    }, '')
      .then(() => {
        if (this.phase.isDisposed()) return
        if (this.phase.error) {
          vToast.error(this.phase.error)
          this.phase.clear()
        } else {
          vToast.success(state === 'accepted' ? '已采纳提议' : labelOf(state))
        }
      })
      .finally(() => { if (!this.phase.isDisposed() && this.pendingActionId === id) this.pendingActionId = '' })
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
      }, (key: string) => key)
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
      }, (key: string) => key)
    }
    Row() {
      Blank()
      VAction({ mode: 'plain', label: '取消', disabled: this.phase.saving, tap: () => { this.editing = false; this.phase.clear() } })
      VAction({ label: '保存', disabled: this.phase.saving, tap: () => this.save(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  EditorSheet() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll() {
        Column({ space: VSpace.md }) {
          this.Editor()
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm, bottom: VSpace.xxl })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
        .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').height('100%')
  }

  @Builder
  Memories() {
    SectionTitle({ label: '节奏画像', icon: $r('sys.symbol.waveform') })
    if (!this.profileMemories.length && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '助手会从近期活动中总结你的工作节奏。持续记录约两周后再来看看。' })
    }
    ForEach(this.profileMemories, (item: Obj) => {
      this.ProfileCard(item, new RhythmProfile(str(item, 'content')))
    }, (item: Obj) => str(item, 'id') + ':' + str(item, 'updatedAt'))
    Divider().color($r('app.color.line'))
    Row() {
      Column() {
        SectionTitle({ label: '记忆', icon: $r('sys.symbol.bookmark') })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      VAction({ mode: 'plain', label: '提炼记忆', disabled: this.phase.saving, tap: () => this.run('memory.distill') })
      VAction({ label: '新建记忆', disabled: this.phase.saving, tap: () => this.edit({}) })
    }.width('100%')
    if (this.generalMemories.length === 0 && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '添加一条偏好或纠正，让助手了解你的习惯。' })
    }
    ForEach(this.generalMemories, (item: Obj) => {
      Column({ space: VSpace.sm }) {
        Caption({ label: KINDS[str(item, 'kind')] + ' · ' + memoryInfo(item) })
        if (memoryGenerated(item)) {
          AiNotice()
        }
        Text(str(item, 'content')).fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('23fp').wordBreak(WordBreak.BREAK_WORD)
        Row() {
          Blank()
          VAction({ mode: 'plain', label: '编辑', disabled: this.phase.saving, tap: () => this.edit(item) })
          VAction({ mode: 'plain', label: '删除', disabled: this.pendingActionId === str(item, 'id') || this.phase.saving,
            tap: () => this.remove(item, false), danger: true })
        }.width('100%')
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    }, (item: Obj) => str(item, 'id') + ':' + str(item, 'updatedAt'))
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
        VAction({ mode: 'plain', label: '删除', disabled: this.pendingActionId === str(item, 'id') || this.phase.saving,
          tap: () => this.remove(item, true), danger: true })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.secondarySurface'))
  }

  @Builder
  Proposals() {
    if (!this.proposals.length && !this.phase.loading && !this.phase.loadError) {
      Caption({ label: '近 7 天没有提议。' })
    }
    ForEach(this.proposals, (item: Obj) => {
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
            VAction({ mode: 'plain', label: '忽略',
              disabled: this.pendingActionId === str(item, 'id') || this.phase.saving,
              tap: () => this.decide(item, 'dismissed') })
            VAction({ label: '采纳',
              disabled: this.pendingActionId === str(item, 'id') || this.phase.saving,
              tap: () => this.decide(item, 'accepted') })
          }.width('100%')
        } else {
          Caption({ label: labelOf(str(item, 'feedback')) })
        }
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    }, (item: Obj) => str(item, 'id') + ':' + str(item, 'feedback'))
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
          label: [stamp(str(item, 'createdAt')), formatDuration(item['durationMs'])].filter((s: string) => !!s).join('  ·  ')
        })
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    }, (item: Obj, i: number) => (str(item, 'id') || ('run-' + i)) + ':' + str(item, 'status'))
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
          VAction({ label: '立即执行',
            disabled: this.pendingActionId === str(item, 'capability') || this.phase.saving,
            tap: () => this.run(str(item, 'capability')) })
          if (str(item, 'status') !== 'idle') {
            VAction({
              label: '取消待处理',
              disabled: this.pendingActionId === str(item, 'capability') || this.phase.saving,
              tap: () => {
                const cap = str(item, 'capability')
                confirmChange(this.getUIContext(), '取消这项待处理调度？', '确认', () => {
                  this.pendingActionId = cap
                  this.phase.save(async () => {
                    await api.post('/agent/schedule/' + cap + '/cancel')
                  }, '').then(() => {
                    if (this.phase.isDisposed()) return
                    if (this.phase.error) {
                      vToast.error(this.phase.error)
                      this.phase.clear()
                    } else {
                      vToast.success('已取消待处理调度')
                    }
                  }).finally(() => {
                    if (!this.phase.isDisposed() && this.pendingActionId === cap) this.pendingActionId = ''
                  })
                })
              },
              mode: 'plain',
              danger: true
            })
          }
        }
        Divider().color($r('app.color.line'))
      }.width('100%').alignItems(HorizontalAlign.Start)
    }, (item: Obj) => str(item, 'capability') + ':' + str(item, 'status') + ':' + num(item, 'pendingCount'))
  }

  build() {
    Column() {
      if (!this.memory) {
        Column() {
          VSegment({
            labels: this.areaLabels(),
            selected: this.areaIndex,
            select: (index: number) => {
              this.areaIndex = index
              this.phase.clear()
              this.scroll.scrollEdge(Edge.Top)
              if (!this.loadedActivity && !this.phase.loading) this.load()
            }
          })
        }.width('100%').constraintSize({ maxWidth: 760 }).padding({ top: VSpace.sm, left: VSpace.lg, right: VSpace.lg })
      }
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: VSpace.md }) {
            if (this.phase.loading && (this.memory ? !this.memoryItems.length : !this.loadedActivity)) {
              VSkeletonRows({ count: 4 })
            } else if (this.memory) {
              this.Memories()
            } else {
              if (this.areaIndex === 0) {
                this.Proposals()
              } else if (this.areaIndex === 1) {
                this.Runs()
              } else {
                this.Schedules()
              }
            }
          }.padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg).width('100%').constraintSize({ maxWidth: 760 })
            .alignItems(HorizontalAlign.Start)
        }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.editing && !this.phase.saving)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
      .bindSheet($$this.editing, this.EditorSheet(), {
        detents: [SheetSize.MEDIUM, SheetSize.LARGE],
        dragBar: true,
        showClose: false,
        backgroundColor: $r('app.color.elevated'),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
        onWillDismiss: (action: DismissSheetAction) => {
          if (this.phase.saving) return
          if (this.isEditorDirty()) {
            allowLeave(this.getUIContext(), true, false).then((ok: boolean) => {
              if (ok && !this.phase.isDisposed()) {
                this.editing = false
                this.phase.clear()
                action.dismiss()
              }
            })
            return
          }
          this.editing = false
          this.phase.clear()
          action.dismiss()
        },
        onDisappear: () => {
          this.editing = false
        }
      })
  }
}
