import { VScroll } from '../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VShadow } from '../design/Tokens'
import { VAction, VIconButton, VSegment, VSectionHeader } from '../design/Controls'
import { VAvatar } from '../design/Rows'
import { vToast, VSkeletonRows } from '../design/Feedback'
import { LengthMetrics } from '@kit.ArkUI'
import { api, ApiError } from '../core/Api'
import { CoalescedRunner, createCoalescedRunner } from '../core/Coalesce'
import { DROP_TYPES, extractDrop } from '../core/DropHelper'
import { guard } from '../core/Guard'
import { sync, SyncDelta } from '../core/Sync'
import { taskWrites } from '../core/TaskWrites'
import { visionOcr } from '../core/VisionOcr'
import { Obj, flag, num, obj, rows, str } from '../core/Json'
import { DateField, TaskLine, toggleTask, markTask } from './tasks/Controls'
import { AiNotice } from './AiNotice'
import { TaskEditor } from './tasks/Editor'
import { Schedule } from './tasks/Schedule'
import { Today } from './tasks/Today'
import { Lists } from './tasks/Lists'
import {
  calendarDays, calendarPath, draftDay, quickCreate, listPath, localStamp, newestTasks, newerVersion, openToday, ordered, TaskDates,
  canParseTask, inTaskList, postponePatch, PRIORITY, shortcutPatch,
  shiftDay, SMART_IDS, SMART_NAMES, taskSections, TaskSection, todayIn, versionedPatch, WEEK
} from './tasks/Model'

const SORT = ['sortOrder', 'updatedAt', 'createdAt', 'dueAt', 'title']
const SORT_LABELS = ['原有顺序', '更新时间', '创建时间', '截止时间', '标题']
const BOARD = ['todo', 'doing', 'done']
const BOARD_LABELS = ['待办', '进行中', '已完成']
const VIEWS = ['列表', '看板', '周']
const QUICK_TIMES = ['09:00', '14:00', '18:00', '21:00']
const PARSE_STAGES = ['理解任务意图…', '提取时间与优先级…', '匹配清单与标签…']

function sectionKey(group: TaskSection): string {
  return group.key
}

function rowStamp(row: Obj): string {
  return str(row, 'id') + ':' + str(row, 'status') + ':' + str(row, 'updatedAt') + ':' +
    str(row, 'title') + ':' + str(row, 'dueAt') + ':' + num(row, 'priority', 3) + ':' +
    (flag(row, 'pinned') ? '1' : '0')
}

class TaskRowSource implements IDataSource {
  private listeners: DataChangeListener[] = []
  private rows: Obj[] = []

  update(items: Obj[]): void {
    if (!this.rows.length && !items.length) return
    if (this.rows.length > 0 && items.length >= this.rows.length) {
      let samePrefix = true
      for (let i = 0; i < this.rows.length; i++) {
        if (rowStamp(this.rows[i]) !== rowStamp(items[i])) {
          samePrefix = false
          break
        }
      }
      if (samePrefix) {
        if (items.length === this.rows.length) return
        const start = this.rows.length
        this.rows = items
        for (let i = start; i < items.length; i++) {
          this.listeners.forEach((listener: DataChangeListener) => listener.onDataAdd(i))
        }
        return
      }
    }
    this.rows = items
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }

  totalCount(): number {
    return this.rows.length
  }

  getData(index: number): Obj {
    return this.rows[index]
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((current: DataChangeListener) => current !== listener)
  }
}

@Component
export struct Tasks {
  @Prop pageKey: number = 0
  @Prop draftTab: string = ''
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop selectedKey: number = 0
  @Prop route: string
  @Prop entityId: string
  @Prop initialTitle: string = ''
  @Prop initialList: string = ''
  @Prop initialDay: string = ''
  onDraftContext: (list: string, day: string) => void = () => {}
  @Prop @Watch('onRevision') revision: number
  @Prop paneWidth: number
  @Prop selectedId: string = ''
  @Prop showProfile: boolean = false
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State private listId: string = 'smart:today'
  @State private items: Obj[] = []
  @State private lists: Obj[] = []
  @State private tags: Obj[] = []
  @State private counts: Obj = {}
  @State private dashboard: Obj = {}
  @State private instances: Obj[] = []
  @State private day: string = ''
  @State private today: string = ''
  @State private zone: string = 'UTC'
  @State private cursor: string = ''
  @State private loading: boolean = false
  @State private pulling: boolean = false
  @State private todayVersion: number = 0
  private energyDirty: boolean = false
  private energySaving: boolean = false
  private closed: boolean = false
  @State private loaded: boolean = false
  @State private busy: boolean = false
  @State private error: string = ''
  @State private showLists: boolean = false
  @State private options: boolean = false
  @State private done: boolean = false
  @State private doneOpen: boolean = false
  @State private view: number = 0
  @State private sort: string = 'updatedAt'
  @State private asc: boolean = false
  @State private quick: string = ''
  @State private priority: number = -1
  @State private quickStamp: string = 'preset'
  @State private quickDayOnly: boolean = true
  @State private quickTags: string[] = []
  @State private parse: boolean = true
  @State private quickTag: string = ''
  @State private creating: boolean = false
  @State private takingLong: boolean = false
  @State private parseStage: number = 0
  @State private pendingIds: string[] = []
  @State private extra: boolean = false
  @State private dropHover: boolean = false
  @State private dropNote: string = ''
  @State private scanningOcr: boolean = false
  @State private similar: Obj[] = []
  @State private similarOpen: boolean = false
  @State private undo: string = ''
  @State private undoId: string = ''
  @State private cachedVisible: Obj[] = []
  @State private cachedSections: TaskSection[] = []
  @State private cachedTodo: Obj[] = []
  @State private cachedDoing: Obj[] = []
  @State private cachedDone: Obj[] = []
  @State private cachedDelayed: Obj[] = []
  @State private cachedWeekDays: string[] = []
  @State private cachedWeekDots: string[] = []
  private taskLookup: Map<string, Obj> = new Map<string, Obj>()
  private sectionSources: Map<string, TaskRowSource> = new Map<string, TaskRowSource>()
  private visibleSource: TaskRowSource = new TaskRowSource()
  private todoSource: TaskRowSource = new TaskRowSource()
  private doingSource: TaskRowSource = new TaskRowSource()
  private deferredView: boolean = false
  private deferredLoad: boolean = false
  private doneSource: TaskRowSource = new TaskRowSource()
  private pendingChecks: Map<string, Promise<boolean>> = new Map<string, Promise<boolean>>()
  private undoTask: Obj | null = null
  private undoSnapshot: Obj | null = null
  private timer: number = -1
  private parseStageTimer: number = -1
  private generation: number = 0
  private pageCount: number = 1
  private deltaMergedAt: number = 0
  private removedVersions: Map<string, string> = new Map()
  private changedDuringLoad: Set<string> = new Set()
  private refreshRunner: CoalescedRunner = createCoalescedRunner()
  private unsubDelta: () => void = () => {}
  private unsubWrites: () => void = () => {}

  aboutToAppear(): void {
    this.closed = false
    if (this.route === 'task' || this.route === 'schedule') return
    if (this.entityId && this.route === 'todos') this.listId = this.entityId
    guard.set(this.route, this.entityId, () => this.leave(), undefined, this.pageKey)
    this.unsubDelta = sync.addDeltaListener((delta: SyncDelta) => this.onDelta(delta))
    this.unsubWrites = taskWrites.subscribe((id: string) => {
      // runCheck applies both transitions itself. Other panes still need overlays.
      if (!this.closed && !this.pendingChecks.has(id)) this.rebuildView()
    })
    this.refresh()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.generation++
    clearTimeout(this.timer)
    clearInterval(this.parseStageTimer)
    this.parseStageTimer = -1
    this.unsubDelta()
    this.unsubDelta = () => {}
    this.unsubWrites()
    this.unsubWrites = () => {}
    if (this.route !== 'task' && this.route !== 'schedule') guard.clear(this.route, this.entityId, this.pageKey)
  }

  private onPaneActive(): void {
    if (!this.paneActive) {
      this.deltaMergedAt = 0
      if (this.loading) {
        this.generation++
        this.loading = false
        this.deferredLoad = true
      }
      return
    }
    if (this.deferredLoad) this.refresh()
    else if (this.deferredView) this.rebuildView()
  }

  private onRevision(): void {
    if (this.route === 'todos' && !this.listId.startsWith('smart:') && this.view !== 2 &&
      this.loaded && Date.now() - this.deltaMergedAt < 600) {
      return
    }
    this.refresh()
  }

  private onDelta(delta: SyncDelta): void {
    if (this.closed || this.route === 'task' || this.route === 'schedule') return
    if (delta.dayChanged || !this.paneActive) {
      if (delta.dayChanged || delta.tasks.length) {
        this.generation++
        this.loading = false
        this.pageCount = 1
        this.deferredLoad = true
        this.deltaMergedAt = 0
      }
      return
    }
    const dashboard = this.route === 'today'
    if (!this.loaded || !delta.tasks.length) return
    const listId = this.listId
    const lists = this.lists
    const today = this.today
    const zone = this.zone
    const byId = new Map<string, Obj>()
    const current = dashboard ? rows(this.dashboard, 'tasks') : this.items
    for (const row of current) byId.set(str(row, 'id'), row)
    let changed = false
    for (const row of delta.tasks) {
      const id = str(row, 'id')
      if (!id) continue
      const prev = byId.get(id)
      const version = str(row, 'updatedAt')
      if (prev && newerVersion(str(prev, 'updatedAt'), version)) continue
      if (this.blocked(id, version)) continue
      if (!inTaskList(row, listId, today, zone, lists, dashboard)) {
        // A stale page may arrive after a delete, completion or move between lists.
        if (this.loading || prev) this.removedVersions.set(id, version)
        if (byId.delete(id)) changed = true
      } else {
        this.removedVersions.delete(id)
        if (this.loading) this.changedDuringLoad.add(id)
        byId.set(id, row)
        changed = true
      }
    }
    this.deltaMergedAt = Date.now()
    if (changed) {
      this.setRows(Array.from(byId.values()))
      this.rebuildView()
    }
  }

  private blocked(id: string, version: string): boolean {
    const removed = this.removedVersions.get(id)
    return removed !== undefined && !newerVersion(version, removed)
  }

  private setRows(tasks: Obj[], dashboard?: Obj): void {
    if (this.route === 'today') {
      const data = this.cloneObj(dashboard ?? this.dashboard)
      data.tasks = tasks
      this.dashboard = data
      this.items = tasks.filter((task: Obj) => !task.habitId && openToday(task, this.today, this.zone))
    } else {
      this.items = tasks
    }
  }

  private mergePage(page: Obj[], keepPages: boolean): Obj[] {
    const current = this.route === 'today' ? rows(this.dashboard, 'tasks') : this.items
    const retained = keepPages ? current : current.filter((row: Obj) => this.changedDuringLoad.has(str(row, 'id')))
    const merged = newestTasks(retained.concat(page), current)
    return merged.filter((task: Obj) => !task.deletedAt && task.status !== 'canceled' &&
      !this.blocked(str(task, 'id'), str(task, 'updatedAt')))
  }

  private scheduleUndoHide(): void {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      this.undo = ''
      this.undoTask = null
      this.undoSnapshot = null
    }, 6500)
  }

  private async leave(): Promise<boolean> {
    if (this.energySaving || this.creating) return false
    if (!this.energyDirty && !this.quick.trim() && !this.quickTag.trim() && !this.quickTags.length && this.priority < 0 && this.quickStamp === 'preset') return true
    if (this.busy) return false
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '放弃尚未保存的输入？',
        message: this.energyDirty ? '心情或精力备注尚未记录，离开会丢弃这些输入和任务草稿。' :
          this.quick || '日期、标签或优先级尚未提交。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃', action: () => resolve(true) }, cancel: () => resolve(false)
      })
    })
  }

  private selectedLabel(): string {
    if (SMART_IDS.includes(this.listId)) return SMART_NAMES[SMART_IDS.indexOf(this.listId)]
    const row = this.lists.find((item: Obj) => str(item, 'id') === this.listId)
    return row ? str(row, 'name') : '清单'
  }

  private shareContext(): void {
    if (!this.closed) this.onDraftContext(this.listId, draftDay(this.listId, this.view === 2, this.day, this.today))
  }

  private refresh(): Promise<void> {
    if (this.route === 'task' || this.route === 'schedule') return Promise.resolve()
    return this.refreshRunner(() => this.runRefresh())
  }

  private async runRefresh(): Promise<void> {
    if (this.closed || this.route === 'task' || this.route === 'schedule') return
    if (!this.paneActive) {
      this.deferredLoad = true
      return
    }
    this.deferredLoad = false
    const seq = ++this.generation
    this.loading = true
    this.changedDuringLoad.clear()
    const priorZone = this.zone
    this.zone = str(api.user, 'timezone', 'UTC')
    const prior = this.today
    this.today = todayIn(this.zone)
    if (!this.day || this.day === prior) this.day = this.today
    this.shareContext()
    const todayView = this.route === 'today'
    // onDelta maintains membership of the loaded tail between head reads.
    // Pull-to-refresh and a new local day always start a fresh cursor chain.
    const keepPages = this.pageCount > 1 && !this.pulling && this.today === prior && priorZone === this.zone
    if (!keepPages) this.removedVersions.clear()
    if (todayView) {
      // Labels and tags can arrive independently after the first actionable rows.
      api.getShared('/lists').then((data: Obj) => {
        if (!this.closed && seq === this.generation) this.lists = rows(data)
      }).catch(() => {})
      api.getShared('/tags').then((data: Obj) => {
        if (!this.closed && seq === this.generation) this.tags = rows(data)
      }).catch(() => {})
    }
    try {
      const result = await Promise.all([
        todayView ? api.getShared('/today') : api.get(listPath(this.listId)),
        todayView ? Promise.resolve<Obj>({}) : api.getShared('/lists'),
        todayView ? Promise.resolve<Obj>({}) : api.getShared('/tags'),
        todayView ? Promise.resolve<Obj>({}) : api.get('/tasks/counts'),
        this.listId === 'smart:today' && !todayView ? api.get(listPath('smart:done')).catch((): Obj => ({})) :
          Promise.resolve<Obj>({}),
        this.view === 2 ? api.get(calendarPath(this.week(), this.zone)) : Promise.resolve<Obj>({})
      ])
      if (this.closed || seq !== this.generation) return
      if (!this.paneActive) {
        this.deferredLoad = true
        return
      }
      if (!todayView) {
        this.lists = rows(result[1])
        this.tags = rows(result[2])
      }
      this.counts = obj(result[3], 'counts')
      this.instances = rows(result[5], 'instances')
      let head = todayView ? rows(result[0], 'tasks') : rows(result[0])
      let cursor = str(result[0], 'nextCursor')
      if (todayView && result[0].nextCursor === undefined && head.length === 100) {
        // Older /today responses have no cursor. Use the matching task page.
        const legacy = await api.get(listPath('smart:today')).catch((): Obj => ({}))
        if (this.closed || !this.paneActive || seq !== this.generation) return
        if (Array.isArray(legacy.items)) head = rows(legacy)
        cursor = str(legacy, 'nextCursor')
      }
      const completed = rows(result[4]).filter((task: Obj) => task.status === 'done' &&
        localStamp(str(task, 'completedAt'), this.zone).slice(0, 10) === this.today)
      const retain = keepPages && !!cursor
      const tasks = this.mergePage(head.concat(completed), retain)
      this.setRows(tasks, result[0])
      if (todayView) this.todayVersion++
      if (!retain) {
        this.cursor = cursor
        this.pageCount = 1
      }
      this.loaded = true
      this.error = ''
      this.rebuildView()
    } catch (err) {
      if (!this.closed && seq === this.generation) this.error = (err as Error).message
    } finally {
      if (!this.closed && seq === this.generation) this.loading = false
    }
  }

  private async more(): Promise<void> {
    if (this.closed || !this.paneActive || !this.cursor || this.loading) return
    const seq = this.generation
    this.loading = true
    this.changedDuringLoad.clear()
    try {
      const page = await api.get(listPath(this.listId, this.cursor))
      if (this.closed || !this.paneActive || seq !== this.generation) return
      this.setRows(this.mergePage(rows(page), true))
      this.error = ''
      this.cursor = str(page, 'nextCursor')
      this.pageCount++
      this.rebuildView()
    } catch (err) {
      if (this.closed || seq !== this.generation) return
      if (err instanceof ApiError && err.status === 400 && err.code === 'VALIDATION_ERROR') {
        this.pageCount = 1
        this.cursor = ''
        await this.refresh()
      } else this.error = (err as Error).message
    } finally {
      if (seq === this.generation) this.loading = false
    }
  }

  private isPending(id: string): boolean {
    return this.pendingIds.includes(id)
  }

  private addPending(id: string): void {
    if (!this.pendingIds.includes(id)) this.pendingIds = this.pendingIds.concat([id])
  }

  private removePending(id: string): void {
    this.pendingIds = this.pendingIds.filter((item: string) => item !== id)
  }

  private cloneObj(src: Obj): Obj {
    const copy: Obj = {}
    for (const key of Object.keys(src)) copy[key] = src[key]
    return copy
  }

  private async mutate(action: () => Promise<void>): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      await action()
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private applyTask(updated: Obj): void {
    if (!updated.id) return
    // Invalidate reads that began before the mutation was acknowledged. The API
    // broadcasts another refresh, but the new value should be visible immediately.
    this.generation++
    this.loading = false
    if (this.route === 'today') {
      const data: Obj = {}
      for (const key of Object.keys(this.dashboard)) data[key] = this.dashboard[key]
      const tasks = rows(this.dashboard, 'tasks').filter((task: Obj) => task.id !== updated.id)
      const wasVisible = this.items.some((task: Obj) => task.id === updated.id)
      const visible = openToday(updated, this.today, this.zone)
      if (visible) tasks.push(updated)
      if (typeof data.taskTotal === 'number') {
        data.taskTotal = Math.max(0, num(data, 'taskTotal') + (visible && !updated.habitId ? 1 : 0) - (wasVisible ? 1 : 0))
      }
      this.setRows(tasks, data)
    } else {
      const exists = this.items.some((row: Obj) => row.id === updated.id)
      const next = exists
        ? this.items.map((row: Obj) => row.id === updated.id ? updated : row)
        : this.items.concat([updated])
      this.items = next.filter((row: Obj) => !row.deletedAt && row.status !== 'canceled')
    }
    this.rebuildView()
  }

  private async beforeAction(task: Obj): Promise<Obj | null> {
    const id = str(task, 'id')
    if (!id || this.closed) return null
    if (id !== this.selectedId) return task
    // A split-pane action can arrive before the editor's debounce timer fires.
    // Complete the editor's leave check and base this action on its acknowledged row.
    const owner = str(api.user, 'id')
    if (!await guard.allow('task', id, this.selectedKey) || owner !== str(api.user, 'id') || this.closed) return null
    const latest = await api.get('/tasks/' + id)
    if (this.closed || latest.id !== id || latest.deletedAt || owner !== str(api.user, 'id')) return null
    return latest
  }

  private check(task: Obj): Promise<boolean> {
    const id = str(task, 'id')
    if (!id || this.closed || this.isPending(id) || taskWrites.hasPending(id)) return Promise.resolve(false)
    const list = this.listId
    this.addPending(id)
    this.error = ''
    let ok = false
    const run: Promise<boolean> = taskWrites.enqueue(id, async (): Promise<void> => {
      ok = await this.runCheck(task, id, list)
    }).then((): boolean => ok).catch((): boolean => false)
    this.pendingChecks.set(id, run)
    return run
  }

  private async runCheck(task: Obj, id: string, list: string): Promise<boolean> {
    let live: Obj | null = null
    let appliedOptimistic = false
    let completing = false
    try {
      live = await this.beforeAction(task)
      if (!live || list !== this.listId || this.closed) return false
      if (live.status === 'canceled' || (task.status === 'done') !== (live.status === 'done')) {
        this.applyTask(live)
        return false
      }
      completing = str(live, 'status') !== 'done'
      const completedAt = completing ? new Date().toISOString() : null
      const optimistic = this.cloneObj(live)
      optimistic.status = completing ? 'done' : 'todo'
      optimistic.completedAt = completedAt
      const localPatch: Obj = {}
      localPatch['status'] = optimistic.status
      localPatch['completedAt'] = completedAt
      taskWrites.applyLocal(id, localPatch)
      this.applyTask(optimistic)
      appliedOptimistic = true
      if (completing) {
        this.undoId = id
        this.undoTask = live
        const snap: Obj = {}
        snap['dueAt'] = live['dueAt'] ?? null
        snap['startAt'] = live['startAt'] ?? null
        snap['reminderAt'] = live['reminderAt'] ?? null
        this.undoSnapshot = snap
        this.undo = '__pending__'
        this.scheduleUndoHide()
        vToast.success('已完成任务', str(live, 'title'), '撤销', () => { this.reopen() })
      }
      const result = await toggleTask(live)
      taskWrites.clearLocal(id)
      if (this.closed) return true
      const completionId = str(obj(result, 'undo'), 'completionId')
      if (completing && this.undoId === id) {
        this.undo = completionId
        if (this.undo) {
          this.scheduleUndoHide()
        } else {
          clearTimeout(this.timer)
          this.undoTask = null
          this.undoSnapshot = null
        }
      }
      if (list === this.listId) {
        this.applyTask(obj(result, 'task').id ? obj(result, 'task') : result)
      }
      return true
    } catch (err) {
      taskWrites.clearLocal(id)
      if (!this.closed) {
        if (appliedOptimistic && live && list === this.listId) this.applyTask(live)
        if (completing && this.undoId === id) {
          clearTimeout(this.timer)
          this.undo = ''
          this.undoTask = null
          this.undoSnapshot = null
        }
        const msg = (err as Error).message
        this.error = msg
        vToast.error(msg)
      }
      return false
    } finally {
      this.pendingChecks.delete(id)
      this.removePending(id)
    }
  }

  private async shortcut(task: Obj, action: string, value: string): Promise<void> {
    const id = str(task, 'id')
    if (!id || this.isPending(id) || taskWrites.hasPending(id)) return
    if (action === 'delete') {
      const owner = str(api.user, 'id')
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: '删除任务？', message: str(task, 'title'),
          buttons: [{ text: '取消', color: $r('app.color.muted') }, { text: '删除', color: $r('app.color.danger') }]
        })
        if (result.index !== 1 || owner !== str(api.user, 'id')) return
        if (this.selectedId === id && !await guard.allow('task', id, this.selectedKey)) return
      } catch {
        return
      }
      if (this.isPending(id) || taskWrites.hasPending(id)) return
      this.addPending(id)
      this.error = ''
      try {
        await taskWrites.enqueue(id, async () => {
          if (owner !== str(api.user, 'id') || this.closed) return
          const delPatch: Obj = {}
          delPatch['deletedAt'] = new Date().toISOString()
          taskWrites.applyLocal(id, delPatch)
          try {
            await api.del('/tasks/' + id)
          } finally {
            taskWrites.clearLocal(id)
          }
          if (!this.closed) {
            this.applyTask({ id: id, deletedAt: true })
            vToast.success('已删除任务')
            if (this.selectedId === id) this.go(this.route, this.entityId)
          }
        })
      } catch (err) {
        if (!this.closed) {
          this.error = (err as Error).message
          vToast.error(this.error)
        }
      } finally {
        this.removePending(id)
      }
      return
    }
    this.addPending(id)
    this.error = ''
    try {
      await taskWrites.enqueue(id, async () => {
        const live = await this.beforeAction(task)
        if (!live) return
        if (action === 'pin' && Boolean(live.pinned) !== Boolean(task.pinned)) {
          this.applyTask(live)
          return
        }
        const patch = shortcutPatch(live, action, value, this.zone)
        if (!Object.keys(patch).length) return
        taskWrites.applyLocal(id, patch)
        try {
          const updated = await api.patch('/tasks/' + id, patch)
          taskWrites.clearLocal(id)
          if (!this.closed) this.applyTask(updated)
        } catch (err) {
          taskWrites.clearLocal(id)
          throw err as Error
        }
      })
    } catch (err) {
      if (!this.closed) {
        this.error = (err as Error).message
        vToast.error(this.error)
      }
    } finally {
      this.removePending(id)
    }
  }

  private async reopen(): Promise<void> {
    const id = this.undoId
    if (!id) return
    const inflight = this.pendingChecks.get(id)
    if (inflight) await inflight
    if (this.isPending(id)) return
    const completionId = this.undo
    if (!completionId) return
    const prev = this.items.find((row: Obj) => str(row, 'id') === id)
    const savedUndoTask = this.undoTask
    const savedSnapshot = this.undoSnapshot
    const restoreBase = prev ?? savedUndoTask
    if (this.closed) {
      this.undo = ''
      this.undoTask = null
      this.undoSnapshot = null
      clearTimeout(this.timer)
      const localPatch: Obj = {}
      localPatch['status'] = 'todo'
      localPatch['completedAt'] = null
      if (savedSnapshot) {
        localPatch['dueAt'] = savedSnapshot.dueAt
        localPatch['startAt'] = savedSnapshot.startAt
        localPatch['reminderAt'] = savedSnapshot.reminderAt
      }
      taskWrites.applyLocal(id, localPatch)
      taskWrites.enqueue(id, async (): Promise<void> => {
        if (completionId === '__pending__') {
          await api.patch('/tasks/' + id, restoreBase ? versionedPatch(restoreBase, { status: 'todo' }) : { status: 'todo' })
        } else {
          await api.post('/tasks/' + id + '/uncomplete', { completionId: completionId })
        }
      }).then(() => {
        taskWrites.clearLocal(id)
      }).catch((err: Error) => {
        taskWrites.clearLocal(id)
        vToast.error(err.message || '撤销失败，请重试')
      })
      return
    }
    this.addPending(id)
    this.error = ''
    vToast.dismiss()
    this.undo = ''
    this.undoTask = null
    this.undoSnapshot = null
    clearTimeout(this.timer)
    if (restoreBase) {
      const optimistic = this.cloneObj(restoreBase)
      optimistic.status = 'todo'
      optimistic.completedAt = null
      const localPatch: Obj = {}
      localPatch['status'] = 'todo'
      localPatch['completedAt'] = null
      if (savedSnapshot) {
        optimistic.dueAt = savedSnapshot.dueAt
        optimistic.startAt = savedSnapshot.startAt
        optimistic.reminderAt = savedSnapshot.reminderAt
        localPatch['dueAt'] = savedSnapshot.dueAt
        localPatch['startAt'] = savedSnapshot.startAt
        localPatch['reminderAt'] = savedSnapshot.reminderAt
      }
      taskWrites.applyLocal(id, localPatch)
      this.applyTask(optimistic)
    }
    try {
      let result: Obj = {}
      await taskWrites.enqueue(id, async (): Promise<void> => {
        result = completionId === '__pending__'
          ? await api.patch('/tasks/' + id, restoreBase ? versionedPatch(restoreBase, { status: 'todo' }) : { status: 'todo' })
          : await api.post('/tasks/' + id + '/uncomplete', { completionId: completionId })
      })
      taskWrites.clearLocal(id)
      if (!this.closed) {
        this.applyTask(obj(result, 'task').id ? obj(result, 'task') : result)
      }
    } catch (err) {
      taskWrites.clearLocal(id)
      if (!this.closed) {
        if (prev) {
          this.applyTask(prev)
        } else if (restoreBase) {
          const doneCopy = this.cloneObj(restoreBase)
          doneCopy.status = 'done'
          this.applyTask(doneCopy)
        }
        this.undoTask = savedUndoTask
        this.undoSnapshot = savedSnapshot
        this.undo = completionId
        this.scheduleUndoHide()
        this.error = (err as Error).message
        vToast.error(this.error)
      }
    } finally {
      this.removePending(id)
    }
  }

  private willParse(): boolean {
    return this.parse && canParseTask(api.user, this.quickStamp, this.quickTags)
  }

  private async addQuickTag(): Promise<void> {
    const name = this.quickTag.trim()
    if (!name) return
    await this.mutate(async () => {
      let tag = this.tags.find((row: Obj) => str(row, 'name').toLowerCase() === name.toLowerCase())
      if (!tag) {
        tag = await api.post('/tags', { name: name })
        this.tags = this.tags.concat([tag])
      }
      const id = str(tag, 'id')
      if (!this.quickTags.includes(id)) this.quickTags = this.quickTags.concat([id])
      this.quickTag = ''
    })
  }

  private async create(): Promise<void> {
    if (!this.quick.trim()) return
    await this.mutate(async () => {
      const inbox = this.lists.find((row: Obj) => str(row, 'kind') === 'inbox')
      const id = this.listId.startsWith('smart:') ? (inbox ? str(inbox, 'id') : '') : this.listId
      const parse = this.willParse()
      const day = draftDay(this.listId, this.view === 2, this.day, this.today)
      const input = quickCreate(this.quick, id, this.listId, this.zone, day, this.quickStamp,
        this.quickDayOnly, this.quickTags, this.priority, parse)
      if (this.quickTag.trim()) throw new Error('请先添加或清空新标签')
      if (!parse && this.quick.trim().length > 500) throw new Error('任务标题请控制在 500 个字符以内')
      this.creating = true
      this.takingLong = false
      this.parseStage = 0
      const slow = setTimeout(() => { this.takingLong = true }, 8000)
      if (parse) {
        clearInterval(this.parseStageTimer)
        this.parseStageTimer = setInterval(() => {
          this.parseStage = (this.parseStage + 1) % PARSE_STAGES.length
        }, 1800)
      }
      let task: Obj
      try {
        task = await api.post(parse ? '/tasks/from-text' : '/tasks', input)
      } finally {
        clearTimeout(slow)
        clearInterval(this.parseStageTimer)
        this.parseStageTimer = -1
        this.parseStage = 0
        this.creating = false
      }
      markTask('createdTask')
      this.quick = ''
      this.dropNote = ''
      this.extra = false
      this.priority = -1
      this.quickStamp = 'preset'
      this.quickDayOnly = true
      this.quickTags = []
      this.similar = rows(task, 'similarOpenTasks')
      this.similarOpen = this.similar.length > 0
      vToast.success('已添加任务', str(task, 'title'))
    })
  }

  private firstLine(text: string, limit: number): string {
    const lines = text.split(/\r?\n/).map((line: string) => line.trim()).filter((line: string) => Boolean(line))
    const head = lines.length ? lines[0] : text.trim()
    return head.length > limit ? head.slice(0, limit) : head
  }

  private handleDrop(event: DragEvent): void {
    this.dropHover = false
    const dropped = extractDrop(event)
    if (!dropped) return
    const title = dropped.title.trim()
    const text = dropped.text.trim()
    const url = dropped.url.trim()
    const limit = this.willParse() ? 2000 : 500
    let next = ''
    let note = ''
    if (title) {
      next = title.length > limit ? title.slice(0, limit) : title
      if (url && !next.includes(url)) {
        note = '已提取拖拽标题（来源链接：' + url + '）'
      } else if (text && text !== title) {
        note = '已提取拖拽标题，点提交即可创建'
      }
    } else if (text) {
      const single = this.firstLine(text, limit)
      next = this.willParse() && text.length <= limit ? text : single
      if (url && !next.includes(url)) {
        note = '已提取拖拽内容（来源链接：' + url + '）'
      } else if (text.includes('\n') && next !== text) {
        note = '已截取首行作为待办标题，点提交即可创建'
      }
    } else if (url) {
      next = url.length > limit ? url.slice(0, limit) : url
      note = '已填入拖拽链接，可补充标题后提交'
    }
    if (!next) return
    this.quick = next
    this.dropNote = note
    if (note) this.extra = true
    event.setResult(DragResult.DRAG_SUCCESSFUL)
    vToast.success('已填入待办内容，点提交即可创建')
  }

  private async scanQuickOcr(): Promise<void> {
    if (this.scanningOcr || this.busy || this.closed) return
    this.scanningOcr = true
    try {
      const recognized = await visionOcr.pickAndRecognize()
      if (this.closed || !recognized || !recognized.trim()) return
      const raw = recognized.trim()
      const limit = this.willParse() ? 2000 : 500
      const candidate = this.willParse()
        ? (raw.length > limit ? raw.slice(0, limit) : raw)
        : this.firstLine(raw, limit)
      if (!candidate) return
      this.quick = candidate
      this.dropNote = ''
      vToast.success('已识别图片文字')
    } catch (err) {
      if (!this.closed) vToast.error((err as Error).message || '识图失败')
    } finally {
      if (!this.closed) this.scanningOcr = false
    }
  }

  private postpone(): void {
    const overdueItems = this.cachedDelayed
    const owner = str(api.user, 'id')
    const list = this.listId
    this.getUIContext().showAlertDialog({
      title: '将 ' + overdueItems.length + ' 项移至今天？',
      message: '只调整截止日期，保留原来的开始时间和截止时刻。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '移至今天', action: () => this.mutate(async () => {
        let failed = 0
        for (const row of overdueItems) {
          if (owner !== str(api.user, 'id') || list !== this.listId || this.closed) return
          try {
            const live = await this.beforeAction(row)
            if (!live) { failed++; continue }
            const zone = str(live, 'timezone', this.zone)
            const patch = postponePatch(live, todayIn(zone), zone)
            if (!Object.keys(patch).length) continue
            const result = await api.patch('/tasks/' + str(row, 'id'), patch)
            if (owner === str(api.user, 'id') && list === this.listId && !this.closed) this.applyTask(result)
          } catch {
            failed++
          }
        }
        if (failed) throw new Error(failed + ' 项未能延期，请刷新后重试')
      }) }
    })
  }

  private select(id: string): void {
    this.generation++
    this.loading = false
    this.deltaMergedAt = 0
    this.removedVersions.clear()
    this.listId = id
    this.done = id === 'smart:done'
    this.doneOpen = false
    this.pageCount = 1
    this.showLists = false
    this.items = []
    this.cursor = ''
    this.loaded = false
    this.rebuildView()
    this.refresh()
  }

  private week(): string[] {
    return calendarDays(this.day, 'week', num(api.user, 'weekStartsOn', 1))
  }

  private weekDot(day: string): boolean {
    return this.cachedWeekDots.includes(day)
  }

  private boardItems(status: string): Obj[] {
    if (status === 'todo') return this.cachedTodo
    if (status === 'doing') return this.cachedDoing
    return this.cachedDone
  }

  private sourceForSection(key: string): TaskRowSource {
    let source = this.sectionSources.get(key)
    if (!source) {
      source = new TaskRowSource()
      this.sectionSources.set(key, source)
    }
    return source
  }

  private rebuildView(): void {
    if (!this.paneActive) {
      this.deferredView = true
      return
    }
    this.deferredView = false
    const dates = new TaskDates()
    const board = this.view === 1
    const grouped = this.route === 'todos' && this.view === 0
    const week = this.view === 2
    const selected = new Set<string>()
    const weekDays = week && this.day ? this.week() : []
    const weekDotSet = new Set<string>()
    for (const row of week ? this.instances : []) {
      const occDay = localStamp(str(row, 'occurrenceAt'), this.zone).slice(0, 10)
      if (occDay) weekDotSet.add(occDay)
      if (occDay === this.day) selected.add(str(row, 'taskId'))
    }
    const childLists = new Set<string>()
    if (!this.listId.startsWith('smart:')) {
      for (const list of this.lists) {
        if (list.parentId === this.listId) childLists.add(str(list, 'id'))
      }
    }
    const overlaidItems = this.items
      .map((row: Obj) => taskWrites.overlay(row))
      .filter((row: Obj) => !str(row, 'deletedAt') && str(row, 'status') !== 'canceled')
    const wantDone = this.listId === 'smart:done' || this.done
    const mainFiltered: Obj[] = []
    const todoFiltered: Obj[] = []
    const doingFiltered: Obj[] = []
    const doneFiltered: Obj[] = []
    for (const row of overlaidItems) {
      if (this.listId === 'smart:done' && row.status !== 'done') continue
      if (this.listId === 'smart:today') {
        if (row.status === 'done') {
          if (row.completedAt && dates.day(str(row, 'completedAt'), this.zone) !== this.today) continue
        } else if (!openToday(row, this.today, this.zone, dates)) continue
      } else if (!this.listId.startsWith('smart:') && row.listId !== this.listId &&
        !childLists.has(str(row, 'listId'))) continue

      const status = str(row, 'status')
      if (board && status === 'todo') todoFiltered.push(row)
      else if (board && status === 'doing') doingFiltered.push(row)
      else if (status === 'done') doneFiltered.push(row)

      const dueDay = week ? dates.day(str(row, 'dueAt'), this.zone) : ''
      if (dueDay && (wantDone ? status === 'done' : status !== 'done' && status !== 'canceled')) {
        weekDotSet.add(dueDay)
      }

      if (this.view === 2) {
        if (selected.has(str(row, 'id')) || dueDay === this.day) mainFiltered.push(row)
      } else if (!board && (status === 'done') === wantDone) {
        mainFiltered.push(row)
      }
    }
    const lookup = new Map<string, Obj>()
    for (const row of overlaidItems) lookup.set(str(row, 'id'), row)
    this.taskLookup = lookup

    const vis: Obj[] = board || !mainFiltered.length ? [] : ordered(mainFiltered, this.sort, this.asc, this.zone, dates)
    const sections: TaskSection[] = grouped ? taskSections(vis, this.lists, this.listId, this.zone, wantDone, dates) : []
    this.cachedVisible = vis
    this.cachedSections = sections
    this.cachedTodo = board ? ordered(todoFiltered, this.sort, this.asc, this.zone, dates) : []
    this.cachedDoing = board ? ordered(doingFiltered, this.sort, this.asc, this.zone, dates) : []
    const showDone = board || (grouped && this.listId.startsWith('smart:') && !wantDone)
    this.cachedDone = showDone && doneFiltered.length ? ordered(doneFiltered, this.sort, this.asc, this.zone, dates) : []

    this.visibleSource.update(grouped ? [] : vis)
    this.todoSource.update(this.cachedTodo)
    this.doingSource.update(this.cachedDoing)
    this.doneSource.update(this.cachedDone)
    const activeKeys = new Set<string>()
    for (const section of sections) {
      activeKeys.add(section.key)
      this.sourceForSection(section.key).update(section.items)
    }
    const staleKeys: string[] = []
    this.sectionSources.forEach((_: TaskRowSource, key: string) => {
      if (!activeKeys.has(key)) staleKeys.push(key)
    })
    for (const key of staleKeys) this.sectionSources.delete(key)

    const delaySource = this.route === 'today'
      ? rows(this.dashboard, 'tasks').map((row: Obj) => taskWrites.overlay(row))
      : overlaidItems
    this.cachedDelayed = delaySource.filter((item: Obj) => !item.deletedAt && !item.calendarKey && dates.late(item, this.zone))
    this.cachedWeekDays = weekDays
    const dots: string[] = []
    for (const d of weekDays) {
      if (weekDotSet.has(d)) dots.push(d)
    }
    this.cachedWeekDots = dots
  }

  private taskById(id: string, fallback: Obj): Obj {
    if (this.items.length >= 0) {
      const live = this.taskLookup.get(id)
      if (live) return taskWrites.overlay(live)
    }
    return taskWrites.overlay(fallback)
  }

  private sectionFor(key: string, fallback: TaskSection): TaskSection {
    return this.cachedSections.find((item: TaskSection) => item.key === key) ?? fallback
  }

  @Builder
  viewPicker() {
    VSegment({ labels: VIEWS, selected: this.view, select: (index: number) => {
      if (this.view === index) return
      this.view = index
      this.shareContext()
      this.rebuildView()
      if (index === 2) this.refresh()
    } })
  }

  private inlineViews(): boolean {
    return !this.showProfile ? this.paneWidth >= 450 : this.paneWidth >= 560
  }

  @Builder
  todosNavBar() {
    // Unified Todos navigation bar (aligned with RN mobile-todos): clickable list title + view/sort/search/add/avatar
    Row({ space: this.paneWidth < 340 ? 0 : 2 }) {
      Row({ space: this.paneWidth < 340 ? 4 : 6 }) {
        if (this.paneWidth >= 340) {
          SymbolGlyph($r('sys.symbol.list_bullet')).fontSize(17).fontColor([$r('app.color.deep')])
        }
        Text(this.selectedLabel()).fontWeight(FontWeight.Bold).fontSize(this.paneWidth < 340 ? VType.title : VType.hero)
          .fontColor($r('app.color.ink')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        SymbolGlyph(this.showLists ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(VType.caption).fontColor([$r('app.color.subtle')])
      }.layoutWeight(1).constraintSize({ minHeight: VSize.hit })
        .accessibilityText('切换清单 ' + this.selectedLabel()).onClick(() => this.showLists = !this.showLists)

      if (this.inlineViews()) {
        Column() {
          this.viewPicker()
        }.width(168).margin({ right: VSpace.xs })
      }
      Button({ type: ButtonType.Normal }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.sort')).fontSize(17)
            .fontColor([this.options ? $r('app.color.deep') : $r('app.color.ink')])
        }.width(34).height(34).borderRadius(17)
          .backgroundColor(this.options ? $r('app.color.accentSoft') : Color.Transparent)
      }.width(VSize.denseHit).height(VSize.hit).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText('排序').onClick(() => this.options = !this.options)
      VIconButton({ glyph: $r('sys.symbol.magnifyingglass'), label: '搜索', tap: () => this.go('search', '') })
      VIconButton({ glyph: $r('sys.symbol.plus'), label: '新建任务', tap: () => this.go('task', '') })
      if (this.showProfile) {
        Button({ type: ButtonType.Circle }) {
          VAvatar({ name: str(api.user, 'displayName'), url: str(api.user, 'avatarUrl'), small: true })
        }.padding(0).height(VSize.hit).width(VSize.hit).backgroundColor(Color.Transparent).accessibilityText('我的')
          .id('tab-me-todos').onClick(() => this.go('me', ''))
      }
    }.width('100%').constraintSize({ minHeight: VSize.nav })
      .padding({ left: this.paneWidth < 340 ? VSpace.md : VSpace.lg, right: VSpace.xs })
  }

  @Builder
  listToolbar() {
    if (!this.inlineViews()) {
      this.viewPicker()
    }
    if (this.view === 0 && !this.listId.startsWith('smart:')) {
      VAction({ mode: 'plain', label: this.done ? '查看待办' : '查看已完成', tap: () => {
        this.done = !this.done
        this.rebuildView()
      } })
    }
    if (this.options) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
        ForEach(SORT, (key: string, index: number) => {
          VAction({ mode: 'choice', label: SORT_LABELS[index], active: this.sort === key, tap: () => {
            this.sort = key
            this.asc = key !== 'createdAt' && key !== 'updatedAt'
            this.rebuildView()
          } })
        }, (key: string) => key)
        if (this.sort !== 'sortOrder') {
          VAction({ label: this.asc ? '升序 ↑' : '降序 ↓', tap: () => {
            this.asc = !this.asc
            this.rebuildView()
          } })
        }
      }.width('100%').padding(VSpace.xs).backgroundColor($r('app.color.surface'))
        .borderRadius(VRadius.field).border({ width: 0.5, color: $r('app.color.line') })
    }
  }

  @Builder
  listsSheet() {
    Column({ space: VSpace.xs }) {
      Row() {
        Text('切换清单').fontSize(VType.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ mode: 'plain', label: '完成', tap: () => this.showLists = false })
      }.width('100%').padding({ left: VSpace.lg, right: VSpace.sm, top: VSpace.sm })
      Scroll() {
        Column() {
          Lists({ lists: this.lists, counts: this.counts, selected: this.listId, select: (id: string) => this.select(id) })
        }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs, bottom: VSpace.xl })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
        .nestedScroll({
          scrollForward: NestedScrollMode.PARENT_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').height('100%')
  }

  @Builder
  similarSheet() {
    Column({ space: VSpace.sm }) {
      Row({ space: VSpace.sm }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(17).fontColor([$r('app.color.deep')])
        Text('已添加，发现 ' + this.similar.length + ' 项相似待办')
          .fontSize(VType.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ mode: 'plain', label: '关闭', tap: () => {
          this.similarOpen = false
          this.similar = []
        } })
      }.width('100%').padding({ left: VSpace.lg, right: VSpace.sm, top: VSpace.sm })
      Scroll() {
        Column({ space: VSpace.xs }) {
          ForEach(this.similar, (row: Obj) => {
            Row({ space: VSpace.sm }) {
              Text(str(row, 'title')).fontSize(VType.body).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
            }.width('100%').constraintSize({ minHeight: VSize.hit })
              .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs, bottom: VSpace.xs })
              .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
              .border({ width: 0.5, color: $r('app.color.line') })
              .onClick(() => {
                this.similarOpen = false
                this.similar = []
                this.go('task', str(row, 'id'))
              })
          }, (row: Obj) => str(row, 'id'))
        }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, bottom: VSpace.lg })
      }.width('100%').constraintSize({ maxHeight: 320 }).align(Alignment.Top)
        .nestedScroll({
          scrollForward: NestedScrollMode.PARENT_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  weekControl() {
    Column({ space: VSpace.xs }) {
      Row() {
        VIconButton({ label: '上一周', glyph: $r('sys.symbol.chevron_left'),
          tap: () => { this.day = shiftDay(this.day, -7); this.refresh() } })
        Text(this.day.slice(0, 4) + ' 年 ' + Number(this.day.slice(5, 7)) + ' 月')
          .fontSize(VType.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          .layoutWeight(1).constraintSize({ minHeight: VSize.hit }).textAlign(TextAlign.Center)
          .accessibilityText('回到今天').onClick(() => { this.day = this.today; this.refresh() })
        VIconButton({ label: '下一周', glyph: $r('sys.symbol.chevron_right'),
          tap: () => { this.day = shiftDay(this.day, 7); this.refresh() } })
      }.width('100%')
      Row() {
        ForEach(this.cachedWeekDays, (day: string) => {
          Column({ space: 3 }) {
            Text(WEEK[new Date(day + 'T00:00Z').getUTCDay()]).fontSize(VType.caption).fontColor($r('app.color.subtle'))
            Text(String(Number(day.slice(8)))).fontSize(VType.label).fontWeight(FontWeight.Medium)
              .fontColor(day === this.day ? $r('app.color.onAccent') :
                (day === this.today ? $r('app.color.deep') : $r('app.color.ink')))
              .width(VSize.action).height(VSize.action).borderRadius(VSize.action / 2).textAlign(TextAlign.Center)
              .backgroundColor(day === this.day ? $r('app.color.accent') :
                (day === this.today ? $r('app.color.accentSoft') : Color.Transparent))
            Circle().width(4).height(4)
              .fill(this.weekDot(day) ? (day === this.day ? $r('app.color.accent') : $r('app.color.deep')) : Color.Transparent)
          }.layoutWeight(1).padding({ top: VSpace.xs, bottom: VSpace.xs }).accessibilityText(day)
            .accessibilitySelected(day === this.day).onClick(() => {
              this.day = day
              this.shareContext()
              this.rebuildView()
            })
        }, (day: string) => day)
      }.width('100%')
    }.width('100%').padding({ top: VSpace.xs, bottom: VSpace.sm, left: VSpace.xs, right: VSpace.xs })
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
  }

  @Builder
  emptyTasksCard() {
    Column({ space: VSpace.xs }) {
      SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(26).fontColor([$r('app.color.accent')])
      Text(this.route === 'today' ? '今天的待办已清空' : '这里暂时没有任务')
        .fontSize(VType.label).fontColor($r('app.color.muted'))
    }.width('100%').padding({ top: VSpace.xl, bottom: VSpace.xl })
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') })
  }

  @Builder
  sectionHeader(group: TaskSection) {
    Column() {
      VSectionHeader({
        title: group.kind === 'main' && this.listId === 'smart:today' ? '今天' : this.sectionFor(group.key, group).title,
        count: String(this.sectionFor(group.key, group).count),
        tone: group.kind === 'late' ? 'danger' : (group.kind === 'pinned' ? 'accent' : 'muted'),
        rightText: group.kind === 'main' && this.listId === 'smart:today' && this.today ?
          Number(this.today.slice(5, 7)) + '月' + Number(this.today.slice(8)) + '日 周' +
          WEEK[new Date(this.today + 'T00:00Z').getUTCDay()] : '',
        actionLabel: group.kind === 'late' && this.cachedDelayed.length > 0 ? '顺延' : '',
        actionTap: () => this.postpone()
      })
    }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm, bottom: VSpace.xs })
      .backgroundColor($r('app.color.canvas'))
  }

  @Builder
  virtualTaskRow(row: Obj) {
    Column() {
      TaskLine({ task: this.taskById(str(row, 'id'), row), zone: this.zone, inToday: this.route === 'today' || this.listId === 'smart:today',
        showMenu: this.paneWidth >= 460 && this.view !== 1,
        lists: this.lists, tags: this.tags, selected: this.selectedId === str(row, 'id'),
        open: (id: string) => this.go('task', id), check: (task: Obj) => this.check(task),
        shortcut: (task: Obj, action: string, value: string) => this.shortcut(task, action, value) })
    }.width('100%').backgroundColor($r('app.color.surface'))
      .border({ width: { left: 0.5, right: 0.5 }, color: $r('app.color.line') })
  }

  @Builder
  taskRows(read: () => Obj[], source: TaskRowSource) {
    // A value passed to a local @Builder is a snapshot. Read the collection in
    // the rendering context so a completed task or a new date refreshes the rows.
    if (read().length > 8) {
      List() {
        LazyForEach(source, (row: Obj) => {
          ListItem() {
            this.virtualTaskRow(row)
          }
        }, (row: Obj) => rowStamp(row))
      }.width('100%').height(480).cachedCount(3)
        .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
        .edgeEffect(VScroll.edge, VScroll.nested).borderRadius(VRadius.panel).clip(true)
    } else if (read().length) {
      Column() {
        ForEach(read(), (row: Obj) => {
          this.virtualTaskRow(row)
        }, (row: Obj) => str(row, 'id'))
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card).clip(true)
    } else if (!this.loading && !(this.route === 'today' && this.cursor)) {
      this.emptyTasksCard()
    }
  }

  private overduePreview(): string {
    const items = this.cachedDelayed
    const names = items.slice(0, 2).map((item: Obj) => str(item, 'title')).join('、')
    return items.length + ' 项已逾期' + (names ? '：' + names + (items.length > 2 ? ' 等' : '') : '')
  }

  @Builder
  todayTasksBlock() {
    Column({ space: VSpace.sm }) {
      if (this.cachedDelayed.length > 0) {
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(VSize.icon).fontColor([$r('app.color.danger')])
          Text(this.overduePreview()).fontColor($r('app.color.ink')).fontSize(VType.control).layoutWeight(1)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          VAction({ mode: 'plain', label: '顺延', tap: () => this.postpone() })
        }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.dangerSoft')).borderRadius(VRadius.panel)
          .border({ width: 0.75, color: $r('app.color.line') })
      }
      VSectionHeader({ title: '今天的待办', count: String(num(this.dashboard, 'taskTotal', this.cachedVisible.length)), tone: 'accent' })
      this.taskRows(() => this.cachedVisible, this.visibleSource)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  boardStrip() {
    Scroll() {
      Row({ space: VSpace.md }) {
        ForEach(BOARD, (key: string, index: number) => {
          Column({ space: VSpace.sm }) {
            Row({ space: VSpace.xs }) {
              Circle().width(8).height(8).fill(index === 0 ? $r('app.color.subtle') :
                (index === 1 ? $r('app.color.blue') : $r('app.color.accent')))
              Text(BOARD_LABELS[index]).fontSize(VType.label).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.ink')).layoutWeight(1)
              Text(String(this.boardItems(key).length)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                .backgroundColor($r('app.color.surface')).padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(VRadius.pill)
            }.width('100%').padding({ left: VSpace.xs, right: VSpace.xs })
            this.taskRows(() => this.boardItems(key), index === 0 ? this.todoSource : index === 1 ? this.doingSource : this.doneSource)
          }.alignItems(HorizontalAlign.Start).width(Math.max(224, (this.paneWidth - 56) / 3))
            .padding(VSpace.sm).backgroundColor($r('app.color.secondarySurface'))
            .borderRadius(VRadius.panel).border({ width: 0.5, color: $r('app.color.line') })
        }, (key: string) => key)
      }.alignItems(VerticalAlign.Top).padding({ bottom: VSpace.xs })
    }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
      .edgeEffect(VScroll.edge, VScroll.nested)
  }

  private pickQuickDate(offset: number): void {
    this.quickStamp = shiftDay(this.today, offset) + 'T09:00'
    this.quickDayOnly = true
  }

  private pickQuickTime(clock: string): void {
    const baseDay = (this.quickStamp && this.quickStamp !== 'preset')
      ? this.quickStamp.slice(0, 10)
      : (this.view === 2 && this.day ? this.day : this.today)
    if (!baseDay) return
    this.quickStamp = baseDay + 'T' + clock
    this.quickDayOnly = false
  }

  private toggleQuickTime(): void {
    this.quickDayOnly = !this.quickDayOnly
    if (!this.quickDayOnly && (!this.quickStamp || this.quickStamp === 'preset')) {
      this.quickStamp = (this.view === 2 ? this.day : this.today) + 'T09:00'
    }
  }

  @Builder
  choices() {
    if (this.extra) {
      if (this.dropNote) {
        Row({ space: VSpace.xs }) {
          Text(this.dropNote).fontSize(VType.caption).fontColor($r('app.color.deep')).layoutWeight(1)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          VAction({ mode: 'plain', label: '清除', tap: () => { this.dropNote = '' } })
        }.width('100%').padding({ left: VSpace.sm, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.accentSoft')).borderRadius(VRadius.field)
      }
      Scroll() {
        Row({ space: VSpace.xs }) {
          VAction({ mode: 'choice', label: '默认', active: this.quickStamp === 'preset', tap: () => {
            this.quickStamp = 'preset'
            this.quickDayOnly = true
          } })
          VAction({ mode: 'choice', label: '无日期', active: this.quickStamp === '', tap: () => {
            this.quickStamp = ''
            this.quickDayOnly = true
          } })
          ForEach([0, 1, 7], (offset: number, index: number) => {
            VAction({ mode: 'choice', label: ['今天', '明天', '下周'][index],
              active: this.quickStamp.slice(0, 10) === shiftDay(this.today, offset),
              tap: () => this.pickQuickDate(offset) })
          }, (offset: number) => String(offset))
          VAction({ label: this.quickDayOnly ? '添加时间' : '改为全天', tap: () => this.toggleQuickTime() })
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
      Scroll() {
        Row({ space: VSpace.xs }) {
          ForEach(QUICK_TIMES, (clock: string) => {
            VAction({ mode: 'choice', label: clock,
              active: !this.quickDayOnly && this.quickStamp.endsWith('T' + clock),
              tap: () => this.pickQuickTime(clock) })
          }, (clock: string) => clock)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
      DateField({ label: '截止', stamp: this.quickStamp === 'preset' ? '' : this.quickStamp,
        dayOnly: this.quickDayOnly, fallback: this.view === 2 ? this.day : this.today,
        change: (stamp: string) => this.quickStamp = stamp })
      Row({ space: VSpace.sm }) {
        TextInput({ text: this.quickTag, placeholder: '新标签' }).maxLength(40).layoutWeight(1).height(VSize.hit)
          .fontColor($r('app.color.ink')).backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
          .onChange((v: string) => { this.quickTag = v }).onSubmit(() => this.addQuickTag())
        VAction({ label: '添加', tap: () => this.addQuickTag() })
      }.width('100%')
      if (this.tags.length) {
        Scroll() {
          Row({ space: VSpace.xs }) {
            ForEach(this.tags, (tag: Obj) => {
              VAction({ mode: 'choice', label: '#' + str(tag, 'name'), active: this.quickTags.includes(str(tag, 'id')), tap: () => {
                const id = str(tag, 'id')
                this.quickTags = this.quickTags.includes(id)
                  ? this.quickTags.filter((value: string) => value !== id) : this.quickTags.concat([id])
              } })
            }, (tag: Obj) => str(tag, 'id') + ':' + str(tag, 'name'))
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
      }
      Scroll() {
        Row({ space: VSpace.xs }) {
          if (canParseTask(api.user, this.quickStamp, this.quickTags)) {
            VAction({ mode: 'choice', label: '智能解析', active: this.parse, tap: () => this.parse = !this.parse })
          }
          VAction({ mode: 'choice', label: this.scanningOcr ? '识别中…' : '识图',
            disabled: this.scanningOcr || this.busy, tap: () => { this.scanQuickOcr() } })
          ForEach(PRIORITY, (label: string, index: number) => {
            VAction({ mode: 'choice', label: label, active: this.priority === index,
              tap: () => this.priority = this.priority === index ? -1 : index })
          }, (label: string) => label)
          if (!this.quick.trim()) {
            VAction({ label: '完整新建', tap: () => this.go('task', '') })
          }
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
    }
  }

  @Builder
  composer() {
    if (this.extra) {
      Scroll() {
        Column({ space: 6 }) {
          this.choices()
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: '45%' }).enabled(!this.busy)
        .edgeEffect(VScroll.edge, VScroll.page)
    }
    if (this.creating) {
      Row({ space: VSpace.sm }) {
        LoadingProgress().width(18).height(18).color($r('app.color.accent'))
        Text(this.takingLong ? '仍在处理，请稍候…' :
          this.willParse() ? PARSE_STAGES[this.parseStage] : '正在创建任务…').fontSize(VType.label).fontColor($r('app.color.muted'))
      }
    }
    Row() {
      VIconButton({ glyph: this.extra ? $r('sys.symbol.chevron_down') : $r('sys.symbol.slider_horizontal_2'),
        label: this.extra ? '收起选项' : '日期、优先级与标签', tap: () => this.extra = !this.extra })
      TextInput({ text: this.quick, placeholder: this.willParse() ? 'AI 生成任务' : '添加待办' })
        .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
        .backgroundColor(Color.Transparent).layoutWeight(1)
        .fontSize(VType.body).height(VSize.field).padding({ left: VSpace.xs, right: VSpace.xs })
        .maxLength(this.willParse() ? 2000 : Math.max(500, this.quick.length))
        .enabled(!this.busy).onChange((s: string) => {
          this.quick = s
          if (!s.trim()) this.dropNote = ''
        }).onSubmit(() => this.create())
      if (!this.quick.trim()) {
        VAction({ mode: 'plain', label: this.scanningOcr ? '识别中…' : '识图',
          disabled: this.scanningOcr || this.busy, tap: () => { this.scanQuickOcr() } })
      }
      VIconButton({ glyph: $r('sys.symbol.plus'), label: '添加任务', primary: true, busy: this.creating,
        disabled: this.busy || !this.quick.trim().length, tap: () => this.create() })
    }.width('100%').padding({ left: 4, right: 4, top: 2, bottom: 2 }).backgroundColor($r('app.color.surface'))
      .borderRadius(VRadius.panel).border({ width: 0.75, color: $r('app.color.line') }).shadow(VShadow.floating)
    if (this.willParse() && (this.extra || this.quick.trim().length > 0)) {
      AiNotice({ label: 'AI 生成任务，请核对内容和时间' })
    }
  }

  build() {
    Column({ space: 6 }) {
      if (this.route === 'task') {
        TaskEditor({ pageKey: this.pageKey, draftTab: this.draftTab, paneActive: this.paneActive,
          entityId: this.entityId, initialTitle: this.initialTitle, initialList: this.initialList,
          initialDay: this.initialDay, revision: this.revision, paneWidth: this.paneWidth, go: this.go, back: this.back })
      } else if (this.route === 'schedule') {
        Schedule({ pageKey: this.pageKey, paneActive: this.paneActive, entityId: this.entityId, revision: this.revision, paneWidth: this.paneWidth,
          showProfile: this.showProfile, go: this.go, onDraftContext: this.onDraftContext })
      } else {
        if (this.route === 'todos') {
          this.todosNavBar()
        }
        Stack({ alignContent: Alignment.Bottom }) {
          Refresh({ refreshing: $$this.pulling }) {
            List() {
            if (this.route === 'todos') {
              ListItem() {
                Column({ space: VSpace.xs }) {
                  this.listToolbar()
                }.width('100%').alignItems(HorizontalAlign.Start)
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            }
            if (this.route === 'today' && this.loaded) {
              ListItem() {
                Today({ paneActive: this.paneActive, dashboard: this.dashboard, revision: this.todayVersion, zone: this.zone, paneWidth: this.paneWidth, go: this.go,
                  check: (row: Obj) => this.check(row), energyChange: (dirty: boolean, saving: boolean) => {
                    this.energyDirty = dirty
                    this.energySaving = saving
                  } }) {
                  this.todayTasksBlock()
                }
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            }
            if (this.view === 2) {
              ListItem() {
                this.weekControl()
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            }
            if (this.route !== 'today' && this.view !== 0 && this.cachedDelayed.length > 0) {
              ListItem() {
                Row({ space: VSpace.sm }) {
                  SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(VSize.icon).fontColor([$r('app.color.danger')])
                  Text(this.overduePreview()).fontColor($r('app.color.ink')).fontSize(VType.control).layoutWeight(1)
                    .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  VAction({ mode: 'plain', label: '顺延', tap: () => this.postpone() })
                }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
                  .backgroundColor($r('app.color.dangerSoft')).borderRadius(VRadius.panel)
                  .border({ width: 0.75, color: $r('app.color.line') })
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            }
            if (this.loading && !this.loaded) {
              ListItem() {
                VSkeletonRows({ count: 5 })
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm })
            } else if (this.view === 1) {
              ListItem() {
                this.boardStrip()
              }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs })
            } else if (this.view === 0 && this.route === 'todos') {
              ForEach(this.cachedSections, (group: TaskSection) => {
                ListItemGroup({ header: this.sectionHeader(group) }) {
                  LazyForEach(this.sourceForSection(group.key), (row: Obj) => {
                    ListItem() {
                      this.virtualTaskRow(row)
                    }.padding({ left: VSpace.lg, right: VSpace.lg })
                  }, (row: Obj) => rowStamp(row))
                }
              }, (group: TaskSection) => sectionKey(group))
              if (!this.cachedVisible.length && !this.loading) {
                ListItem() {
                  this.emptyTasksCard()
                }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm })
              }
              if (this.listId.startsWith('smart:') && this.listId !== 'smart:done' && this.cachedDone.length) {
                ListItem() {
                  Row({ space: VSpace.sm }) {
                    Text('已完成').fontSize(VType.control).fontColor($r('app.color.muted')).fontWeight(FontWeight.Medium)
                    Text(String(this.cachedDone.length)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                    Row().layoutWeight(1).height(0.75).backgroundColor($r('app.color.line'))
                    Text(this.doneOpen ? '收起 ⌃' : '展开 ⌄').fontSize(VType.control).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.deep'))
                  }.width('100%').constraintSize({ minHeight: VSize.hit }).margin({ top: VSpace.sm })
                    .onClick(() => this.doneOpen = !this.doneOpen)
                }.padding({ left: VSpace.lg, right: VSpace.lg })
                if (this.doneOpen) {
                  ListItemGroup() {
                    LazyForEach(this.doneSource, (row: Obj) => {
                      ListItem() {
                        this.virtualTaskRow(row)
                      }.padding({ left: VSpace.lg, right: VSpace.lg })
                    }, (row: Obj) => rowStamp(row))
                  }
                }
              }
            } else if (this.route !== 'today') {
              if (this.cachedVisible.length) {
                ListItemGroup() {
                  LazyForEach(this.visibleSource, (row: Obj) => {
                    ListItem() {
                      this.virtualTaskRow(row)
                    }.padding({ left: VSpace.lg, right: VSpace.lg })
                  }, (row: Obj) => rowStamp(row))
                }
              } else if (!this.loading) {
                ListItem() {
                  this.emptyTasksCard()
                }.padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm })
              }
            }
            if (this.cursor) {
              ListItem() {
                Row() {
                  VAction({ mode: 'secondary', label: this.loading ? '加载中…' : '加载更多', tap: () => this.more() })
                }.width('100%').justifyContent(FlexAlign.Center).padding({ top: VSpace.sm, bottom: VSpace.lg })
              }.padding({ left: VSpace.lg, right: VSpace.lg })
            } else {
              ListItem() {
                Row().width('100%').height(VSpace.lg)
              }
            }
          }.width('100%').height('100%').cachedCount(6).edgeEffect(VScroll.edge, VScroll.page)
            .onReachEnd(() => {
              if (this.route === 'todos' && this.view === 0 && this.cachedVisible.length > 8 && !this.error) this.more()
            })
          }.width('100%').height('100%').onRefreshing(() => {
            this.refresh().finally(() => { this.pulling = false })
          }).bindSheet($$this.showLists, this.listsSheet(), {
            detents: [SheetSize.MEDIUM, SheetSize.LARGE], showClose: false, dragBar: true,
            preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
            onDisappear: () => { this.showLists = false }
          })
          if (this.dropHover) {
            Row({ space: VSpace.xs }) {
              SymbolGlyph($r('sys.symbol.plus_circle')).fontSize(15).fontColor([$r('app.color.deep')])
              Text('松手创建待办').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
            }.padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs + 2, bottom: VSpace.xs + 2 })
              .margin({ bottom: VSpace.md })
              .backgroundColor($r('app.color.accentSoft'))
              .borderRadius(VRadius.pill)
              .border({ width: 1, color: $r('app.color.accent') })
              .shadow(VShadow.subtle)
              .hitTestBehavior(HitTestMode.None)
          }
        }.width('100%').layoutWeight(1)
          .border(this.dropHover ? { width: 1.5, color: $r('app.color.accent'), style: BorderStyle.Dashed } : { width: 0 })
          .borderRadius(this.dropHover ? VRadius.panel : 0)
          .allowDrop(DROP_TYPES)
          .onDragEnter(() => { this.dropHover = true })
          .onDragLeave(() => { this.dropHover = false })
          .onDrop((event: DragEvent) => { this.handleDrop(event) })
        if (this.error) {
          Text(this.error + '  ·  点按刷新').fontColor($r('app.color.danger')).fontSize(VType.control)
            .padding({ left: VSpace.lg, right: VSpace.lg }).onClick(() => this.refresh())
        }
        if (this.listId !== 'smart:done') {
          Column({ space: VSpace.xs }) {
            this.composer()
          }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg })
        }
      }
    }.width('100%').height('100%')
      .padding(this.route === 'task' || this.route === 'schedule' ? 0 :
        { top: this.route === 'todos' ? 0 : VSpace.xs, bottom: VSpace.sm })
      .bindSheet($$this.similarOpen, this.similarSheet(), {
        detents: [SheetSize.FIT_CONTENT, SheetSize.MEDIUM], showClose: false, dragBar: true,
        preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
        onDisappear: () => { this.similarOpen = false; this.similar = [] }
      })
  }
}
