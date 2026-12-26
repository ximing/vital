import { LengthMetrics } from '@kit.ArkUI'
import { api, ApiError } from '../../core/Api'
import { TaskNotes } from './Notes'
import { SaveQueue } from './SaveQueue'
import { guard } from '../../core/Guard'
import { Obj, flag, obj, rows, str } from '../../core/Json'
import { Chip, DateField, TaskLine, toggleTask, markTask } from './Controls'
import { editorBody, listPath, PRIORITY, shiftDay, TaskFields, todayIn, versionedPatch } from './Model'

const REPEAT = ['', 'daily', 'weekly', 'monthly', 'yearly', 'weekdays', 'weekends', 'holidays', 'legal_workdays']
const REPEAT_LABEL = ['不重复', '每天', '每周', '每月', '每年', '周一至周五', '周末', '节假日', '法定工作日']
const REMIND = ['none', 'custom', 'due', '5', '15', '30', '60', '1440']
const REMIND_LABEL = ['无', '自定义', '到期', '提前 5 分', '15 分', '30 分', '1 小时', '1 天']
const STATUS = ['todo', 'doing', 'canceled']
const STATUS_LABEL = ['待办', '进行中', '放弃']

@Component
export struct TaskEditor {
  @Prop entityId: string
  @Prop paneWidth: number
  @Prop initialTitle: string = ''
  @Prop @Watch('syncRelated') revision: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State private task: Obj = {}
  @State @Watch('edited') private form: TaskFields = new TaskFields({}, 'UTC')
  @State private lists: Obj[] = []
  @State private tags: Obj[] = []
  @State private threads: Obj[] = []
  @State private children: Obj[] = []
  @State private proposals: Obj[] = []
  @State private agentStatus: string = ''
  @State private tagName: string = ''
  @State private subTitle: string = ''
  @State private error: string = ''
  @State private ready: boolean = false
  @State private busy: boolean = false
  @State private writing: boolean = false
  @State private savedOnce: boolean = false
  @State private conflict: boolean = false
  @State private saveError: string = ''
  @State private pending: boolean = false
  private baseline: string = ''
  private queue: SaveQueue = new SaveQueue(() => this.writeDraft())
  private accepting: boolean = false
  private poll: number = -1
  private generation: number = 0
  private closed: boolean = false

  aboutToAppear(): void {
    this.closed = false
    guard.set('task', this.entityId, () => this.checkLeave(), () => this.flush())
    this.load()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.generation++
    clearTimeout(this.poll)
    this.queue.stop()
    guard.clear('task', this.entityId)
  }

  private changed(): boolean {
    return this.baseline !== JSON.stringify(this.form)
  }

  private edited(): void {
    if (this.accepting || !this.ready || !this.entityId || this.closed) return
    this.pending = this.changed() || this.writing
    if (this.conflict) return
    this.saveError = ''
    // Also schedule a reversion typed during a pending PATCH.
    if (this.pending) this.queue.edit()
  }

  private async writeDraft(): Promise<void> {
    if (this.closed || !this.ready || !this.entityId) return
    if (this.conflict) throw new Error('请先处理其他设备的修改')
    if (!this.changed()) {
      this.pending = false
      this.saveError = ''
      return
    }
    const snapshot = JSON.stringify(this.form)
    this.writing = true
    this.saveError = ''
    try {
      const patch = editorBody(this.form, this.task, JSON.parse(this.baseline) as TaskFields)
      if (Object.keys(patch).length) {
        const saved = await api.patch('/tasks/' + this.entityId, versionedPatch(this.task, patch))
        if (this.closed) return
        this.task = saved
      }
      // The user may have continued typing. Never replace newer input with this response.
      this.baseline = snapshot
      this.savedOnce = true
      this.pending = this.changed()
    } catch (err) {
      if (!this.closed) {
        this.conflict = (err as ApiError).status === 409
        this.saveError = this.conflict ? '任务已在其他地方修改，本机草稿仍保留。' : (err as Error).message
      }
      throw err as Error
    } finally {
      this.writing = false
    }
  }

  private async flush(): Promise<void> {
    if (!this.closed && this.ready && this.entityId) await this.queue.flush()
  }

  private async checkLeave(): Promise<boolean> {
    if (!this.ready) return true
    if (this.busy) return false
    this.busy = true
    try {
      await this.flush()
    } catch {
      // Wait for the explicit decision below before discarding failed submissions.
    } finally {
      this.busy = false
    }
    if (!this.changed() && !this.conflict && !this.subTitle.trim() && !this.tagName.trim()) return true
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '有未保存的改动',
        message: this.saveError || '离开会丢弃未提交的输入。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃改动', action: () => {
          // A list action may verify the same guard again before it closes a split editor.
          this.accepting = true
          this.form = JSON.parse(this.baseline) as TaskFields
          this.accepting = false
          this.tagName = ''
          this.subTitle = ''
          this.saveError = ''
          this.pending = false
          this.conflict = false
          resolve(true)
        } },
        cancel: () => resolve(false)
      })
    })
  }

  private adopt(row: Obj): void {
    this.accepting = true
    this.task = row
    this.form = new TaskFields(row, str(api.user, 'timezone', 'UTC'))
    this.baseline = JSON.stringify(this.form)
    this.saveError = ''
    this.conflict = false
    this.pending = false
    this.accepting = false
  }

  private resolve(reapply: boolean): void {
    this.getUIContext().showAlertDialog({
      title: reapply ? '应用本机修改？' : '重新加载任务？',
      message: reapply ? '只覆盖本机改过的字段，其余字段沿用最新版本。' : '当前任务的本机修改将被替换。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: reapply ? '确认应用' : '重新加载', action: () => {
        this.execute(async () => {
          const path = '/tasks/' + this.entityId
          const remote = await api.get(path)
          if (this.closed) return
          const changes: Obj = reapply ? editorBody(this.form, this.task, JSON.parse(this.baseline) as TaskFields) : {}
          const next = Object.keys(changes).length ? await api.patch(path, versionedPatch(remote, changes)) : remote
          if (!this.closed) this.adopt(next)
        })
      } }
    })
  }

  private async load(): Promise<void> {
    this.error = ''
    try {
      const result = await Promise.all([api.get('/lists'), api.get('/tags'), this.entityId ?
        api.get('/tasks/' + this.entityId) : Promise.resolve<Obj>({})])
      if (this.closed) return
      this.lists = rows(result[0]).filter((row: Obj) => str(row, 'kind') !== 'smart' && !flag(row, 'isArchived'))
      this.tags = rows(result[1])
      this.accepting = true
      this.task = result[2]
      this.form = new TaskFields(this.task, str(api.user, 'timezone', 'UTC'))
      if (!this.entityId) {
        const inbox = this.lists.find((row: Obj) => str(row, 'kind') === 'inbox')
        if (inbox) this.form.listId = str(inbox, 'id')
        this.form.due = todayIn(this.form.zone) + 'T09:00'
      }
      this.baseline = JSON.stringify(this.form)
      if (!this.entityId && this.initialTitle) this.form.title = this.initialTitle
      this.accepting = false
      this.saveError = ''
      this.conflict = false
      this.pending = false
      this.ready = true
      this.syncRelated()
    } catch (err) {
      this.error = (err as Error).message
    }
  }

  private async syncRelated(): Promise<void> {
    if (!this.ready || this.closed) return
    // Refresh side data independently from the draft being edited.
    clearTimeout(this.poll)
    const seq = ++this.generation
    if (this.entityId && !this.busy && !this.writing && !this.conflict && !this.changed()) {
      // A list action or another device may have revised the task while a split editor is visible.
      const seen = str(this.task, 'updatedAt')
      api.get('/tasks/' + this.entityId).then((current: Obj) => {
        if (this.closed || seq !== this.generation || this.busy || this.writing || this.conflict ||
          this.changed() || str(this.task, 'updatedAt') !== seen || str(current, 'updatedAt') === seen) return
        this.adopt(current)
      }).catch((err: Error) => {
        if (!this.closed && seq === this.generation && err instanceof ApiError && err.status === 404) {
          this.error = '该任务已删除'
        }
      })
    }
    try {
      const threads = await api.get('/outcomes?status=open')
      if (seq === this.generation) this.threads = rows(threads)
    } catch {
      // Thread association is optional.
    }
    if (!this.entityId || this.generation !== seq) return
    const id = this.entityId
    if (!str(this.task, 'parentId')) {
      try {
        const page = await api.get(listPath(str(this.task, 'listId')))
        if (seq === this.generation) this.children = rows(page).filter((item: Obj) => str(item, 'parentId') === id)
      } catch (err) {
        if (seq === this.generation) this.error = (err as Error).message
      }
    }
    if (seq !== this.generation) return
    try {
      const result = await Promise.all([api.get('/tasks/' + id + '/draft'),
        api.get('/agent/actions?targetType=task&targetId=' + id + '&feedback=pending')])
      if (seq !== this.generation) return
      this.agentStatus = str(result[0], 'status')
      const proposals = rows(result[1]).filter((item: Obj) => str(item, 'actionType') === 'task.decompose')
      const proposal = obj(result[0], 'action')
      if (str(proposal, 'id')) proposals.unshift(proposal)
      this.proposals = proposals
      if (this.agentStatus === 'queued') this.poll = setTimeout(() => this.syncRelated(), 4500)
    } catch {
      if (seq === this.generation) this.agentStatus = 'failed'
    }
  }

  private async execute(work: () => Promise<void>, finish: boolean = false): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      await work()
      if (finish && !this.closed) {
        this.ready = false
        this.busy = false
        this.back()
      }
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private async addTag(): Promise<void> {
    const name = this.tagName.trim()
    if (!name) return
    let tag = this.tags.find((row: Obj) => str(row, 'name').toLowerCase() === name.toLowerCase())
    if (!tag) {
      tag = await api.post('/tags', { name: name })
      this.tags = this.tags.concat([tag])
    }
    const id = str(tag, 'id')
    if (!this.form.tagIds.includes(id)) this.form.tagIds = this.form.tagIds.concat([id])
    this.tagName = ''
  }

  private async addChild(): Promise<void> {
    if (!this.subTitle.trim() || !this.entityId) return
    await this.flush()
    const child = await api.post('/tasks', {
      title: this.subTitle.trim(), parentId: this.entityId, listId: str(this.task, 'listId')
    })
    this.children = this.children.concat([child])
    this.subTitle = ''
  }

  private async save(): Promise<void> {
    if (this.subTitle.trim() || this.tagName.trim()) throw new Error('请先添加或清空未提交的子任务和标签')
    if (this.entityId) {
      await this.flush()
      return
    }
    await api.post('/tasks', editorBody(this.form, this.task))
    markTask('createdTask')
    this.baseline = JSON.stringify(this.form)
  }

  private confirmDelete(): void {
    this.getUIContext().showAlertDialog({
      title: '删除任务？',
      message: str(this.task, 'title'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除',
        action: () => this.execute(async () => { await this.flush(); await api.del('/tasks/' + this.entityId) }, true)
      }
    })
  }

  private async settle(action: Obj, feedback: string): Promise<void> {
    if (feedback === 'accepted') await this.save()
    await api.post('/agent/actions/' + str(action, 'id') + '/feedback', { feedback: feedback })
    if (feedback === 'accepted') await this.load()
    else this.syncRelated()
  }

  private retime(day: string): void {
    if (!this.form.due) this.form.allDay = true
    this.form.due = day + (this.form.due.slice(10) || 'T09:00')
    this.form.start = ''
  }

  private changeDue(stamp: string): void {
    this.form.due = stamp
    if (stamp) return
    this.form.repeat = ''
    if (this.form.reminder !== 'custom') this.form.reminder = 'none'
  }

  private switchAllDay(): void {
    this.form.allDay = !this.form.allDay
    if (this.form.allDay) return
    if (this.form.due.endsWith('T00:00')) this.form.due = this.form.due.slice(0, 10) + 'T09:00'
    if (this.form.start.endsWith('T00:00')) this.form.start = this.form.start.slice(0, 10) + 'T09:00'
  }

  @Builder
  caption(text: string) {
    Text(text).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted')).margin({ top: 8 })
  }

  @Builder
  basics() {
    TextArea({ text: this.form.title, placeholder: '任务标题' })
      .fontColor($r('app.color.ink')).fontSize(20).fontWeight(FontWeight.Medium)
      .backgroundColor($r('app.color.elevated')).constraintSize({ minHeight: 48 }).maxLength(500).maxLines(5).onChange((s: string) => this.form.title = s)
      .onBlur(() => { this.flush().catch(() => {}) })
    TaskNotes({ value: this.form.notes, editorId: 'task-notes-' + this.entityId, paneWidth: this.paneWidth,
      change: (s: string) => { this.form.notes = s }, commit: () => { this.flush().catch(() => {}) } })
    if (this.form.status !== 'done') {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(STATUS, (value: string, index: number) => {
          Chip({ label: STATUS_LABEL[index], active: value === this.form.status, tap: () => this.form.status = value })
        })
        if (!str(this.task, 'parentId')) {
          Chip({ label: '置顶', active: this.form.pinned, tap: () => this.form.pinned = !this.form.pinned })
        }
      }
    }
    this.caption('优先级')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      ForEach(PRIORITY, (label: string, index: number) => {
        Chip({ label: label, active: this.form.priority === index, tap: () => this.form.priority = index })
      })
    }
    Row({ space: 12 }) {
      Text('预计用时').fontSize(14).fontColor($r('app.color.muted'))
      TextInput({ text: this.form.estimate, placeholder: '分钟' }).type(InputType.Number)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface')).maxLength(6)
        .height(48).layoutWeight(1).onChange((s: string) => this.form.estimate = s)
    }
  }

  @Builder
  schedule() {
    this.caption('时间  ·  ' + this.form.zone)
    if (str(this.task, 'calendarKey')) {
      Text('来自系统日历，请在日历中调整时间。').fontColor($r('app.color.muted')).fontSize(14)
    } else {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        Chip({ label: '全天', active: this.form.allDay, tap: () => this.switchAllDay() })
        Chip({ label: '今天', tap: () => this.retime(todayIn(this.form.zone)) })
        Chip({ label: '明天', tap: () => this.retime(shiftDay(todayIn(this.form.zone), 1)) })
        Chip({ label: '不安排', tap: () => {
          this.form.start = ''
          this.changeDue('')
          this.form.allDay = true
        } })
      }
      DateField({ label: '开始', stamp: this.form.start, dayOnly: this.form.allDay,
        fallback: this.form.due.slice(0, 10) || todayIn(this.form.zone), change: (s: string) => this.form.start = s })
      DateField({ label: '截止', stamp: this.form.due, dayOnly: this.form.allDay,
        fallback: this.form.start.slice(0, 10) || todayIn(this.form.zone), change: (s: string) => this.changeDue(s) })
      this.caption('提醒')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.form.due ? REMIND : REMIND.slice(0, 2), (value: string, i: number) => {
          Chip({ label: REMIND_LABEL[i], active: this.form.reminder === value, tap: () => {
            this.form.reminder = value
            if (value === 'custom' && !this.form.remindAt) {
              this.form.remindAt = this.form.due || todayIn(this.form.zone) + 'T09:00'
            }
          } })
        })
      }
      if (this.form.reminder === 'custom') {
        DateField({ label: '时间', stamp: this.form.remindAt, dayOnly: false,
          fallback: todayIn(this.form.zone), change: (s: string) => this.form.remindAt = s })
      }
      if (this.form.due || this.form.repeat) {
        this.caption('重复')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          ForEach(REPEAT, (value: string, i: number) => {
            Chip({ label: REPEAT_LABEL[i], active: this.form.repeat === value, tap: () => this.form.repeat = value })
          })
        }
        if (this.form.repeat === 'custom') {
          Text(str(this.task, 'recurrence')).fontSize(12).fontColor($r('app.color.muted'))
        }
      }
    }
  }

  @Builder
  associations() {
    if (!str(this.task, 'parentId')) {
      this.caption('所在清单')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.lists, (list: Obj) => {
          Chip({ label: str(list, 'name'), active: this.form.listId === str(list, 'id'),
            tap: () => this.form.listId = str(list, 'id') })
        })
      }
    }
    this.caption('所属线程')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      Chip({ label: '无', active: !this.form.outcomeId, tap: () => {
        this.form.outcomeId = ''
        this.form.isMilestone = false
      } })
      ForEach(this.threads, (item: Obj) => {
        Chip({ label: str(item, 'name'), active: this.form.outcomeId === str(item, 'id'),
          tap: () => this.form.outcomeId = str(item, 'id') })
      })
      if (this.entityId && this.form.outcomeId) {
        Chip({ label: '里程碑', active: this.form.isMilestone, tap: () => this.form.isMilestone = !this.form.isMilestone })
      }
    }
    this.caption('标签')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      ForEach(this.tags, (tag: Obj) => {
        Chip({ label: '#' + str(tag, 'name'), active: this.form.tagIds.includes(str(tag, 'id')), tap: () => {
          const id = str(tag, 'id')
          this.form.tagIds = this.form.tagIds.includes(id)
            ? this.form.tagIds.filter((item: string) => item !== id) : this.form.tagIds.concat([id])
        } })
      })
    }
    Row({ space: 8 }) {
      TextInput({ text: this.tagName, placeholder: '新标签' }).height(48).maxLength(40)
        .layoutWeight(1).fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface'))
        .onChange((s: string) => this.tagName = s).onSubmit(() => this.execute(() => this.addTag()))
      Chip({ label: '添加', tap: () => this.execute(() => this.addTag()) })
    }
  }

  @Builder
  related() {
    if (!str(this.task, 'parentId')) {
      this.caption('子任务')
      ForEach(this.children, (child: Obj) => {
        TaskLine({ task: child, zone: this.form.zone, open: (id: string) => this.go('task', id),
          check: (row: Obj) => this.execute(async () => {
            await toggleTask(row)
            this.syncRelated()
          }) })
      })
      Row({ space: 8 }) {
        TextInput({ text: this.subTitle, placeholder: '添加子任务' }).height(48).maxLength(500).layoutWeight(1)
          .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface'))
          .onChange((s: string) => this.subTitle = s).onSubmit(() => this.execute(() => this.addChild()))
        Chip({ label: '创建', tap: () => this.execute(() => this.addChild()) })
      }
    }
    if (this.form.status === 'todo' || this.form.status === 'doing') {
      this.caption('智能助手')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        Chip({ label: '允许代拟计划', active: this.form.delegable, tap: () => this.form.delegable = !this.form.delegable })
        if (this.agentStatus === 'queued') {
          Text('起草中…').fontColor($r('app.color.muted'))
        } else if (this.agentStatus !== 'pending') {
          Chip({ label: this.agentStatus === 'failed' ? '重新起草' : '起草计划', tap: () => this.execute(async () => {
            await this.save()
            const result = await api.post('/tasks/' + this.entityId + '/draft', {})
            this.agentStatus = str(result, 'status')
            this.syncRelated()
          }) })
        }
      }
      ForEach(this.proposals, (action: Obj) => {
        Column({ space: 8 }) {
          Text(str(obj(action, 'payload'), 'draft') || str(action, 'payloadSummary', '建议子任务'))
            .fontSize(15).fontColor($r('app.color.ink'))
          ForEach(rows(obj(action, 'payload'), 'subtasks'), (item: Obj) => {
            Text('· ' + str(item, 'title')).fontSize(14).fontColor($r('app.color.muted'))
          })
          Row({ space: 8 }) {
            Chip({ label: '采纳', active: true, tap: () => this.execute(() => this.settle(action, 'accepted')) })
            Chip({ label: '忽略', tap: () => this.execute(() => this.settle(action, 'dismissed')) })
          }
        }.width('100%').padding(14).alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.accentSoft')).borderRadius(14)
      })
    }
    Chip({ label: '删除任务', danger: true, tap: () => this.confirmDelete() })
  }

  build() {
    Column({ space: 8 }) {
      if (this.ready) {
        Scroll() {
          Column({ space: 10 }) {
            this.basics()
            this.schedule()
            this.associations()
            if (this.entityId) {
              this.related()
            }
          }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 16, right: 16, top: 8, bottom: 24 })
        }.layoutWeight(1).width('100%').enabled(!this.busy)
      } else if (!this.error) {
        LoadingProgress().color($r('app.color.accent')).width(40)
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.danger')).padding(8)
        if (!this.ready) {
          Chip({ label: '重试', tap: () => this.load() })
        }
      }
      if (this.ready && this.entityId) {
        if (this.saveError) {
          Text(this.saveError).fontSize(14).fontColor($r('app.color.danger')).padding({ left: 16, right: 16 })
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center,
            space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(4) } }) {
            if (this.conflict) {
              Chip({ label: '重新加载', tap: () => this.resolve(false) })
              Chip({ label: '应用本机修改', active: true, tap: () => this.resolve(true) })
            } else {
              Chip({ label: '重试保存', active: true, tap: () => { this.flush().catch(() => {}) } })
            }
          }.width('100%').enabled(!this.busy)
        } else {
          Text(this.writing ? '正在保存…' : this.pending ? '等待保存' : this.savedOnce ? '已自动保存' : '修改后自动保存')
            .fontSize(13).fontColor($r('app.color.muted'))
        }
      }
      if (this.ready && !this.conflict) {
        Row({ space: 8 }) {
          if (this.entityId && this.form.status !== 'canceled') {
            Chip({ label: this.form.status === 'done' ? '重新打开' : '完成任务', tap: () => this.execute(async () => {
              await this.save()
              await toggleTask(this.task)
            }, true) })
          }
          Button(this.busy ? '处理中…' : (this.entityId ? '完成编辑' : '新建任务')).height(48)
            .backgroundColor($r('app.color.accent')).fontColor($r('app.color.onAccent')).layoutWeight(1)
            .onClick(() => this.execute(() => this.save(), true))
        }.padding({ left: 16, right: 16, bottom: 12 }).enabled(!this.busy)
      }
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
