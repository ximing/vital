import { DraftFile } from '../../core/Drafts'
import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VSegmentMetrics } from '../../design/Tokens'
import { VAction, VIconButton, VSegment, VSectionHeader } from '../../design/Controls'
import { vToast } from '../../design/Feedback'
import { VCalendarSheet } from '../../design/CalendarSheet'
import { LengthMetrics } from '@kit.ArkUI'
import { api, ApiError } from '../../core/Api'
import { taskWrites } from '../../core/TaskWrites'
import { visionOcr } from '../../core/VisionOcr'
import { AiNotice } from '../AiNotice'
import { TaskNotes } from './Notes'
import { SaveQueue } from './SaveQueue'
import { guard } from '../../core/Guard'
import { Obj, flag, num, obj, rows, str } from '../../core/Json'
import { DateField, TaskLine, toggleTask, markTask } from './Controls'
import { calendarHint, canDraft, cloneTaskFields, editorBody, listPath, localStamp, newTaskFields, newerVersion, onlyTitleChanged, PRIORITY, shiftDay, TaskFields, taskFieldsEqual, todayIn, versionedPatch } from './Model'

const REPEAT = ['', 'daily', 'weekly', 'monthly', 'yearly', 'weekdays', 'weekends', 'holidays', 'legal_workdays']
const REPEAT_LABEL = ['不重复', '每天', '每周', '每月', '每年', '周一至周五', '周末', '节假日', '法定工作日']
const REMIND = ['none', 'custom', 'due', '5', '15', '30', '60', '1440']
const REMIND_LABEL = ['无', '自定义', '到期', '提前 5 分钟', '提前 15 分钟', '提前 30 分钟', '提前 1 小时', '提前 1 天']
const STATUS = ['todo', 'doing', 'canceled']
const STATUS_LABEL = ['待办', '进行中', '放弃']

@Component
export struct TaskEditor {
  @Prop pageKey: number = 0
  @Prop draftTab: string = ''
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop entityId: string
  @Prop paneWidth: number
  @Prop initialTitle: string = ''
  @Prop initialList: string = ''
  @Prop initialDay: string = ''
  @Prop @Watch('syncVisible') revision: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State private task: Obj = {}
  @State @Watch('edited') private form: TaskFields = new TaskFields({}, 'UTC')
  @State private lists: Obj[] = []
  @State private tags: Obj[] = []
  @State private threads: Obj[] = []
  @State private children: Obj[] = []
  @State private parentTitle: string = ''
  @State private childCursor: string = ''
  @State private loadingChildren: boolean = false
  private childList: string = ''
  private childRequest: number = 0
  private childPages: number = 1
  @State private proposals: Obj[] = []
  @State private agentStatus: string = ''
  @State @Watch('stageDraft') private tagName: string = ''
  @State @Watch('stageDraft') private subTitle: string = ''
  @State private error: string = ''
  @State private ready: boolean = false
  @State private busy: boolean = false
  @State private writing: boolean = false
  @State private savedOnce: boolean = false
  @State private savedAt: string = ''
  @State private conflict: boolean = false
  @State private saveError: string = ''
  @State private pending: boolean = false
  @State private quickScheduleOpen: boolean = false
  @State private calendarSheetOpen: boolean = false
  @State private tagEditorOpen: boolean = false
  @State private scanningOcr: boolean = false
  private baselineFields: TaskFields = new TaskFields({}, 'UTC')
  private queue: SaveQueue = new SaveQueue(() => this.writeDraft())
  private unsubWrites: () => void = () => {}
  private accepting: boolean = false
  private poll: number = -1
  private generation: number = 0
  private closed: boolean = false

  private draft: DraftFile = new DraftFile()
  private baseVersion: string = ''
  private missedRelated: boolean = false

  private stageDraft(): void {
    if (!this.ready || this.closed || this.accepting) return
    this.draft.edit((): Obj | null => {
      if (!this.changed() && !this.writing && !this.tagName && !this.subTitle) return null
      return { form: this.form, baseline: this.baselineFields, version: this.baseVersion,
        tagName: this.tagName, subTitle: this.subTitle }
    })
  }

  private offerDraft(): void {
    if (!this.paneActive || !this.ready || this.closed) return
    this.draft.offer(this.getUIContext(), (saved: Obj) => {
      const recovered = cloneTaskFields(saved.form as TaskFields)
      const base = cloneTaskFields(saved.baseline as TaskFields)
      const version = str(saved, 'version')
      this.accepting = true
      this.tagName = str(saved, 'tagName')
      this.subTitle = str(saved, 'subTitle')
      if (!taskFieldsEqual(recovered, this.form)) {
        this.form = recovered
        if (this.entityId && version !== str(this.task, 'updatedAt')) {
          this.baselineFields = base
          this.baseVersion = version
          this.conflict = true
          this.saveError = '任务版本已变化，请核对后选择应用或重新加载。'
        }
      }
      this.accepting = false
      this.edited()
    })
  }

  private onPaneActive(): void {
    if (!this.paneActive) {
      clearTimeout(this.poll)
      if (this.agentStatus === 'queued') this.missedRelated = true
      return
    }
    this.offerDraft()
    this.onExternalTaskWrite()
    if (this.missedRelated) this.syncRelated(true)
  }

  aboutToAppear(): void {
    this.draft.open(this.draftTab, 'task', this.entityId)
    this.closed = false
    guard.set('task', this.entityId, () => this.checkLeave(), () => this.flush(), this.pageKey)
    this.unsubWrites = taskWrites.subscribe(() => this.onExternalTaskWrite())
    this.load()
  }

  aboutToDisappear(): void {
    this.draft.close()
    this.closed = true
    this.generation++
    clearTimeout(this.poll)
    this.queue.stop()
    this.unsubWrites()
    this.unsubWrites = () => {}
    guard.clear('task', this.entityId, this.pageKey)
  }

  private onExternalTaskWrite(): void {
    if (!this.paneActive || this.closed || !this.ready) return
    if (this.entityId && !this.writing && !this.conflict && !this.changed()) {
      const overlaid = taskWrites.overlay(this.task)
      if (!str(overlaid, 'deletedAt') && (
        str(overlaid, 'status') !== str(this.task, 'status') ||
        flag(overlaid, 'pinned') !== flag(this.task, 'pinned') ||
        num(overlaid, 'priority', 3) !== num(this.task, 'priority', 3) ||
        str(overlaid, 'dueAt') !== str(this.task, 'dueAt') ||
        str(overlaid, 'startAt') !== str(this.task, 'startAt') ||
        str(overlaid, 'title') !== str(this.task, 'title')
      )) {
        this.adopt(overlaid)
      }
    }
    if (this.children.length > 0) {
      let childChanged = false
      const nextChildren = this.children
        .map((child: Obj) => {
          const overlaid = taskWrites.overlay(child)
          if (overlaid !== child) childChanged = true
          return overlaid
        })
        .filter((child: Obj) => !str(child, 'deletedAt'))
      if (childChanged || nextChildren.length !== this.children.length) {
        this.children = nextChildren
      }
    }
  }

  private changed(): boolean {
    return !taskFieldsEqual(this.baselineFields, this.form)
  }

  private edited(): void {
    this.stageDraft()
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
    if (!this.form.title.trim()) {
      this.saveError = '任务标题不能为空，请输入标题或离开自动恢复原标题'
      this.pending = true
      return
    }
    const snapshot = cloneTaskFields(this.form)
    const wasDraftable = canDraft(this.task)
    this.writing = true
    this.saveError = ''
    try {
      const patch = editorBody(this.form, this.task, this.baselineFields)
      if (Object.keys(patch).length) {
        const saved = await api.patch('/tasks/' + this.entityId, versionedPatch(this.task, patch))
        if (this.closed) return
        this.task = saved
      }
      // The user may have continued typing. Never replace newer input with this response.
      this.baseVersion = str(this.task, 'updatedAt')
      this.baselineFields = snapshot
      this.savedOnce = true
      this.savedAt = localStamp(new Date().toISOString(), this.form.zone).slice(11)
      this.pending = this.changed()
      if (wasDraftable !== canDraft(this.task)) this.syncRelated()
    } catch (err) {
      if (!this.closed) {
        this.conflict = (err as ApiError).status === 409
        this.saveError = this.conflict ? '任务已在其他地方修改，本机草稿仍保留。' : (err as Error).message
      }
      throw err as Error
    } finally {
      this.writing = false
      this.stageDraft()
      this.draft.flush()
    }
  }

  private async flush(): Promise<void> {
    this.draft.flush()
    if (!this.closed && this.ready && this.entityId) await this.queue.flush()
  }

  private async shortcutSave(): Promise<void> {
    if (!this.ready || this.busy || this.conflict || this.closed) return
    if (!this.entityId) {
      if (!this.form.title.trim()) {
        vToast.error('请输入任务标题')
        return
      }
      await this.execute(async () => {
        await this.save()
        vToast.success('已保存')
      }, true)
      return
    }
    if (!this.form.title.trim()) {
      this.saveError = '任务标题不能为空，请输入标题或离开自动恢复原标题'
      vToast.error('请输入任务标题')
      return
    }
    try {
      await this.flush()
      if (!this.closed && !this.saveError && !this.conflict) {
        vToast.success('已保存')
      }
    } catch {
      // writeDraft records saveError / conflict state.
    }
  }

  private async scanNotesOcr(): Promise<void> {
    if (this.scanningOcr || this.busy || this.closed) return
    this.scanningOcr = true
    try {
      const recognized = await visionOcr.pickAndRecognize()
      if (this.closed || !recognized || !recognized.trim()) return
      const text = recognized.trim()
      const base = this.form.notes.trimEnd()
      const merged = base ? base + '\n\n' + text : text
      this.form.notes = merged.length > 50000 ? merged.slice(0, 50000) : merged
      if (this.entityId) this.queue.edit()
      vToast.success('已插入识别文字')
    } catch (err) {
      if (!this.closed) vToast.error((err as Error).message || '识图失败')
    } finally {
      if (!this.closed) this.scanningOcr = false
    }
  }

  private handleTitleBlur(): void {
    if (this.entityId && !this.form.title.trim()) {
      this.saveError = '任务标题不能为空，请输入标题或离开自动恢复原标题'
      return
    }
    this.flush().catch(() => {})
  }

  private async checkLeave(): Promise<boolean> {
    if (!this.ready) return true
    if (this.busy) return false
    if (this.entityId && !this.form.title.trim() && onlyTitleChanged(this.baselineFields, this.form) &&
      !this.conflict && !this.subTitle.trim() && !this.tagName.trim()) {
      this.accepting = true
      this.form.title = this.baselineFields.title
      this.draft.discard()
      this.accepting = false
      this.saveError = ''
      this.pending = false
      try {
        this.getUIContext().getPromptAction().showToast({ message: '标题不能为空，已恢复原标题' })
      } catch {
        // Ignore toast errors during page transitions.
      }
      return true
    }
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
          this.form = cloneTaskFields(this.baselineFields)
          this.accepting = false
          this.tagName = ''
          this.subTitle = ''
          this.saveError = ''
          this.pending = false
          this.conflict = false
          this.draft.discard()
          resolve(true)
        } },
        cancel: () => resolve(false)
      })
    })
  }

  private adopt(row: Obj): void {
    this.accepting = true
    this.task = row
    this.baseVersion = str(row, 'updatedAt')
    this.form = new TaskFields(row, str(api.user, 'timezone', 'UTC'))
    this.baselineFields = cloneTaskFields(this.form)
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
          const changes: Obj = reapply ? editorBody(this.form, this.task, this.baselineFields) : {}
          const next = Object.keys(changes).length ? await api.patch(path, versionedPatch(remote, changes)) : remote
          if (!this.closed) {
            this.adopt(next)
            this.stageDraft()
            this.draft.flush()
          }
        })
      } }
    })
  }

  private async load(): Promise<void> {
    this.error = ''
    try {
      const result = await Promise.all([api.getShared('/lists'), api.getShared('/tags'), this.entityId ?
        api.get('/tasks/' + this.entityId) : Promise.resolve<Obj>({})])
      if (this.closed) return
      this.lists = rows(result[0]).filter((row: Obj) => str(row, 'kind') !== 'smart' && !flag(row, 'isArchived'))
      this.tags = rows(result[1])
      this.accepting = true
      this.task = this.entityId ? taskWrites.overlay(result[2]) : result[2]
      const zone = str(api.user, 'timezone', 'UTC')
      this.form = this.entityId ? new TaskFields(this.task, zone) :
        newTaskFields(this.lists, zone, this.initialList, this.initialDay, todayIn(zone))
      if (!this.entityId && !this.form.listId) this.error = '原清单不可用，请重新选择清单'
      this.baselineFields = cloneTaskFields(this.form)
      if (!this.entityId && this.initialTitle) this.form.title = this.initialTitle
      this.accepting = false
      this.saveError = ''
      this.conflict = false
      this.pending = false
      this.baseVersion = str(this.task, 'updatedAt')
      this.ready = true
      this.offerDraft()
      this.syncRelated()
    } catch (err) {
      this.error = (err as Error).message
    }
  }

  private syncVisible(): void {
    this.syncRelated(true)
  }

  private async syncRelated(reload: boolean = false): Promise<void> {
    if (!this.ready || this.closed) return
    if (!this.paneActive) {
      this.missedRelated = true
      return
    }
    this.missedRelated = false
    clearTimeout(this.poll)
    const seq = ++this.generation
    if (reload && this.entityId && !this.busy && !this.writing && !this.conflict && !this.changed()) {
      // Refresh the parent before looking up its list. A move in the neighboring
      // pane changes which list contains its children.
      const seen = str(this.task, 'updatedAt')
      try {
        const current = await api.get('/tasks/' + this.entityId)
        if (this.closed || seq !== this.generation) return
        if (!this.busy && !this.writing && !this.conflict && !this.changed() &&
          str(this.task, 'updatedAt') === seen && newerVersion(str(current, 'updatedAt'), seen)) this.adopt(current)
      } catch (err) {
        if (!this.closed && seq === this.generation && err instanceof ApiError && err.status === 404) {
          this.error = '该任务已删除'
        }
      }
    }
    if (this.closed || seq !== this.generation) return
    try {
      const threads = await api.get('/outcomes?status=open')
      if (seq === this.generation) this.threads = rows(threads)
    } catch {
      // Thread association is optional.
    }
    if (!this.entityId || this.generation !== seq) return
    const id = this.entityId
    const parentId = str(this.task, 'parentId')
    if (parentId) {
      try {
        const parent = await api.get('/tasks/' + parentId)
        if (seq === this.generation) this.parentTitle = str(parent, 'title')
      } catch {
        if (seq === this.generation) this.parentTitle = ''
      }
    } else {
      await this.loadChildren(seq, false)
    }
    if (seq !== this.generation) return
    // The draft endpoint rejects non-delegable and closed tasks. Decomposition proposals
    // are independent, so one endpoint being unavailable must not hide the other.
    const draft = canDraft(this.task) ?
      api.get('/tasks/' + id + '/draft').catch((): Obj => ({ status: 'failed' })) : Promise.resolve<Obj>({})
    const actions = api.get('/agent/actions?targetType=task&targetId=' + id + '&feedback=pending')
      .catch((): Obj => ({}))
    const result = await Promise.all([draft, actions])
    if (seq !== this.generation || this.closed) return
    this.agentStatus = str(result[0], 'status')
    const proposals = rows(result[1]).filter((item: Obj) => str(item, 'actionType') === 'task.decompose')
    const proposal = obj(result[0], 'action')
    if (str(proposal, 'id') && canDraft(this.task)) proposals.unshift(proposal)
    this.proposals = proposals
    if (this.paneActive && this.agentStatus === 'queued') this.poll = setTimeout(() => this.syncRelated(), 4500)
  }

  private async loadChildren(seq: number, more: boolean): Promise<void> {
    const list = str(this.task, 'listId')
    if (!list || !this.entityId || this.closed) return
    const request = ++this.childRequest
    const id = this.entityId
    if (list !== this.childList) {
      this.childList = list
      this.childPages = 1
      this.childCursor = ''
      this.children = []
    }
    this.loadingChildren = true
    try {
      const pages = more ? 1 : this.childPages
      let cursor = more ? this.childCursor : ''
      const entries: Obj[] = more ? this.children.slice() : []
      const seen = new Set(entries.map((item: Obj) => str(item, 'id')))
      for (let i = 0; i < pages; i++) {
        const page = await api.get(listPath(list, cursor))
        if (seq !== this.generation || request !== this.childRequest || list !== str(this.task, 'listId')) return
        for (const item of rows(page)) {
          const childId = str(item, 'id')
          if (item.parentId !== id || item.deletedAt || seen.has(childId)) continue
          entries.push(item)
          seen.add(childId)
        }
        cursor = str(page, 'nextCursor')
        if (!cursor) break
      }
      if (more) this.childPages++
      this.children = entries
      this.childCursor = cursor
    } catch (err) {
      if (seq === this.generation && request === this.childRequest) this.error = (err as Error).message
    } finally {
      if (request === this.childRequest) this.loadingChildren = false
    }
  }

  private childLabel(): string {
    if (!this.children.length) return '子任务'
    const done = this.children.filter((row: Obj) => row.status === 'done').length
    return '子任务  ·  ' + done + '/' + this.children.length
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

  // ArkUI uses addChild to register the child components that receive @Prop updates.
  private async createSubtask(): Promise<void> {
    if (!this.subTitle.trim() || !this.entityId) return
    await this.flush()
    const child = await api.post('/tasks', {
      title: this.subTitle.trim(), parentId: this.entityId, listId: str(this.task, 'listId')
    })
    this.childRequest++
    this.loadingChildren = false
    this.children = this.children.filter((row: Obj) => row.id !== child.id).concat([child])
    this.subTitle = ''
  }

  private async save(): Promise<void> {
    if (this.subTitle.trim() || this.tagName.trim()) throw new Error('请先添加或清空未提交的子任务和标签')
    if (this.entityId) {
      if (!this.form.title.trim()) throw new Error('请输入任务标题')
      await this.flush()
      return
    }
    const created = await api.post('/tasks', editorBody(this.form, this.task))
    const newId = str(created, 'id')
    const extra: Obj = {}
    if (this.form.delegable && !flag(created, 'delegable')) extra.delegable = true
    if (Boolean(this.form.outcomeId && this.form.isMilestone) && !flag(created, 'isMilestone')) extra.isMilestone = true
    if (newId && Object.keys(extra).length) {
      await api.patch('/tasks/' + newId, versionedPatch(created, extra))
    }
    this.draft.discard()
    markTask('createdTask')
    this.baselineFields = cloneTaskFields(this.form)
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

  private gutter(): number {
    return this.paneWidth < 340 ? VSpace.sm : VSpace.lg
  }

  private narrow(): boolean {
    return this.paneWidth < 340
  }

  private priorityTint(level: number): Resource {
    if (level === 0) return $r('app.color.danger')
    if (level === 1) return $r('app.color.amber')
    return level === 2 ? $r('app.color.blue') : $r('app.color.subtle')
  }

  private dueSummary(): string {
    const stamp = this.form.due || this.form.start
    if (!stamp) return '添加截止时间'
    const today = todayIn(this.form.zone)
    const day = stamp.slice(0, 10)
    const label = day === today ? '今天' : day === shiftDay(today, 1) ? '明天' : day.slice(5).replace('-', '月') + '日'
    return this.form.allDay ? label : label + ' ' + stamp.slice(11)
  }

  private dueSummaryColor(): Resource {
    const stamp = this.form.due || this.form.start
    if (!stamp) return $r('app.color.subtle')
    const today = todayIn(this.form.zone)
    const day = stamp.slice(0, 10)
    if (day < today && this.form.status !== 'done') return $r('app.color.danger')
    if (day === today) return this.form.allDay ? $r('app.color.blue') : $r('app.color.amber')
    return $r('app.color.muted')
  }

  private selectedTagList(): Obj[] {
    return this.tags.filter((tag: Obj) => this.form.tagIds.includes(str(tag, 'id')))
  }

  @Builder
  priorityQuickMenu() {
    Menu() {
      ForEach(PRIORITY, (label: string, i: number) => {
        MenuItem({ content: label }).selected(this.form.priority === i)
          .onClick(() => this.form.priority = i)
      }, (label: string) => label)
    }
  }

  @Builder
  moreActionMenu() {
    Menu() {
      if (this.form.status !== 'done' && !str(this.task, 'parentId')) {
        MenuItem({ content: this.form.pinned ? '取消置顶' : '置顶任务' })
          .onClick(() => this.form.pinned = !this.form.pinned)
      }
      if (this.form.status !== 'done') {
        MenuItem({ content: this.form.status === 'doing' ? '标为待办' : '标为进行中' })
          .onClick(() => this.form.status = this.form.status === 'doing' ? 'todo' : 'doing')
        if (this.form.status !== 'canceled') {
          MenuItem({ content: '放弃任务' }).onClick(() => this.form.status = 'canceled')
        }
      }
      if (this.entityId) {
        MenuItem({ content: '删除任务' }).contentFontColor($r('app.color.danger'))
          .onClick(() => this.confirmDelete())
      }
    }
  }

  private repeatSummary(): string {
    if (!this.form.repeat) return ''
    return REPEAT_LABEL[REPEAT.indexOf(this.form.repeat)] || '自定义重复'
  }

  @Builder
  taskHeaderBar() {
    // Unified top navigation bar: Back + List/Title + Priority + Pin + More (no redundant double header)
    Row({ space: 2 }) {
      VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
      if (str(this.task, 'parentId')) {
        Row({ space: 4 }) {
          Text(this.parentTitle || '主任务').fontSize(VType.control).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.deep')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.padding({ left: 10, right: 10, top: 6, bottom: 6 }).borderRadius(VRadius.pill)
          .backgroundColor($r('app.color.accentSoft')).constraintSize({ minHeight: 32, maxWidth: '46%' })
          .onClick(() => this.go('task', str(this.task, 'parentId')))
      } else {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.list_bullet')).fontSize(13).fontColor([$r('app.color.deep')])
          Text(this.associationName(this.lists, this.form.listId, this.entityId ? '选择清单' : '新建任务'))
            .fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(VType.micro).fontColor([$r('app.color.subtle')])
        }.padding({ left: 10, right: 10, top: 6, bottom: 6 }).borderRadius(VRadius.pill)
          .backgroundColor($r('app.color.field'))
          .constraintSize({ minHeight: 32, maxWidth: '46%' }).bindMenu(this.listMenu)
      }
      Blank()
      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.flag_fill')).fontSize(13).fontColor([this.priorityTint(this.form.priority)])
        if (!this.narrow() || this.form.priority < 3) {
          Text(PRIORITY[this.form.priority]).fontSize(VType.control).fontWeight(FontWeight.Medium)
            .fontColor(this.form.priority < 3 ? this.priorityTint(this.form.priority) : $r('app.color.muted'))
        }
      }.padding({ left: 9, right: 9, top: 6, bottom: 6 }).borderRadius(VRadius.pill)
        .backgroundColor(this.form.priority === 0 ? $r('app.color.dangerSoft') :
          (this.form.priority === 1 ? $r('app.color.amberSoft') :
            (this.form.priority === 2 ? $r('app.color.blueSoft') : $r('app.color.field'))))
        .constraintSize({ minHeight: 32 }).bindMenu(this.priorityQuickMenu)
      if (this.form.status !== 'done' && !str(this.task, 'parentId')) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.form.pinned ? $r('sys.symbol.pin_fill') : $r('sys.symbol.pin')).fontSize(16)
            .fontColor([this.form.pinned ? $r('app.color.accent') : $r('app.color.subtle')])
        }.width(VSize.denseHit).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText(this.form.pinned ? '取消置顶' : '置顶')
          .onClick(() => this.form.pinned = !this.form.pinned)
      }
      Button({ type: ButtonType.Normal }) {
        Text('⋯').fontSize(VType.title).fontColor($r('app.color.muted'))
      }.width(VSize.denseHit).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText('更多任务操作').bindMenu(this.moreActionMenu)
    }.width('100%').constraintSize({ minHeight: VSize.nav }).padding({ right: VSpace.xs })
      .alignItems(VerticalAlign.Center)
    Divider().strokeWidth(0.5).color($r('app.color.line'))
  }

  private async toggleComplete(): Promise<void> {
    const id = this.entityId
    if (!id || this.busy || taskWrites.hasPending(id)) return
    const completing = this.form.status !== 'done'
    await this.execute(async () => {
      await this.save()
      const base = this.task
      const snapDue = base['dueAt'] ?? null
      const snapStart = base['startAt'] ?? null
      const snapRemind = base['reminderAt'] ?? null
      const taskTitle = str(base, 'title')
      let completionId = ''
      const optimistic: Obj = {}
      optimistic['status'] = completing ? 'done' : 'todo'
      optimistic['completedAt'] = completing ? new Date().toISOString() : null
      taskWrites.applyLocal(id, optimistic)
      try {
        let result: Obj = {}
        await taskWrites.enqueue(id, async (): Promise<void> => {
          result = await toggleTask(base)
          completionId = str(obj(result, 'undo'), 'completionId')
        })
        const updated = obj(result, 'task').id ? obj(result, 'task') : result
        if (!this.closed && updated.id) this.adopt(updated)
      } catch (err) {
        taskWrites.clearLocal(id)
        throw err as Error
      }
      taskWrites.clearLocal(id)
      if (completing) {
        const cid = completionId
        const undoAction = (): void => {
          const restore: Obj = {}
          restore['status'] = 'todo'
          restore['completedAt'] = null
          restore['dueAt'] = snapDue
          restore['startAt'] = snapStart
          restore['reminderAt'] = snapRemind
          taskWrites.applyLocal(id, restore)
          taskWrites.enqueue(id, async () => {
            if (cid) {
              await api.post('/tasks/' + id + '/uncomplete', { completionId: cid })
            } else {
              await api.patch('/tasks/' + id, { status: 'todo' })
            }
          }).then(() => {
            taskWrites.clearLocal(id)
          }).catch((err: Error) => {
            taskWrites.clearLocal(id)
            vToast.error(err.message || '撤销失败，请重试')
          })
        }
        vToast.success('已完成任务', taskTitle, '撤销', undoAction)
      } else {
        vToast.success('已重新打开任务')
      }
    }, true)
  }

  private async toggleSubtask(row: Obj): Promise<void> {
    const id = str(row, 'id')
    if (!id || taskWrites.hasPending(id)) return
    const completing = str(row, 'status') !== 'done'
    await this.execute(async () => {
      const optimistic: Obj = {}
      optimistic['status'] = completing ? 'done' : 'todo'
      optimistic['completedAt'] = completing ? new Date().toISOString() : null
      taskWrites.applyLocal(id, optimistic)
      try {
        await taskWrites.enqueue(id, async () => {
          await toggleTask(row)
        })
      } finally {
        taskWrites.clearLocal(id)
      }
      this.syncRelated()
    })
  }

  @Builder
  dueCalendarSheet() {
    VCalendarSheet({
      selected: this.form.due ? this.form.due.slice(0, 10) : (this.form.start ? this.form.start.slice(0, 10) : todayIn(this.form.zone)),
      weekStartsOn: num(api.user, 'weekStartsOn', 1),
      maxDate: '',
      title: '选择截止日期',
      pick: (d: string) => {
        this.retime(d)
        this.calendarSheetOpen = false
      },
      close: () => {
        this.calendarSheetOpen = false
      }
    })
  }

  @Builder
  scheduleBar() {
    // TickTick-style date + reminder + repeat bar right above the task title
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.xs }) {
        if (this.entityId && this.form.status !== 'canceled') {
          Button({ type: ButtonType.Normal }) {
            Stack() {
              if (this.form.status === 'done') {
                SymbolGlyph($r('sys.symbol.checkmark')).fontSize(12).fontWeight(FontWeight.Bold)
                  .fontColor([$r('app.color.onAccent')])
              }
            }.width(22).height(22).borderRadius(11)
              .backgroundColor(this.form.status === 'done' ? $r('app.color.accent') : Color.Transparent)
              .border({ width: this.form.status === 'done' ? 0 : 1.75, color: this.priorityTint(this.form.priority) })
          }.width(36).height(36).padding(0).backgroundColor(Color.Transparent)
            .accessibilityText(this.form.status === 'done' ? '重新打开任务' : '完成任务')
            .onClick(() => this.toggleComplete())
        }
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.calendar')).fontSize(15).fontColor([this.dueSummaryColor()])
          Text(this.dueSummary()).fontSize(VType.label).fontWeight(FontWeight.Medium)
            .fontColor(this.dueSummaryColor()).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).constraintSize({ minHeight: 36 }).onClick(() => {
          if (!str(this.task, 'calendarKey')) this.quickScheduleOpen = !this.quickScheduleOpen
        })
        if (!str(this.task, 'calendarKey')) {
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.bell')).fontSize(14)
              .fontColor([this.form.reminder !== 'none' ? $r('app.color.deep') : $r('app.color.subtle')])
            if (this.form.reminder !== 'none' && !this.narrow()) {
              Text(this.reminderName()).fontSize(VType.caption).fontColor($r('app.color.deep'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 84 })
            }
          }.padding({ left: 8, right: 8, top: 6, bottom: 6 }).borderRadius(VRadius.control)
            .backgroundColor(this.form.reminder !== 'none' ? $r('app.color.accentSoft') : Color.Transparent)
            .constraintSize({ minHeight: 36 }).accessibilityText('提醒 ' + this.reminderName())
            .bindMenu(this.remindMenu)
          if (this.form.due || this.form.repeat) {
            Row({ space: 3 }) {
              SymbolGlyph($r('sys.symbol.repeat')).fontSize(14)
                .fontColor([this.form.repeat ? $r('app.color.deep') : $r('app.color.subtle')])
              if (this.form.repeat && !this.narrow()) {
                Text(this.repeatSummary()).fontSize(VType.caption).fontColor($r('app.color.deep'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 72 })
              }
            }.padding({ left: 8, right: 8, top: 6, bottom: 6 }).borderRadius(VRadius.control)
              .backgroundColor(this.form.repeat ? $r('app.color.accentSoft') : Color.Transparent)
              .constraintSize({ minHeight: 36 }).accessibilityText('重复 ' + (this.repeatSummary() || '不重复'))
              .bindMenu(this.repeatMenu)
          }
        }
      }.width('100%').alignItems(VerticalAlign.Center)

      if (str(this.task, 'calendarKey')) {
        Text(calendarHint(this.task)).fontColor($r('app.color.muted')).fontSize(VType.caption)
      } else if (this.quickScheduleOpen) {
        Column({ space: VSpace.xs }) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
            ForEach([0, 1, 7], (offset: number, index: number) => {
              VAction({ mode: 'choice', label: ['今天', '明天', '下周'][index],
                active: this.form.due.slice(0, 10) === shiftDay(todayIn(this.form.zone), offset),
                tap: () => this.retime(shiftDay(todayIn(this.form.zone), offset)) })
            }, (offset: number) => String(offset))
            VAction({ mode: 'choice', label: '月历', active: false, tap: () => {
              this.calendarSheetOpen = true
            } })
            VAction({ mode: 'choice', label: '不安排', active: !this.form.start && !this.form.due, tap: () => {
              this.form.start = ''
              this.changeDue('')
              this.form.allDay = true
            } })
            VAction({ mode: 'choice', active: this.form.allDay, label: this.form.allDay ? '全天' : '按时刻',
              tap: () => this.switchAllDay() })
          }
          DateField({ label: '开始', stamp: this.form.start, dayOnly: this.form.allDay,
            fallback: this.form.due.slice(0, 10) || todayIn(this.form.zone), change: (s: string) => this.form.start = s })
          DateField({ label: '截止', stamp: this.form.due, dayOnly: this.form.allDay,
            fallback: this.form.start.slice(0, 10) || todayIn(this.form.zone), change: (s: string) => this.changeDue(s) })
          if (this.form.reminder === 'custom') {
            DateField({ label: '提醒时间', stamp: this.form.remindAt, dayOnly: false,
              fallback: todayIn(this.form.zone), change: (s: string) => {
                this.form.remindAt = s
                if (!s) this.form.reminder = 'none'
              } })
          }
          if (this.form.repeat === 'custom') {
            Text(str(this.task, 'recurrence')).fontSize(VType.caption).fontColor($r('app.color.muted'))
          }
          Text('时区 · ' + this.form.zone).fontSize(VType.micro).fontColor($r('app.color.subtle'))
        }.width('100%').padding(VSpace.sm).backgroundColor($r('app.color.secondarySurface'))
          .borderRadius(VRadius.field).border({ width: 0.5, color: $r('app.color.line') })
      } else if (this.form.reminder === 'custom') {
        DateField({ label: '提醒时间', stamp: this.form.remindAt, dayOnly: false,
          fallback: todayIn(this.form.zone), change: (s: string) => {
            this.form.remindAt = s
            if (!s) this.form.reminder = 'none'
          } })
      }
    }.width('100%').padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.xs })
    Divider().strokeWidth(0.5).color($r('app.color.line'))
  }

  @Builder
  taskBodyDocument() {
    // Full-bleed document-style Task Body: Hero Title + generous Notes + inline Tags + Checklist Subtasks
    Column({ space: VSpace.sm }) {
      TextArea({ text: this.form.title, placeholder: '准备做什么？' })
        .fontColor(this.form.status === 'done' ? $r('app.color.muted') : $r('app.color.ink'))
        .fontSize(VType.hero - 2).lineHeight('30fp').fontWeight(FontWeight.Bold)
        .placeholderColor($r('app.color.subtle'))
        .width('100%').padding({ left: 0, right: 0, top: VSpace.xs, bottom: 2 }).backgroundColor(Color.Transparent)
        .constraintSize({ minHeight: VSize.hit }).maxLength(500).maxLines(5)
        .onChange((s: string) => this.form.title = s)
        .onBlur(() => this.handleTitleBlur())

      Row({ space: VSpace.sm }) {
        Text('备注').fontSize(VType.caption).fontColor($r('app.color.subtle')).layoutWeight(1)
        VAction({
          mode: 'choice',
          label: this.scanningOcr ? '识别中…' : '识图插入',
          disabled: this.scanningOcr || this.busy,
          tap: () => { this.scanNotesOcr() }
        })
      }.width('100%').alignItems(VerticalAlign.Center)

      TaskNotes({ value: this.form.notes, editorId: 'task-notes-' + this.entityId, paneWidth: this.paneWidth,
        change: (s: string) => { this.form.notes = s }, commit: () => { this.flush().catch(() => {}) } })

      // Tags pills + quick add
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.selectedTagList(), (tag: Obj) => {
          Text('#' + str(tag, 'name')).fontSize(VType.caption).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(VRadius.pill)
            .onClick(() => this.tagEditorOpen = !this.tagEditorOpen)
        }, (tag: Obj) => str(tag, 'id'))
        Text(this.tagEditorOpen ? '收起标签' : '＋ 标签').fontSize(VType.caption).fontColor($r('app.color.subtle'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(VRadius.pill)
          .border({ width: 0.75, color: $r('app.color.line') })
          .onClick(() => this.tagEditorOpen = !this.tagEditorOpen)
      }.width('100%')

      if (this.tagEditorOpen) {
        Column({ space: VSpace.xs }) {
          if (this.tags.length) {
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
              ForEach(this.tags, (tag: Obj) => {
                VAction({ mode: 'choice', label: '#' + str(tag, 'name'), active: this.form.tagIds.includes(str(tag, 'id')), tap: () => {
                  const id = str(tag, 'id')
                  this.form.tagIds = this.form.tagIds.includes(id)
                    ? this.form.tagIds.filter((item: string) => item !== id) : this.form.tagIds.concat([id])
                } })
              }, (tag: Obj) => str(tag, 'id') + ':' + str(tag, 'name'))
            }
          }
          Row({ space: VSpace.sm }) {
            TextInput({ text: this.tagName, placeholder: '新标签名称' }).height(VSize.field).maxLength(40)
              .layoutWeight(1).fontSize(VType.label).fontColor($r('app.color.ink'))
              .placeholderColor($r('app.color.subtle'))
              .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
              .onChange((s: string) => this.tagName = s).onSubmit(() => this.execute(() => this.addTag()))
            VAction({ mode: 'plain', label: '添加', tap: () => this.execute(() => this.addTag()) })
          }
        }.width('100%').padding(VSpace.sm).backgroundColor($r('app.color.secondarySurface'))
          .borderRadius(VRadius.field).border({ width: 0.5, color: $r('app.color.line') })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: this.gutter(), right: this.gutter(), top: VSpace.sm, bottom: VSpace.md })

    // Subtasks checklist right beneath the task description (TickTick style)
    if (this.entityId && !str(this.task, 'parentId')) {
      Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ left: this.gutter(), right: this.gutter() })
      Column({ space: VSpace.xs }) {
        if (this.children.length > 0) {
          VSectionHeader({ title: this.childLabel(), tone: 'accent' })
          Column() {
            ForEach(this.children, (child: Obj) => {
              TaskLine({ task: taskWrites.overlay(child), zone: this.form.zone, open: (id: string) => this.go('task', id),
                check: (row: Obj) => this.toggleSubtask(row) })
            }, (child: Obj) => str(child, 'id') + ':' + str(child, 'status') + ':' + str(child, 'updatedAt') + ':' + str(child, 'title'))
          }.width('100%')
          if (this.childCursor) {
            VAction({ mode: 'plain', label: this.loadingChildren ? '正在查找…' : '查找更多子任务', tap: () => {
              if (!this.loadingChildren) this.loadChildren(this.generation, true)
            } })
          }
        }
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.plus_circle')).fontSize(17).fontColor([$r('app.color.subtle')])
          TextInput({ text: this.subTitle, placeholder: '添加子任务' }).height(VSize.field).maxLength(500).layoutWeight(1)
            .fontSize(VType.label).fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
            .backgroundColor(Color.Transparent).padding(0)
            .onChange((s: string) => this.subTitle = s).onSubmit(() => this.execute(() => this.createSubtask()))
          if (this.subTitle.trim()) {
            VAction({ mode: 'plain', label: '添加', tap: () => this.execute(() => this.createSubtask()) })
          }
        }.width('100%').constraintSize({ minHeight: VSize.hit })
      }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.sm })
    }

    // Active AI proposals shown inline if present
    if (this.entityId && this.visibleProposals().length > 0) {
      Column({ space: VSpace.sm }) {
        ForEach(this.visibleProposals(), (action: Obj) => {
          Column({ space: VSpace.sm }) {
            AiNotice({ label: str(action, 'actionType') === 'task.decompose' ?
              'AI 生成子任务，采纳前请核对' : 'AI 生成计划，采纳前请核对' })
            if (this.proposalDeferCount(action) > 0) {
              Text('已延期 ' + this.proposalDeferCount(action) + ' 次')
                .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.amber'))
            }
            if (str(obj(action, 'payload'), 'draft') || !rows(obj(action, 'payload'), 'subtasks').length) {
              Text(str(obj(action, 'payload'), 'draft') || str(action, 'payloadSummary', '建议子任务'))
                .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.ink'))
            }
            ForEach(rows(obj(action, 'payload'), 'subtasks'), (item: Obj, idx: number) => {
              Text('· ' + str(item, 'title') + (typeof item.estimateMinutes === 'number' ?
                '  ·  ' + item.estimateMinutes + ' 分钟' : '')).fontSize(VType.control).fontColor($r('app.color.muted'))
            }, (item: Obj, idx: number) => idx + ':' + str(item, 'title'))
            Row({ space: VSpace.sm }) {
              VAction({ mode: 'choice', active: true, label: '采纳', tap: () => this.execute(() => this.settle(action, 'accepted')) })
              VAction({ mode: 'plain', label: '忽略', tap: () => this.execute(() => this.settle(action, 'dismissed')) })
            }
          }.width('100%').padding(VSpace.md).alignItems(HorizontalAlign.Start)
            .backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.panel)
            .border({ width: 0.5, color: $r('app.color.line') })
        }, (action: Obj) => str(action, 'id') + ':' + str(action, 'actionType'))
      }.width('100%').padding({ left: this.gutter(), right: this.gutter(), bottom: VSpace.sm })
    }
  }

  @Builder
  propertiesBand() {
    // Calm, structured lower properties band on secondarySurface so the page stays balanced without empty void
    Column({ space: VSpace.xs }) {
      Divider().strokeWidth(0.5).color($r('app.color.line'))
      Column({ space: VSpace.xs }) {
        if (this.form.status !== 'done') {
          if (this.narrow()) {
            Column({ space: 4 }) {
              Text('状态').fontSize(VType.control).fontColor($r('app.color.muted'))
              VSegment({ labels: STATUS_LABEL, selected: STATUS.indexOf(this.form.status),
                select: (index: number) => this.form.status = STATUS[index] })
            }.width('100%').alignItems(HorizontalAlign.Start)
          } else {
            Row({ space: VSpace.sm }) {
              Text('状态').fontSize(VType.label).fontColor($r('app.color.muted')).layoutWeight(1)
              Column() {
                VSegment({ labels: STATUS_LABEL, selected: STATUS.indexOf(this.form.status),
                  select: (index: number) => this.form.status = STATUS[index] })
              }.width(this.controlWidth())
            }.width('100%')
          }
        }
        if (this.narrow()) {
          Column({ space: 4 }) {
            Text('优先级').fontSize(VType.control).fontColor($r('app.color.muted'))
            VSegment({ labels: PRIORITY, selected: this.form.priority,
              select: (index: number) => this.form.priority = index })
          }.width('100%').alignItems(HorizontalAlign.Start)
        } else {
          Row({ space: VSpace.sm }) {
            Text('优先级').fontSize(VType.label).fontColor($r('app.color.muted')).layoutWeight(1)
            Column() {
              VSegment({ labels: PRIORITY, selected: this.form.priority,
                select: (index: number) => this.form.priority = index })
            }.width(this.controlWidth())
          }.width('100%')
        }
        Divider().color($r('app.color.line')).strokeWidth(0.5)
        Row({ space: VSpace.xs }) {
          Text('预计用时').fontSize(VType.label).fontColor($r('app.color.muted')).layoutWeight(1)
          TextInput({ text: this.form.estimate, placeholder: '—' }).type(InputType.Number)
            .fontSize(VType.label).textAlign(TextAlign.End).padding({ left: VSpace.xs, right: VSpace.xs })
            .fontColor($r('app.color.ink')).backgroundColor(Color.Transparent).maxLength(6)
            .height(VSize.field).width(84).onChange((s: string) => this.form.estimate = s)
          Row({ space: VSpace.xs }) {
            Text('分钟').fontSize(VType.label).fontColor($r('app.color.muted'))
            this.arrow()
          }.height(VSize.hit).accessibilityText('选择预设时长').bindMenu(this.estimateMenu)
        }.width('100%')
        Divider().color($r('app.color.line')).strokeWidth(0.5)
        Row({ space: VSpace.sm }) {
          this.picker('所属线程', () => this.associationName(this.threads, this.form.outcomeId, this.form.outcomeId ? '当前线程' : '无'))
        }.width('100%').constraintSize({ minHeight: VSize.hit }).bindMenu(this.threadMenu)
        if (this.form.outcomeId) {
          VAction({ mode: 'choice', label: '标记为里程碑', active: this.form.isMilestone,
            tap: () => this.form.isMilestone = !this.form.isMilestone })
        }
        if (this.form.status === 'todo' || this.form.status === 'doing') {
          Divider().color($r('app.color.line')).strokeWidth(0.5)
          Row({ space: VSpace.sm }) {
            SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(15).fontColor([$r('app.color.deep')])
            Text('允许 AI 代拟计划').fontSize(VType.label).fontColor($r('app.color.ink')).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.form.delegable }).selectedColor($r('app.color.accent'))
              .accessibilityText('允许 AI 代拟计划').onChange((v: boolean) => this.form.delegable = v)
          }.width('100%').constraintSize({ minHeight: VSize.hit })
          if (this.entityId && this.form.delegable && this.agentStatus !== 'pending') {
            AiNotice({ label: 'AI 生成计划，采纳前请核对' })
            if (this.agentStatus === 'queued') {
              Text('起草中…').fontSize(VType.control).fontColor($r('app.color.muted'))
            } else {
              VAction({ mode: 'soft', label: this.agentStatus === 'failed' ? '重新起草' : '起草计划', tap: () => this.execute(async () => {
                await this.save()
                if (!canDraft(this.task)) throw new Error('请先允许代拟计划并保存任务')
                const result = await api.post('/tasks/' + this.entityId + '/draft', {})
                this.agentStatus = str(result, 'status')
                this.syncRelated()
              }) })
            }
          } else if (!this.entityId && this.form.delegable) {
            Text('创建后可在任务详情中由 AI 代拟执行计划').fontSize(VType.caption).fontColor($r('app.color.muted'))
          }
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ left: this.gutter(), right: this.gutter(), top: VSpace.md, bottom: VSpace.xxl })
    }.width('100%').backgroundColor($r('app.color.secondarySurface'))
  }

  private controlWidth(): number {
    return VSegmentMetrics.editorWidth(Math.max(280, this.paneWidth - 16), PRIORITY.length)
  }

  @Builder
  rule() {
    Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ top: VSpace.sm, bottom: VSpace.sm })
  }

  @Builder
  arrow() {
    SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
  }

  @Builder
  estimateMenu() {
    Menu() {
      ForEach([15, 30, 60, 120], (minutes: number) => {
        MenuItem({ content: minutes + ' 分钟' }).selected(this.form.estimate === String(minutes))
          .onClick(() => this.form.estimate = this.form.estimate === String(minutes) ? '' : String(minutes))
      }, (minutes: number) => String(minutes))
      if (this.form.estimate) {
        MenuItem({ content: '清除估时' }).onClick(() => this.form.estimate = '')
      }
    }
  }

  private reminderName(): string {
    const preset = REMIND.indexOf(this.form.reminder)
    if (preset >= 0) return REMIND_LABEL[preset]
    return Number(this.form.reminder) > 0 ? '提前 ' + this.form.reminder + ' 分钟' : '自定义提醒'
  }

  @Builder
  remindMenu() {
    Menu() {
      ForEach(this.form.due ? REMIND : REMIND.slice(0, 2), (value: string, i: number) => {
        MenuItem({ content: REMIND_LABEL[i] }).selected(this.form.reminder === value).onClick(() => {
          this.form.reminder = value
          if (value === 'custom' && !this.form.remindAt) {
            this.form.remindAt = this.form.due || todayIn(this.form.zone) + 'T09:00'
          }
        })
      }, (value: string) => value)
    }
  }

  @Builder
  repeatMenu() {
    Menu() {
      ForEach(REPEAT, (value: string, i: number) => {
        MenuItem({ content: REPEAT_LABEL[i] }).selected(this.form.repeat === value).onClick(() => this.form.repeat = value)
      }, (value: string) => value)
    }
  }

  @Builder
  picker(label: string, value: () => string) {
    Text(label).fontSize(VType.label).fontColor($r('app.color.muted')).constraintSize({ minWidth: 56 })
    // Read state inside the text builder so ArkUI observes updates made from a menu.
    Text(value()).fontSize(VType.label).fontColor($r('app.color.ink')).textAlign(TextAlign.End)
      .layoutWeight(1).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
    this.arrow()
  }

  private associationName(items: Obj[], id: string, fallback: string): string {
    const row = items.find((item: Obj) => str(item, 'id') === id)
    return row ? str(row, 'name') : fallback
  }

  @Builder
  listMenu() {
    Menu() {
      ForEach(this.lists, (item: Obj) => {
        MenuItem({ content: str(item, 'name') }).selected(this.form.listId === str(item, 'id'))
          .onClick(() => this.form.listId = str(item, 'id'))
      }, (item: Obj) => str(item, 'id') + ':' + str(item, 'name'))
    }
  }

  @Builder
  threadMenu() {
    Menu() {
      MenuItem({ content: '无' }).selected(!this.form.outcomeId).onClick(() => {
        this.form.outcomeId = ''
        this.form.isMilestone = false
      })
      ForEach(this.threads, (item: Obj) => {
        MenuItem({ content: str(item, 'name') }).selected(this.form.outcomeId === str(item, 'id'))
          .onClick(() => this.form.outcomeId = str(item, 'id'))
      }, (item: Obj) => str(item, 'id') + ':' + str(item, 'name'))
    }
  }

  private proposalDeferCount(action: Obj): number {
    return num(obj(action, 'payload'), 'deferCount') || num(this.task, 'deferCount')
  }

  private visibleProposals(): Obj[] {
    return this.form.delegable ? this.proposals :
      this.proposals.filter((action: Obj) => str(action, 'actionType') === 'task.decompose')
  }

  build() {
    Column() {
      if (this.ready) {
        this.taskHeaderBar()
        Scroll() {
          Column() {
            this.scheduleBar()
            this.taskBodyDocument()
            this.propertiesBand()
          }.width('100%').alignItems(HorizontalAlign.Start)
        }.layoutWeight(1).width('100%').align(Alignment.Top).enabled(!this.busy)
          .edgeEffect(VScroll.edge, VScroll.page)
      } else if (!this.error) {
        Row() {
          VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
          Text(this.entityId ? '任务' : '新建任务').fontSize(VType.section).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).layoutWeight(1)
        }.width('100%').constraintSize({ minHeight: VSize.nav })
        Divider().strokeWidth(0.5).color($r('app.color.line'))
        Column() {
          LoadingProgress().color($r('app.color.accent')).width(36).height(36)
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center)
      }
      if (this.error) {
        Text(this.error).fontSize(VType.label).fontColor($r('app.color.danger')).padding(VSpace.sm)
        if (!this.ready) {
          VAction({ label: '重试', tap: () => this.load() })
        }
      }
      if (this.ready) {
        Column({ space: VSpace.xs }) {
          Divider().strokeWidth(0.5).color($r('app.color.line'))
          if (this.entityId && this.saveError) {
            Text(this.saveError).fontSize(VType.control).fontColor($r('app.color.danger'))
              .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center,
              space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(4) } }) {
              if (this.conflict) {
                VAction({ mode: 'secondary', label: '重新加载', tap: () => this.resolve(false) })
                VAction({ mode: 'primary', label: '应用本机修改', tap: () => this.resolve(true) })
              } else {
                VAction({ mode: 'plain', label: '重试保存', tap: () => { this.flush().catch(() => {}) } })
              }
            }.width('100%').enabled(!this.busy)
          }
          if (!this.conflict) {
            Row({ space: VSpace.sm }) {
              if (this.entityId && !this.saveError) {
                Row({ space: 6 }) {
                  Circle().width(6).height(6).fill(this.writing || this.pending ? $r('app.color.amber') : $r('app.color.accent'))
                  Text(this.writing ? '正在保存…' : this.pending ? '等待保存' :
                    this.savedOnce ? (this.savedAt ? '已保存 ' + this.savedAt : '已自动保存') : '修改后自动保存')
                    .fontSize(VType.caption).fontColor($r('app.color.subtle'))
                }
              }
              Blank()
              VAction({ mode: 'primary', label: this.busy ? '处理中…' : (this.entityId ? '完成' : '新建任务'),
                tap: () => this.execute(() => this.save(), true) })
            }.width('100%').padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.sm }).enabled(!this.busy)
          }
        }.width('100%').backgroundColor($r('app.color.surface'))
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.surface'))
      .keyboardShortcut('s', [ModifierKey.CTRL], () => {
        this.shortcutSave()
      })
      .bindSheet($$this.calendarSheetOpen, this.dueCalendarSheet(), {
        detents: [SheetSize.FIT_CONTENT, SheetSize.MEDIUM], showClose: false, dragBar: false,
        preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
        onDisappear: () => { this.calendarSheetOpen = false }
      })
  }
}
