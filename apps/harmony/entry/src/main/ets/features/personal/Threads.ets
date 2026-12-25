import { api } from '../../core/Api'
import { Obj, str, num, flag, obj, rows } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Action, Caption, Heading, InputLine, Feedback, RequestState, confirmChange, stamp } from './Controls'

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
  @State taskTitle: string = ''
  @State attaching: boolean = false
  @State query: string = ''
  @State candidates: Obj[] = []
  @State names: Obj[] = []
  private scroll: Scroller = new Scroller()

  aboutToAppear(): void {
    guard.set(this.detail ? 'thread' : 'threads', this.entity, () => {
      const changed = this.editing && this.title !== str(this.outcome, 'name')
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
    })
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

  private saveName(): void {
    this.phase.save(async () => {
      const name = this.title.trim()
      if (!name) throw new Error('请填写线程名称')
      if (this.detail) await api.patch('/outcomes/' + this.entity, { name: name })
      else await api.post('/outcomes', { name: name })
      this.editing = false
      this.archived = false
      this.title = ''
    })
  }

  private toggleTask(task: Obj): void {
    this.phase.save(async () => {
      const path = '/tasks/' + str(task, 'id')
      const completion = str(task, 'completionId')
      if (str(task, 'status') !== 'done') await api.post(path + '/complete', {})
      else if (completion) await api.post(path + '/uncomplete', { completionId: completion })
      else await api.patch(path, { status: 'todo' })
    })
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
    })
  }

  private taskRows(done: boolean): Obj[] {
    return rows(this.data, 'tasks').filter((item: Obj) => {
      const status = str(item, 'status')
      return done ? status === 'done' : status === 'todo' || status === 'doing'
    })
  }

  private pickMaterial(): void {
    this.phase.save(async () => {
      const results = await Promise.all([api.get('/inbox?limit=50'), api.get('/outcomes')])
      this.candidates = rows(results[0]).filter((item: Obj) => !str(item, 'deletedAt') &&
        str(item, 'status') !== 'converted' && str(item, 'outcomeId') !== this.entity)
      this.names = rows(results[1])
      this.query = ''
      this.attaching = true
      this.scroll.scrollEdge(Edge.Top)
    }, '')
  }

  private filterMaterials(): Obj[] {
    return this.candidates.filter((item: Obj) => str(item, 'title').toLowerCase().includes(this.query.trim().toLowerCase()))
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
    Flex({ wrap: FlexWrap.Wrap }) {
      if (this.detail) {
        Action({ label: '改名', tap: () => { this.title = str(row, 'name'); this.editing = true } })
        Action({
          label: '刷新建议',
          tap: () => {
            this.phase.save(async () => { await api.post('/outcomes/' + this.entity + '/refresh') }, '已请求更新')
          }
        })
      }
      Action({ label: str(row, 'status') === 'open' ? '归档' : '重新打开', tap: () => this.toggle(row) })
      if (str(row, 'createdBy') === 'agent' && Date.parse(str(row, 'undoUntil')) > Date.now()) {
        Action({
          label: '撤销创建',
          tap: () => {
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
          active: false,
          danger: true
        })
      }
    }
  }

  @Builder
  Editor() {
    InputLine({ label: '线程名称', value: this.title, write: (v: string) => { this.title = v } })
    Row() {
      Action({ label: '保存', tap: () => this.saveName(), active: true })
      Action({ label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
    }
  }

  @Builder
  Overview(row: Obj) {
    Column({ space: 9 }) {
      Column({ space: 7 }) {
        Heading({ label: str(row, 'name') })
        Caption({ label: signal(row) + '  ·  ' + summary(row) })
        if (str(row, 'agentState') === 'pending') {
          Caption({ label: '助手正在整理进展…' })
        } else if (str(row, 'agentHeadline') || str(row, 'ruleNextStep')) {
          Text(str(row, 'agentHeadline') || str(row, 'ruleNextStep')).fontSize(15).lineHeight(23)
            .fontColor($r('app.color.deep'))
        }
        if (num(row, 'milestoneTotal')) {
          Caption({ label: '里程碑  ' + num(row, 'milestoneDone') + ' / ' + num(row, 'milestoneTotal') })
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
        .onClick(() => { if (!this.detail) this.go('thread', str(row, 'id')) })
      this.Controls(row)
    }.width('100%').padding(16).backgroundColor($r('app.color.surface')).borderRadius(18)
  }

  @Builder
  AttachList() {
    Action({ label: '取消关联选择', tap: () => { this.attaching = false } })
    InputLine({ label: '在最近 50 条收集中搜索', value: this.query, write: (v: string) => { this.query = v } })
    if (!this.filterMaterials().length) {
      Caption({ label: '没有可关联的资料' })
    }
    ForEach(this.filterMaterials(), (item: Obj) => {
      Row({ space: 10 }) {
        Text(str(item, 'title')).layoutWeight(1).fontColor($r('app.color.ink'))
        Action({ label: '关联', tap: () => this.attach(item, false) })
      }.width('100%').padding(12).backgroundColor($r('app.color.surface')).borderRadius(14)
    })
  }

  @Builder
  TaskList(done: boolean) {
    if (this.taskRows(done).length) {
      Heading({ label: done ? '已完成' : '待办' })
      ForEach(this.taskRows(done), (item: Obj) => {
        Row({ space: 8 }) {
          Action({ label: done ? '重开' : '完成', tap: () => this.toggleTask(item) })
          Text((flag(item, 'isMilestone') ? '里程碑 · ' : '') + str(item, 'title')).fontSize(16)
            .fontColor(done ? $r('app.color.muted') : $r('app.color.ink'))
            .decoration({ type: done ? TextDecorationType.LineThrough : TextDecorationType.None })
            .layoutWeight(1).onClick(() => this.go('task', str(item, 'id')))
        }.width('100%').padding(10).backgroundColor($r('app.color.surface')).borderRadius(14)
      })
    }
  }

  @Builder
  DetailView() {
    if (this.editing) {
      this.Editor()
    }
    ForEach([this.outcome], (row: Obj) => {
      this.Overview(row)
    })
    if (str(this.outcome, 'agentSuggestion')) {
      Caption({ label: str(this.outcome, 'agentSuggestion') })
    }
    Row({ space: 8 }) {
      Column() {
        InputLine({
          label: '添加到此线程',
          value: this.taskTitle,
          write: (v: string) => { this.taskTitle = v },
          limit: 500
        })
      }.layoutWeight(1)
      Action({ label: '新建任务', tap: () => this.createTask(), active: true })
    }.width('100%')
    this.TaskList(false)
    if (rows(this.data, 'habits').length) {
      Heading({ label: '关联习惯' })
      ForEach(rows(this.data, 'habits'), (h: Obj) => {
        Row() {
          Text(str(h, 'name')).fontColor($r('app.color.ink')).layoutWeight(1)
          Caption({ label: num(h, 'todayDone') + ' / ' + (num(h, 'targetCount') || num(h, 'todayTotal') || 1) })
        }.padding(12).backgroundColor($r('app.color.surface')).borderRadius(12).width('100%')
          .onClick(() => this.go('habits', str(h, 'id')))
      })
    }
    Row() {
      Heading({ label: '资料' })
      Blank()
      Action({ label: '关联收集箱', tap: () => this.pickMaterial() })
    }.width('100%')
    ForEach(rows(this.data, 'materials'), (item: Obj) => {
      Row({ space: 10 }) {
        Text(str(item, 'title')).fontColor($r('app.color.ink')).layoutWeight(1)
          .onClick(() => this.go('article', str(item, 'id')))
        Action({ label: '解除', tap: () => this.attach(item, true) })
      }.width('100%').padding(12).backgroundColor($r('app.color.surface')).borderRadius(14)
    })
    this.TaskList(true)
    if (rows(this.data, 'agentActions').length) {
      Heading({ label: '助手活动' })
      ForEach(rows(this.data, 'agentActions'), (item: Obj) => {
        Caption({ label: stamp(str(item, 'createdAt')) + '  ' + str(item, 'payloadSummary') })
      })
    }
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll(this.scroll) {
        Column({ space: 14 }) {
          if (this.attaching) {
            this.AttachList()
          } else if (this.detail) {
            if (str(this.outcome, 'id')) {
              this.DetailView()
            }
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              Action({ label: '进行中', tap: () => { this.archived = false }, active: !this.archived })
              Action({ label: '已归档', tap: () => { this.archived = true }, active: this.archived })
              Action({ label: '新建线程', tap: () => { this.title = ''; this.editing = true } })
            }
            if (this.editing) {
              this.Editor()
            }
            if (!this.phase.loading && !this.phase.loadError && !this.list().length) {
              Caption({ label: this.archived ? '没有已归档的线程' : '新建线程，把相关的任务、习惯和资料放在一起。' })
            }
            ForEach(this.list(), (row: Obj) => {
              this.Overview(row)
            })
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).alignItems(HorizontalAlign.Start)
          .padding(14).enabled(!this.phase.saving)
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%')
  }
}
