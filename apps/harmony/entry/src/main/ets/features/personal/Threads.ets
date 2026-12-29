import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VSegment } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { api } from '../../core/Api'
import { taskWrites } from '../../core/TaskWrites'
import { Obj, str, num, flag, obj, rows } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, ProposalText, Caption, Heading, SectionTitle, InputLine, Feedback, RequestState, confirmChange, stamp } from './Controls'

import { markTask, TaskLine, toggleTask } from '../tasks/Controls'
import { shortcutPatch } from '../tasks/Model'
import { captureSource } from '../library/Model'
import { LABELS } from './Copy'
import { applyThreadTask, dateAtZone, patchThreadTask, proposalBody, proposalNotice, removeThreadTask, rollbackThreadTask, threadCandidates, threadTasks } from './Models'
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
  @Prop pageKey: number = 0
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop @Watch('onPaneChange') paneWidth: number
  @Prop @Watch('onRouteChange') detail: boolean
  @Prop @Watch('onRouteChange') entity: string
  @Prop selectedId: string = ''
  @Prop @Watch('load') revision: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State phase: RequestState = new RequestState()
  @State data: Obj = {}
  @State outcome: Obj = {}
  @State items: Obj[] = []
  @State tags: Obj[] = []
  @State lists: Obj[] = []
  @State archived: boolean = false
  @State editing: boolean = false
  @State sheetOpen: boolean = false
  @State title: string = ''
  @State renameId: string = ''
  private initialTitle: string = ''
  @State taskTitle: string = ''
  @State attaching: boolean = false
  @State query: string = ''
  @State candidates: Obj[] = []
  @State names: Obj[] = []
  @State private pendingTaskIds: string[] = []
  @State private activeTaskId: string = ''
  @State private openTasks: Obj[] = []
  @State private doneTasks: Obj[] = []
  @State private cachedMilestones: Obj[] = []
  @State private milestoneLabel: string = ''
  @State private filteredMaterials: Obj[] = []
  @State private cachedHabits: Obj[] = []
  @State private cachedMaterials: Obj[] = []
  @State private cachedActions: Obj[] = []
  @State private visibleThreads: Obj[] = []
  @State private openThreadCount: number = 0
  @State private archivedThreadCount: number = 0
  @State refreshing: boolean = false
  private pendingReload: boolean = false
  private scroll: Scroller = new Scroller()
  private guardedRoute: string = ''
  private guardedEntity: string = ''
  private unsubscribeWrites: () => void = () => {}

  private isEditorDirty(): boolean {
    return this.editing && this.title !== this.initialTitle
  }

  private detailPending: boolean = false

  private onPaneActive(): void {
    if (this.paneActive && this.detailPending && !this.phase.isDisposed()) {
      this.detailPending = false
      this.rebuildDetailCaches()
    }
  }

  private installGuard(): void {
    this.guardedRoute = this.detail ? 'thread' : 'threads'
    this.guardedEntity = this.entity
    guard.set(this.guardedRoute, this.guardedEntity, () => {
      return allowLeave(this.getUIContext(), this.isEditorDirty() || !!this.taskTitle.trim(), this.phase.saving)
    }, undefined, this.pageKey)
  }

  aboutToAppear(): void {
    if (!this.detail && this.entity === 'new') {
      this.editing = true
      this.sheetOpen = true
    }
    this.unsubscribeWrites = taskWrites.subscribe(() => {
      if (!this.phase.isDisposed() && this.detail && str(this.outcome, 'id')) {
        if (this.paneActive) this.rebuildDetailCaches()
        else this.detailPending = true
      }
    })
    this.installGuard()
    this.load()
  }

  aboutToDisappear(): void {
    this.unsubscribeWrites()
    this.unsubscribeWrites = () => {}
    this.phase.dispose()
    guard.clear(this.guardedRoute, this.guardedEntity, this.pageKey)
  }

  private onPaneChange(): void {
    if (this.paneWidth <= 0) this.activeTaskId = ''
  }

  private onRouteChange(): void {
    guard.clear(this.guardedRoute, this.guardedEntity, this.pageKey)
    this.installGuard()
    const openNew = !this.detail && this.entity === 'new'
    this.editing = openNew
    this.attaching = false
    this.sheetOpen = openNew
    this.title = ''
    this.renameId = ''
    this.initialTitle = ''
    this.taskTitle = ''
    this.query = ''
    this.pendingTaskIds = []
    this.pendingReload = false
    this.activeTaskId = ''
    this.openTasks = []
    this.doneTasks = []
    this.cachedMilestones = []
    this.milestoneLabel = ''
    this.filteredMaterials = []
    this.cachedHabits = []
    this.cachedMaterials = []
    this.cachedActions = []
    this.visibleThreads = []
    this.openThreadCount = 0
    this.archivedThreadCount = 0
    this.phase.clear()
    this.phase.loadError = ''
    this.phase.resetLoading()
    this.scroll.scrollEdge(Edge.Top)
    this.load()
  }

  private rebuildDetailCaches(): void {
    const tasks = rows(this.data, 'tasks').map((item: Obj) => taskWrites.overlay(item))
    this.openTasks = threadTasks(tasks, 'open')
    this.doneTasks = threadTasks(tasks, 'done')
    this.cachedMilestones = threadTasks(tasks, 'milestone')
    const done = this.cachedMilestones.filter((item: Obj) => str(item, 'status') === 'done').length
    this.milestoneLabel = '里程碑  ' + done + ' / ' + this.cachedMilestones.length
    this.cachedHabits = rows(this.data, 'habits')
    this.cachedMaterials = rows(this.data, 'materials')
    this.cachedActions = rows(this.data, 'agentActions')
    this.rebuildFilteredMaterials()
  }

  private rebuildFilteredMaterials(): void {
    const term = this.query.trim().toLowerCase()
    this.filteredMaterials = threadCandidates(this.candidates, this.cachedMaterials, this.entity)
      .filter((item: Obj) => !term || [str(item, 'title'), str(item, 'siteName'), str(item, 'excerpt')]
        .join(' ').toLowerCase().includes(term))
  }

  private rebuildListCaches(): void {
    let open = 0
    let closed = 0
    const visible: Obj[] = []
    for (const item of this.items) {
      const isClosed = str(item, 'status') === 'closed'
      if (isClosed) closed++
      else open++
      if (isClosed === this.archived) visible.push(item)
    }
    this.openThreadCount = open
    this.archivedThreadCount = closed
    this.visibleThreads = visible
  }

  private currentSelectedId(): string {
    return this.selectedId || this.activeTaskId
  }

  private openTask(id: string): void {
    this.activeTaskId = id
    this.go('task', id)
  }

  private closeSheet(clearFeedback: boolean = false): void {
    this.sheetOpen = false
    this.editing = false
    this.attaching = false
    if (clearFeedback) this.phase.clear()
  }

  private load(): void {
    if (this.detail) {
      if (this.pendingTaskIds.length > 0) {
        this.pendingReload = true
        this.refreshing = false
        return
      }
      const path = '/outcomes/' + this.entity + '/detail'
      this.phase.load(() => Promise.all([
        api.get(path),
        api.get('/tags').catch((): Obj => ({ __failed: true })),
        api.get('/lists').catch((): Obj => ({ __failed: true }))
      ]), (results: Obj[]) => {
        if (!flag(results[1], '__failed')) this.tags = rows(results[1])
        if (!flag(results[2], '__failed')) this.lists = rows(results[2])
        if (this.pendingTaskIds.length > 0) {
          this.pendingReload = true
          return
        }
        this.data = results[0]
        this.outcome = obj(this.data, 'outcome')
        this.items = rows(this.data)
        this.rebuildDetailCaches()
      }).finally(() => { if (!this.phase.isDisposed()) this.refreshing = false })
      return
    }
    this.phase.load(() => Promise.all([api.get('/outcomes')]), (results: Obj[]) => {
      this.data = results[0]
      this.outcome = obj(this.data, 'outcome')
      this.items = rows(this.data)
      this.rebuildListCaches()
    }).finally(() => { if (!this.phase.isDisposed()) this.refreshing = false })
  }

  private archivedDate(row: Obj): string {
    const raw = str(row, 'closedAt') || str(row, 'updatedAt')
    if (!raw) return ''
    const parsed = Date.parse(raw)
    if (!Number.isFinite(parsed)) return raw.slice(0, 10)
    return dateAtZone(str(api.user, 'timezone', 'Asia/Shanghai'), new Date(parsed))
  }

  private toggle(row: Obj): void {
    const close = str(row, 'status') === 'open'
    this.phase.save(async () => {
      await api.post('/outcomes/' + str(row, 'id') + (close ? '/close' : '/reopen'))
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success(close ? '已归档线程' : '已重新打开线程')
      }
    })
  }

  private beginEdit(item: Obj): void {
    this.phase.clear()
    this.renameId = str(item, 'id')
    this.initialTitle = str(item, 'name')
    this.title = this.initialTitle
    this.attaching = false
    this.editing = true
    this.sheetOpen = true
  }

  private saveName(): void {
    const isRename = !!this.renameId
    this.phase.save(async () => {
      const name = this.title.trim()
      if (!name) throw new Error('请填写线程名称')
      if (this.renameId && name === this.initialTitle) {
        this.closeSheet(false)
        return
      }
      if (this.renameId) await api.patch('/outcomes/' + this.renameId, { name: name })
      else await api.post('/outcomes', { name: name })
      this.closeSheet(false)
      if (!this.renameId) {
        this.archived = false
        this.rebuildListCaches()
      }
      this.title = ''
      this.initialTitle = ''
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) vToast.error(this.phase.error)
      else vToast.success(isRename ? '线程名称已更新' : '已新建线程')
    })
  }

  private finishTaskMutation(id: string): void {
    if (this.phase.isDisposed()) return
    this.pendingTaskIds = this.pendingTaskIds.filter((item: string) => item !== id)
    if (this.pendingTaskIds.length === 0 && this.pendingReload) {
      this.pendingReload = false
      this.load()
    }
  }

  private undoCompleteTask(completedTask: Obj, undoId: string, owner: string): void {
    const id = str(completedTask, 'id')
    if (!id || owner !== str(api.user, 'id')) return
    const previous = completedTask
    if (!this.phase.isDisposed()) {
      this.pendingTaskIds = this.pendingTaskIds.concat(id)
      this.phase.clear()
      this.data = patchThreadTask(this.data, id, 'todo')
      this.outcome = obj(this.data, 'outcome')
    }
    taskWrites.applyLocal(id, { status: 'todo', completedAt: null, completionId: '' })
    taskWrites.enqueue(id, async () => {
      try {
        if (owner !== str(api.user, 'id')) return
        const updated = undoId
          ? await api.post('/tasks/' + id + '/uncomplete', { completionId: undoId })
          : await toggleTask(completedTask)
        taskWrites.clearLocal(id)
        if (!this.phase.isDisposed()) {
          this.data = applyThreadTask(this.data, updated)
          this.outcome = obj(this.data, 'outcome')
          this.rebuildDetailCaches()
        }
        vToast.success('已撤销完成')
      } catch (err) {
        taskWrites.clearLocal(id)
        if (!this.phase.isDisposed()) {
          this.data = rollbackThreadTask(this.data, previous)
          this.outcome = obj(this.data, 'outcome')
          this.rebuildDetailCaches()
        }
        vToast.error((err as Error).message || '撤销失败，请重试')
      } finally {
        this.finishTaskMutation(id)
      }
    })
  }

  private async toggleTask(task: Obj): Promise<void> {
    const current = taskWrites.overlay(task)
    const id = str(current, 'id')
    if (!id || this.pendingTaskIds.includes(id)) return
    const owner = str(api.user, 'id')
    const wasDone = str(current, 'status') === 'done'
    const nextStatus = wasDone ? 'todo' : 'done'
    const nowIso = new Date().toISOString()
    this.pendingTaskIds = this.pendingTaskIds.concat(id)
    this.phase.clear()
    this.data = patchThreadTask(this.data, id, nextStatus, nowIso)
    this.outcome = obj(this.data, 'outcome')
    taskWrites.applyLocal(id, {
      status: nextStatus,
      completedAt: wasDone ? null : nowIso,
      completionId: wasDone ? '' : str(current, 'completionId')
    })
    await taskWrites.enqueue(id, async () => {
      try {
        const updated = await toggleTask(current)
        taskWrites.clearLocal(id)
        if (this.phase.isDisposed()) return
        this.data = applyThreadTask(this.data, updated)
        this.outcome = obj(this.data, 'outcome')
        this.rebuildDetailCaches()
        if (wasDone) {
          vToast.success('已重新打开任务')
        } else {
          const undoId = str(obj(updated, 'undo'), 'completionId') || str(updated, 'completionId')
          const reconciled = rows(this.data, 'tasks').find((row: Obj) => str(row, 'id') === id) || current
          vToast.success('已完成任务', '', '撤销', () => {
            this.undoCompleteTask(reconciled, undoId, owner)
          })
        }
      } catch (err) {
        taskWrites.clearLocal(id)
        if (!this.phase.isDisposed()) {
          this.data = rollbackThreadTask(this.data, current)
          this.outcome = obj(this.data, 'outcome')
          this.rebuildDetailCaches()
          vToast.error((err as Error).message || '操作失败，请重试')
        }
      } finally {
        this.finishTaskMutation(id)
      }
    })
  }

  private async deleteTask(id: string, owner: string): Promise<void> {
    if (this.pendingTaskIds.includes(id) || this.phase.isDisposed() || owner !== str(api.user, 'id')) return
    this.pendingTaskIds = this.pendingTaskIds.concat(id)
    this.phase.clear()
    await taskWrites.enqueue(id, async () => {
      try {
        await api.del('/tasks/' + id)
        taskWrites.clearLocal(id)
        if (this.phase.isDisposed()) return
        this.data = removeThreadTask(this.data, id)
        this.outcome = obj(this.data, 'outcome')
        if (this.activeTaskId === id) this.activeTaskId = ''
        this.rebuildDetailCaches()
        vToast.success('已删除任务')
      } catch (err) {
        if (!this.phase.isDisposed()) {
          vToast.error((err as Error).message || '删除失败，请重试')
        }
      } finally {
        this.finishTaskMutation(id)
      }
    })
  }

  private async shortcutTask(task: Obj, action: string, value: string): Promise<void> {
    const current = taskWrites.overlay(task)
    const id = str(current, 'id')
    if (!id || this.pendingTaskIds.includes(id)) return
    if (action === 'delete') {
      const owner = str(api.user, 'id')
      confirmChange(this.getUIContext(), '确定删除任务「' + str(current, 'title') + '」？', '删除', () => {
        this.deleteTask(id, owner)
      })
      return
    }
    const zone = str(api.user, 'timezone', 'Asia/Shanghai')
    let patch: Obj
    try {
      patch = shortcutPatch(current, action, value, zone)
    } catch (err) {
      vToast.error((err as Error).message || '当前任务不支持此操作')
      return
    }
    if (!Object.keys(patch).length) return
    this.pendingTaskIds = this.pendingTaskIds.concat(id)
    this.phase.clear()
    taskWrites.applyLocal(id, patch)
    await taskWrites.enqueue(id, async () => {
      try {
        const updated = await api.patch('/tasks/' + id, patch)
        taskWrites.clearLocal(id)
        if (this.phase.isDisposed()) return
        this.data = applyThreadTask(this.data, updated)
        this.outcome = obj(this.data, 'outcome')
        this.rebuildDetailCaches()
        vToast.success(action === 'pin' ? (flag(current, 'pinned') ? '已取消置顶' : '已置顶')
          : action === 'date' ? (value ? '已更新日期' : '已清除日期')
          : action === 'priority' ? '已更新优先级'
          : '已移动清单')
      } catch (err) {
        taskWrites.clearLocal(id)
        if (!this.phase.isDisposed()) {
          this.rebuildDetailCaches()
          vToast.error((err as Error).message || '操作失败，请重试')
        }
      } finally {
        this.finishTaskMutation(id)
      }
    })
  }

  private createTask(): void {
    this.phase.save(async () => {
      const title = this.taskTitle.trim()
      if (!title) throw new Error('请填写任务名称')
      const tasks = rows(this.data, 'tasks')
      let list = tasks.length ? str(tasks[0], 'listId') : ''
      if (!list) {
        const cachedInbox = this.lists.find((item: Obj) => str(item, 'kind') === 'inbox')
        if (cachedInbox) list = str(cachedInbox, 'id')
      }
      if (!list) {
        const inbox = rows(await api.get('/lists')).find((item: Obj) => str(item, 'kind') === 'inbox')
        if (inbox) list = str(inbox, 'id')
      }
      if (!list) throw new Error('未找到默认清单')
      await api.post('/tasks', { title: title, listId: list, outcomeId: this.entity })
      this.taskTitle = ''
      markTask('createdTask')
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success('已添加任务')
      }
    })
  }

  private materialLabel(item: Obj): string {
    const old = str(item, 'outcomeId')
    const match = this.names.find((row: Obj) => str(row, 'id') === old)
    const source = str(item, 'siteName') || captureSource(str(item, 'source') || str(item, 'sourceType'))
    return [source, stamp(str(item, 'capturedAt')), old ? (match ? str(match, 'name') : '其他线程') : '']
      .filter((s: string) => !!s).join(' · ')
  }

  private pickMaterial(): void {
    this.phase.save(async () => {
      const results = await Promise.all([api.get('/inbox?limit=50'), api.get('/outcomes')])
      this.candidates = threadCandidates(rows(results[0]), this.cachedMaterials, this.entity)
      this.names = rows(results[1])
      this.query = ''
      this.rebuildFilteredMaterials()
      this.editing = false
      this.attaching = true
      this.sheetOpen = true
    }, '')
  }

  private attach(item: Obj, detach: boolean): void {
    const change = (): void => {
      this.phase.save(async () => {
        await api.patch('/inbox/' + str(item, 'id'), { outcomeId: detach ? null : this.entity })
        this.closeSheet(false)
      }, '').then(() => {
        if (this.phase.isDisposed()) return
        if (this.phase.error) {
          vToast.error(this.phase.error)
          this.phase.clear()
        } else {
          vToast.success(detach ? '已解除关联' : '已关联资料')
        }
      })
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
      VAction({ mode: 'plain', label: '改名', disabled: this.phase.saving, tap: () => this.beginEdit(row) })
      if (this.detail) {
        VAction({
          label: '刷新建议',
          disabled: this.phase.saving,
          tap: () => {
            this.phase.save(async () => { await api.post('/outcomes/' + this.entity + '/refresh') }, '')
              .then(() => {
                if (this.phase.isDisposed()) return
                if (this.phase.error) {
                  vToast.error(this.phase.error)
                  this.phase.clear()
                } else {
                  vToast.success('已请求更新助手建议')
                }
              })
          }
        })
      }
      VAction({ mode: 'plain', label: str(row, 'status') === 'open' ? '归档' : '重新打开',
        disabled: this.phase.saving, tap: () => this.toggle(row) })
      if (str(row, 'createdBy') === 'agent' && Date.parse(str(row, 'undoUntil')) > Date.now()) {
        VAction({
          label: '撤销创建',
          disabled: this.phase.saving,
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
                if (this.detail && !this.phase.error && !this.phase.isDisposed()) this.back()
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
      VAction({ mode: 'plain', label: '取消', disabled: this.phase.saving, tap: () => this.closeSheet(true) })
      VAction({ label: '保存', disabled: this.phase.saving, tap: () => this.saveName(), mode: 'primary' })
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
        if (str(row, 'status') === 'closed' && this.archivedDate(row)) {
          Caption({ label: '归档于 ' + this.archivedDate(row) })
        }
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
    Row() {
      Heading({ label: '关联收集箱资料' })
      Blank()
      VAction({ mode: 'plain', label: '关闭', tap: () => this.closeSheet(true) })
    }.width('100%')
    InputLine({
      label: '在最近 50 条收集中搜索',
      value: this.query,
      write: (v: string) => {
        this.query = v
        this.rebuildFilteredMaterials()
      }
    })
    if (!this.filteredMaterials.length) {
      Caption({ label: '没有可关联的资料' })
    }
    ForEach(this.filteredMaterials, (item: Obj) => {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text(str(item, 'title')).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD)
          Caption({ label: this.materialLabel(item) })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        VAction({ mode: 'plain', label: '关联', disabled: this.phase.saving, tap: () => this.attach(item, false) })
      }.width('100%').constraintSize({ minHeight: VSize.hit })
    }, (item: Obj) => str(item, 'id') + ':' + str(item, 'outcomeId'))
  }

  @Builder
  SheetContent() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll() {
        Column({ space: VSpace.md }) {
          if (this.attaching) {
            this.AttachList()
          } else if (this.editing) {
            this.Editor()
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm, bottom: VSpace.xxl })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
        .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').height('100%')
  }

  @Builder
  TaskList(done: boolean) {
    if ((done ? this.doneTasks : this.openTasks).length) {
      SectionTitle({
        label: (done ? '已完成' : '待办') + '  ' + (done ? this.doneTasks : this.openTasks).length,
        icon: $r('sys.symbol.checkmark_square')
      })
      Column() {
        ForEach(done ? this.doneTasks : this.openTasks, (item: Obj) => {
          TaskLine({
            task: item,
            zone: str(api.user, 'timezone', 'Asia/Shanghai'),
            showMenu: this.paneWidth >= 460,
            selected: this.currentSelectedId() === str(item, 'id'),
            tags: this.tags,
            lists: this.lists,
            open: (id: string) => this.openTask(id),
            check: (task: Obj) => { this.toggleTask(task) },
            shortcut: (task: Obj, action: string, value: string) => { this.shortcutTask(task, action, value) }
          })
        }, (item: Obj) => str(item, 'id') + ':' + str(item, 'status') + ':' + str(item, 'updatedAt') + ':' +
          str(item, 'title') + ':' + str(item, 'dueAt') + ':' + str(item, 'startAt') + ':' +
          num(item, 'priority', 3) + ':' + String(flag(item, 'pinned')) + ':' + str(item, 'listId') + ':' +
          String(this.currentSelectedId() === str(item, 'id')))
      }.width('100%')
    }
  }

  @Builder
  DetailView() {
    ForEach([this.outcome], (row: Obj) => {
      this.Overview(row)
    }, (row: Obj) => str(row, 'id') + ':' + str(row, 'status') + ':' + str(row, 'updatedAt') + ':' +
      str(row, 'name') + ':' + num(row, 'openTaskCount'))
    if (str(this.outcome, 'status') === 'closed') {
      Caption({ label: '此线程已归档，重新打开后会回到进行中列表。' })
    }
    if (str(this.outcome, 'agentSuggestion').trim() && (this.openTasks.length || str(this.outcome, 'ruleNextStep'))) {
      Caption({ label: '助手建议  ' + stamp(str(this.outcome, 'agentUpdatedAt')) })
      AiNotice()
      ProposalText({ body: str(this.outcome, 'agentSuggestion') })
    }
    Heading({ label: str(this.outcome, 'status') === 'closed' ? '最近的下一步' : '下一步' })
    if (this.openTasks.length) {
      ForEach(this.openTasks.slice(0, 1), (task: Obj) => {
        Text(str(task, 'title')).fontSize(VType.body).lineHeight('23fp').fontColor($r('app.color.deep'))
          .width('100%').padding(VSpace.md).backgroundColor($r('app.color.selected')).borderRadius(VRadius.field)
          .onClick(() => this.openTask(str(task, 'id')))
      }, (task: Obj) => str(task, 'id') + ':' + str(task, 'title'))
    } else if (str(this.outcome, 'ruleNextStep')) {
      Caption({ label: str(this.outcome, 'ruleNextStep') })
    } else if (str(this.outcome, 'agentSuggestion').trim()) {
      AiNotice()
      ProposalText({ body: str(this.outcome, 'agentSuggestion') })
    } else {
      Caption({ label: '暂无待办，可添加一项任务。' })
    }
    if (this.cachedMilestones.length) {
      Heading({ label: this.milestoneLabel })
      ForEach(this.cachedMilestones, (item: Obj) => {
        Row({ space: 10 }) {
          Text(str(item, 'status') === 'done' ? '已完成' : '待办').fontSize(VType.label).fontColor($r('app.color.deep'))
          Text(str(item, 'title')).fontSize(VType.body).layoutWeight(1).fontColor($r('app.color.ink'))
            .decoration({ type: str(item, 'status') === 'done' ? TextDecorationType.LineThrough : TextDecorationType.None })
        }.width('100%').constraintSize({ minHeight: VSize.hit })
          .onClick(() => this.openTask(str(item, 'id')))
      }, (item: Obj) => str(item, 'id') + ':' + str(item, 'status') + ':' + str(item, 'title'))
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
      VAction({ label: '新建任务', disabled: this.phase.saving || !this.taskTitle.trim(), tap: () => this.createTask() })
    }.width('100%')
    this.TaskList(false)
    Divider().color($r('app.color.line'))
    SectionTitle({ label: '关联习惯  ' + this.cachedHabits.length, icon: $r('sys.symbol.checkmark_circle') })
    if (this.cachedHabits.length) {
      ForEach(this.cachedHabits, (h: Obj) => {
        Row() {
          Text(str(h, 'name')).fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
          Caption({ label: num(h, 'todayDone') + ' / ' + (num(h, 'targetCount') || num(h, 'todayTotal') || 1) })
        }.constraintSize({ minHeight: VSize.hit }).width('100%')
          .onClick(() => this.go('habits', str(h, 'id')))
      }, (h: Obj) => str(h, 'id') + ':' + num(h, 'todayDone') + ':' + str(h, 'name'))
    } else {
      Caption({ label: '在习惯编辑页关联到此线程后，可在这里查看打卡进度。' })
    }
    Divider().color($r('app.color.line'))
    Row() {
      SectionTitle({ label: '资料  ' + this.cachedMaterials.length, icon: $r('sys.symbol.bookmark') })
      Blank()
      VAction({ label: '关联收集箱', disabled: this.phase.saving, tap: () => this.pickMaterial() })
    }.width('100%')
    if (!this.cachedMaterials.length) {
      Caption({ label: '从收集箱选取资料，集中查看相关内容。' })
    }
    ForEach(this.cachedMaterials, (item: Obj) => {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text(str(item, 'title')).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD)
          Caption({ label: this.materialLabel(item) })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          .onClick(() => this.go('article', str(item, 'id')))
        VAction({ mode: 'plain', label: '解除', disabled: this.phase.saving, tap: () => this.attach(item, true) })
      }.width('100%').constraintSize({ minHeight: VSize.hit })
    }, (item: Obj) => str(item, 'id') + ':' + str(item, 'title'))
    this.TaskList(true)
    if (this.cachedActions.length) {
      Divider().color($r('app.color.line'))
      SectionTitle({ label: '助手活动', icon: $r('sys.symbol.wand_and_stars') })
      ForEach(this.cachedActions, (item: Obj) => {
        Column({ space: 6 }) {
          Caption({ label: stamp(str(item, 'createdAt')) + '  ' + (LABELS[str(item, 'feedback')] || '') })
          if (proposalNotice(item)) {
            AiNotice({ label: proposalNotice(item) })
          }
          ProposalText({ body: proposalBody(item) || LABELS[str(item, 'actionType')] || str(item, 'actionType') })
        }.width('100%').alignItems(HorizontalAlign.Start)
      }, (item: Obj, index: number) => (str(item, 'id') || ('act-' + index)) + ':' + str(item, 'feedback'))
    }
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: VSpace.md }) {
            if (this.detail) {
              if (this.phase.loading && !str(this.outcome, 'id')) {
                VSkeletonRows({ count: 4 })
              } else if (str(this.outcome, 'id')) {
                this.DetailView()
              }
            } else {
              Row({ space: VSpace.md }) {
                Column() {
                  VSegment({
                    labels: ['进行中 ' + this.openThreadCount, '已归档 ' + this.archivedThreadCount],
                    selected: this.archived ? 1 : 0,
                    select: (index: number) => {
                      this.archived = index === 1
                      this.rebuildListCaches()
                    }
                  })
                }.layoutWeight(1).constraintSize({ maxWidth: 320 })
                VAction({ label: '新建线程', disabled: this.phase.saving, tap: () => this.beginEdit({}) })
              }.width('100%').justifyContent(FlexAlign.SpaceBetween)
              if (this.phase.loading && !this.items.length) {
                VSkeletonRows({ count: 4 })
              } else if (!this.phase.loading && !this.phase.loadError && !this.visibleThreads.length) {
                Caption({ label: this.archived ? '没有已归档的线程' : '新建线程，把相关的任务、习惯和资料放在一起。' })
              }
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.visibleThreads, (row: Obj) => {
                  Column() {
                    this.Overview(row)
                  }.width(this.paneWidth >= 560 ? '50%' : '100%')
                    .padding({ right: this.paneWidth >= 560 ? VSpace.md : 0, bottom: VSpace.md })
                }, (row: Obj) => str(row, 'id') + ':' + str(row, 'status') + ':' + str(row, 'updatedAt') + ':' +
                  str(row, 'name') + ':' + num(row, 'openTaskCount') + ':' + str(row, 'agentState'))
              }.width('100%')
            }
          }.width('100%').constraintSize({ maxWidth: this.detail ? 760 : 1100 }).alignItems(HorizontalAlign.Start)
            .padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg)
        }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.sheetOpen && !this.phase.saving)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
      .bindSheet($$this.sheetOpen, this.SheetContent(), {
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
                this.closeSheet(true)
                action.dismiss()
              }
            })
            return
          }
          this.closeSheet(true)
          action.dismiss()
        },
        onDisappear: () => {
          this.closeSheet(false)
        }
      })
  }
}
