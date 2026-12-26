import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VIconButton } from '../../design/Controls'
import { api } from '../../core/Api'
import { Obj, str, num, flag, obj, rows } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Segment, ProposalText, Caption, Heading, SectionTitle, InputLine, Feedback, RequestState, confirmChange, stamp } from './Controls'

import { markTask, toggleTask } from '../tasks/Controls'
import { LABELS } from './Copy'
import { proposalBody, proposalNotice, threadCandidates, threadTasks } from './Models'
import { AiNotice } from '../AiNotice'

function summary(row: Obj): string {
  return num(row, 'openTaskCount') + ' 个待办 · 近 7 天完成 ' + num(row, 'completedLast7d') +
    ' · ' + num(row, 'materialCount') + ' 份资料'
}

function signal(row: Obj): string {
  const state = str(row, 'ruleSignal')
  if (str(row, 'status') === 'closed') return '已归档'
  if (state === 'up') return '推进中'
  if (state === 'alert') return '待关注'
  return '进行中'
}

@Component
export struct Threads {
  @Prop paneWidth: number
  @Prop detail: boolean
  @Prop @Watch('load') entity: string
  @Prop @Watch('load') revision: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State phase: RequestState = new RequestState()
  @State data: Obj = {}
  @State outcome: Obj = {}
  @State items: Obj[] = []
  @State archived: boolean = false
  @State editing: boolean = false
  @State title: string = ''
  @State renameId: string = ''
  private initialTitle: string = ''
  @State taskTitle: string = ''
  @State attaching: boolean = false
  @State query: string = ''
  @State candidates: Obj[] = []
  @State names: Obj[] = []
  @State refreshing: boolean = false
  private scroll: Scroller = new Scroller()

  aboutToAppear(): void {
    if (!this.detail && this.entity === 'new') this.editing = true
    guard.set(this.detail ? 'thread' : 'threads', this.entity, () => {
      const changed = this.editing && this.title !== this.initialTitle
      return allowLeave(this.getUIContext(), changed || !!this.taskTitle.trim(), this.phase.saving)
    })
    this.load()
  }

  aboutToDisappear(): void {
    guard.clear(this.detail ? 'thread' : 'threads', this.entity)
  }

  private load(): void {
    const path = this.detail ? '/outcomes/' + this.entity + '/detail' : '/outcomes'
    this.phase.load(() => Promise.all([api.get(path)]), (results: Obj[]) => {
      this.data = results[0]
      this.outcome = obj(this.data, 'outcome')
      this.items = rows(this.data)
    }).finally(() => { this.refreshing = false })
  }

  private list(): Obj[] {
    return this.items.filter((item: Obj) => (str(item, 'status') === 'closed') === this.archived)
  }

  private toggle(row: Obj): void {
    const close = str(row, 'status') === 'open'
    this.phase.save(async () => {
      await api.post('/outcomes/' + str(row, 'id') + (close ? '/close' : '/reopen'))
    }, close ? '已归档' : '已重新打开')
  }

  private beginEdit(item: Obj): void {
    this.phase.clear()
    this.renameId = str(item, 'id')
    this.initialTitle = str(item, 'name')
    this.title = this.initialTitle
    this.editing = true
    this.scroll.scrollEdge(Edge.Top)
  }

  private saveName(): void {
    this.phase.save(async () => {
      const name = this.title.trim()
      if (!name) throw new Error('请填写线程名称')
      if (this.renameId && name === this.initialTitle) {
        this.editing = false
        return
      }
      if (this.renameId) await api.patch('/outcomes/' + this.renameId, { name: name })
      else await api.post('/outcomes', { name: name })
      this.editing = false
      if (!this.renameId) this.archived = false
      this.title = ''
    })
  }

  private toggleTask(task: Obj): void {
    this.phase.save(async () => { await toggleTask(task) }, str(task, 'status') === 'done' ? '已重新打开' : '已完成')
  }

  private createTask(): void {
    this.phase.save(async () => {
      const title = this.taskTitle.trim()
      if (!title) throw new Error('请填写任务名称')
      const tasks = rows(this.data, 'tasks')
      let list = tasks.length ? str(tasks[0], 'listId') : ''
      if (!list) {
        const inbox = rows(await api.get('/lists')).find((item: Obj) => str(item, 'kind') === 'inbox')
        if (inbox) list = str(inbox, 'id')
      }
      if (!list) throw new Error('未找到默认清单')
      await api.post('/tasks', { title: title, listId: list, outcomeId: this.entity })
      this.taskTitle = ''
      markTask('createdTask')
    })
  }

  private taskRows(done: boolean): Obj[] {
    return threadTasks(rows(this.data, 'tasks'), done ? 'done' : 'open')
  }

  private milestones(): Obj[] {
    return threadTasks(rows(this.data, 'tasks'), 'milestone')
  }

  private milestoneSummary(): string {
    const list = this.milestones()
    const done = list.filter((item: Obj) => str(item, 'status') === 'done').length
    return '里程碑  ' + done + ' / ' + list.length
  }

  private materialLabel(item: Obj): string {
    const old = str(item, 'outcomeId')
    const match = this.names.find((row: Obj) => str(row, 'id') === old)
    return [str(item, 'siteName'), stamp(str(item, 'capturedAt')), old ? (match ? str(match, 'name') : '其他线程') : '']
      .filter((s: string) => !!s).join(' · ')
  }

  private pickMaterial(): void {
    this.phase.save(async () => {
      const results = await Promise.all([api.get('/inbox?limit=50'), api.get('/outcomes')])
      this.candidates = threadCandidates(rows(results[0]), rows(this.data, 'materials'), this.entity)
      this.names = rows(results[1])
      this.query = ''
      this.attaching = true
      this.scroll.scrollEdge(Edge.Top)
    }, '')
  }

  private filterMaterials(): Obj[] {
    return threadCandidates(this.candidates, rows(this.data, 'materials'), this.entity)
      .filter((item: Obj) => [str(item, 'title'), str(item, 'siteName'), str(item, 'excerpt')]
      .join(' ').toLowerCase().includes(this.query.trim().toLowerCase()))
  }

  private attach(item: Obj, detach: boolean): void {
    const change = (): void => {
      this.phase.save(async () => {
        await api.patch('/inbox/' + str(item, 'id'), { outcomeId: detach ? null : this.entity })
        this.attaching = false
      }, detach ? '已解除关联' : '已关联资料')
    }
    const old = str(item, 'outcomeId')
    if (detach) {
      confirmChange(this.getUIContext(), '解除资料关联？收集箱中的原文会保留。', '解除', change)
    } else if (old) {
      const thread = this.names.find((row: Obj) => str(row, 'id') === old)
      confirmChange(this.getUIContext(), '从「' + (thread ? str(thread, 'name') : '其他线程') + '」移到当前线程？', '移动', change)
    } else change()
  }

  @Builder
  Controls(row: Obj) {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End }) {
      VAction({ mode: 'plain', label: '改名', tap: () => this.beginEdit(row) })
      if (this.detail) {
        VAction({
          label: '刷新建议',
          tap: () => {
            this.phase.save(async () => { await api.post('/outcomes/' + this.entity + '/refresh') }, '已请求更新')
          }
        })
      }
      VAction({ mode: 'plain', label: str(row, 'status') === 'open' ? '归档' : '重新打开', tap: () => this.toggle(row) })
      if (str(row, 'createdBy') === 'agent' && Date.parse(str(row, 'undoUntil')) > Date.now()) {
        VAction({
          label: '撤销创建',
          tap: () => {
            if (Date.parse(str(row, 'undoUntil')) <= Date.now()) {
              this.phase.error = '已超过撤销时限'
              return
            }
            if (this.detail && (this.editing || this.taskTitle)) {
              this.phase.error = '请先保存或取消当前编辑'
              return
            }
            confirmChange(this.getUIContext(), '撤销助手创建的线程并解除所有关联？', '撤销', () => {
              this.phase.save(async () => {
                await api.post('/outcomes/' + str(row, 'id') + '/undo')
              }, '已撤销').then(() => {
                if (this.detail && !this.phase.error) this.back()
              })
            })
          },
          mode: 'plain',
          danger: true
        })
      }
    }.width('100%')
  }

  @Builder
  Editor() {
    Heading({ label: this.renameId ? '修改线程名称' : '新建线程' })
    InputLine({ label: '线程名称', value: this.title, write: (v: string) => { this.title = v } })
    Row() {
      Blank()
      VAction({ mode: 'plain', label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
      VAction({ label: '保存', tap: () => this.saveName(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  Overview(row: Obj) {
    Column({ space: VSpace.xs }) {
      Column({ space: VSpace.sm }) {
        Row({ space: VSpace.sm }) {
          Column() {
            Heading({ label: str(row, 'name') })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(signal(row)).fontSize(VType.control).fontColor(str(row, 'ruleSignal') === 'alert' ?
            $r('app.color.amber') : str(row, 'status') === 'closed' ? $r('app.color.subtle') : $r('app.color.deep'))
          if (!this.detail) {
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.control).fontColor([$r('app.color.subtle')])
          }
        }.width('100%')
        Caption({ label: summary(row) })
        if (str(row, 'agentState') === 'pending') {
          Caption({ label: '助手正在整理进展…' })
        } else if (str(row, 'agentHeadline').trim()) {
          AiNotice()
          Text(str(row, 'agentHeadline')).fontSize(VType.body).lineHeight('23fp')
            .fontColor($r('app.color.deep'))
        } else if (!this.detail && str(row, 'ruleNextStep')) {
          Text(str(row, 'ruleNextStep')).fontSize(VType.body).lineHeight('23fp')
            .fontColor($r('app.color.deep'))
        }
        if (str(row, 'lastActivityAt') || str(row, 'createdBy') === 'agent') {
          Caption({ label: (str(row, 'createdBy') === 'agent' ? '由 AI 创建的线程  ' : '') +
            (str(row, 'lastActivityAt') ? '上次活动 ' + stamp(str(row, 'lastActivityAt')) : '') })
        }
        if (!this.detail && num(row, 'milestoneTotal')) {
          Caption({ label: '里程碑  ' + num(row, 'milestoneDone') + ' / ' + num(row, 'milestoneTotal') })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).focusable(!this.detail)
        .onClick(() => { if (!this.detail) this.go('thread', str(row, 'id')) })
      this.Controls(row)
      Divider().color($r('app.color.line'))
    }.width('100%')
  }

  @Builder
  AttachList() {
    VAction({ mode: 'plain', label: '取消关联选择', tap: () => { this.attaching = false } })
    InputLine({ label: '在最近 50 条收集中搜索', value: this.query, write: (v: string) => { this.query = v } })
    if (!this.filterMaterials().length) {
      Caption({ label: '没有可关联的资料' })
    }
    ForEach(this.filterMaterials(), (item: Obj) => {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text(str(item, 'title')).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD)
          Caption({ label: this.materialLabel(item) })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        VAction({ mode: 'plain', label: '关联', tap: () => this.attach(item, false) })
      }.width('100%').constraintSize({ minHeight: VSize.hit })
    })
  }

  @Builder
  TaskList(done: boolean) {
    if (this.taskRows(done).length) {
      SectionTitle({ label: (done ? '已完成' : '待办') + '  ' + this.taskRows(done).length, icon: $r('sys.symbol.checkmark_square') })
      ForEach(this.taskRows(done), (item: Obj) => {
        Row({ space: VSpace.sm }) {
          VIconButton({ glyph: done ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'),
            label: (done ? '重开' : '完成') + str(item, 'title'), tap: () => this.toggleTask(item) })
          Text((flag(item, 'isMilestone') ? '里程碑 · ' : '') + str(item, 'title')).fontSize(VType.body)
            .fontColor(done ? $r('app.color.muted') : $r('app.color.ink'))
            .decoration({ type: done ? TextDecorationType.LineThrough : TextDecorationType.None })
            .layoutWeight(1).constraintSize({ minHeight: VSize.hit }).wordBreak(WordBreak.BREAK_WORD)
            .focusable(true).onClick(() => this.go('task', str(item, 'id')))
        }.width('100%')
      })
    }
  }

  @Builder
  DetailView() {
    ForEach([this.outcome], (row: Obj) => {
      this.Overview(row)
    })
    if (str(this.outcome, 'status') === 'closed') {
      Caption({ label: '此线程已归档，重新打开后会回到进行中列表。' })
    }
    if (str(this.outcome, 'agentSuggestion').trim() && (this.taskRows(false).length || str(this.outcome, 'ruleNextStep'))) {
      Caption({ label: '助手建议  ' + stamp(str(this.outcome, 'agentUpdatedAt')) })
      AiNotice()
      ProposalText({ body: str(this.outcome, 'agentSuggestion') })
    }
    Heading({ label: str(this.outcome, 'status') === 'closed' ? '最近的下一步' : '下一步' })
    if (this.taskRows(false).length) {
      ForEach(this.taskRows(false).slice(0, 1), (task: Obj) => {
        Text(str(task, 'title')).fontSize(VType.body).lineHeight('23fp').fontColor($r('app.color.deep'))
          .width('100%').padding(VSpace.md).backgroundColor($r('app.color.selected')).borderRadius(VRadius.field)
          .onClick(() => this.go('task', str(task, 'id')))
      })
    } else if (str(this.outcome, 'ruleNextStep')) {
      Caption({ label: str(this.outcome, 'ruleNextStep') })
    } else if (str(this.outcome, 'agentSuggestion').trim()) {
      AiNotice()
      ProposalText({ body: str(this.outcome, 'agentSuggestion') })
    } else {
      Caption({ label: '暂无待办，可添加一项任务。' })
    }
    if (this.milestones().length) {
      Heading({ label: this.milestoneSummary() })
      ForEach(this.milestones(), (item: Obj) => {
        Row({ space: 10 }) {
          Text(str(item, 'status') === 'done' ? '已完成' : '待办').fontSize(VType.label).fontColor($r('app.color.deep'))
          Text(str(item, 'title')).fontSize(VType.body).layoutWeight(1).fontColor($r('app.color.ink'))
            .decoration({ type: str(item, 'status') === 'done' ? TextDecorationType.LineThrough : TextDecorationType.None })
        }.width('100%').constraintSize({ minHeight: VSize.hit })
          .onClick(() => this.go('task', str(item, 'id')))
      })
    }
    Row({ space: VSpace.sm }) {
      Column() {
        InputLine({
          label: '添加到此线程',
          value: this.taskTitle,
          write: (v: string) => { this.taskTitle = v },
          limit: 500
        })
      }.layoutWeight(1)
      VAction({ label: '新建任务', tap: () => this.createTask() })
    }.width('100%')
    this.TaskList(false)
    Divider().color($r('app.color.line'))
    SectionTitle({ label: '关联习惯  ' + rows(this.data, 'habits').length, icon: $r('sys.symbol.checkmark_circle') })
    if (rows(this.data, 'habits').length) {
      ForEach(rows(this.data, 'habits'), (h: Obj) => {
        Row() {
          Text(str(h, 'name')).fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
          Caption({ label: num(h, 'todayDone') + ' / ' + (num(h, 'targetCount') || num(h, 'todayTotal') || 1) })
        }.constraintSize({ minHeight: VSize.hit }).width('100%')
          .onClick(() => this.go('habits', str(h, 'id')))
      })
    } else {
      Caption({ label: '在习惯编辑页关联到此线程后，可在这里查看打卡进度。' })
    }
    Divider().color($r('app.color.line'))
    Row() {
      SectionTitle({ label: '资料  ' + rows(this.data, 'materials').length, icon: $r('sys.symbol.bookmark') })
      Blank()
      VAction({ label: '关联收集箱', tap: () => this.pickMaterial() })
    }.width('100%')
    if (!rows(this.data, 'materials').length) {
      Caption({ label: '从收集箱选取资料，集中查看相关内容。' })
    }
    ForEach(rows(this.data, 'materials'), (item: Obj) => {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text(str(item, 'title')).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD)
          Caption({ label: this.materialLabel(item) })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          .onClick(() => this.go('article', str(item, 'id')))
        VAction({ mode: 'plain', label: '解除', tap: () => this.attach(item, true) })
      }.width('100%').constraintSize({ minHeight: VSize.hit })
    })
    this.TaskList(true)
    if (rows(this.data, 'agentActions').length) {
      Divider().color($r('app.color.line'))
      SectionTitle({ label: '助手活动', icon: $r('sys.symbol.wand_and_stars') })
      ForEach(rows(this.data, 'agentActions'), (item: Obj) => {
        Column({ space: 6 }) {
          Caption({ label: stamp(str(item, 'createdAt')) + '  ' + (LABELS[str(item, 'feedback')] || '') })
          if (proposalNotice(item)) {
            AiNotice({ label: proposalNotice(item) })
          }
          ProposalText({ body: proposalBody(item) || LABELS[str(item, 'actionType')] || str(item, 'actionType') })
        }.width('100%').alignItems(HorizontalAlign.Start)
      })
    }
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: VSpace.md }) {
            if (this.attaching) {
              this.AttachList()
            } else if (this.editing) {
              this.Editor()
            } else if (this.detail) {
              if (str(this.outcome, 'id')) {
                this.DetailView()
              }
            } else {
              Row({ space: VSpace.md }) {
                Column() {
                  Segment({ labels: ['进行中', '已归档'], selected: this.archived ? '已归档' : '进行中',
                    choose: (area: string) => { this.archived = area === '已归档' } })
                }.layoutWeight(1).constraintSize({ maxWidth: 320 })
                VAction({ label: '新建线程', tap: () => this.beginEdit({}) })
              }.width('100%').justifyContent(FlexAlign.SpaceBetween)
              if (!this.phase.loading && !this.phase.loadError && !this.list().length) {
                Caption({ label: this.archived ? '没有已归档的线程' : '新建线程，把相关的任务、习惯和资料放在一起。' })
              }
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.list(), (row: Obj) => {
                  Column() {
                    this.Overview(row)
                  }.width(this.paneWidth >= 560 ? '50%' : '100%')
                    .padding({ right: this.paneWidth >= 560 ? VSpace.md : 0, bottom: VSpace.md })
                })
              }.width('100%')
            }
          }.width('100%').constraintSize({ maxWidth: this.detail || this.editing ? 760 : 1100 }).alignItems(HorizontalAlign.Start)
            .padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg).enabled(!this.phase.saving)
        }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.editing && !this.phase.saving && !this.attaching)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
  }
}
