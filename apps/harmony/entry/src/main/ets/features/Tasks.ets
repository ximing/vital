import { VScroll } from '../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VShadow } from '../design/Tokens'
import { VAction, VIconButton, VSegment, VSectionHeader } from '../design/Controls'
import { VAvatar } from '../design/Rows'
import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../core/Api'
import { guard } from '../core/Guard'
import { Obj, flag, num, obj, rows, str } from '../core/Json'
import { DateField, TaskLine, toggleTask, markTask } from './tasks/Controls'
import { AiNotice } from './AiNotice'
import { TaskEditor } from './tasks/Editor'
import { Schedule } from './tasks/Schedule'
import { Today } from './tasks/Today'
import { Lists } from './tasks/Lists'
import {
  calendarDays, calendarPath, draftDay, quickCreate, listPath, localStamp, newestTasks, openToday, ordered, overdue,
  canParseTask, postponePatch, PRIORITY, shortcutPatch,
  shiftDay, SMART_IDS, SMART_NAMES, taskSections, TaskSection, todayIn, WEEK
} from './tasks/Model'

const SORT = ['sortOrder', 'updatedAt', 'createdAt', 'dueAt', 'title']
const SORT_LABELS = ['原有顺序', '更新时间', '创建时间', '截止时间', '标题']
const BOARD = ['todo', 'doing', 'done']
const BOARD_LABELS = ['待办', '进行中', '已完成']
const VIEWS = ['列表', '看板', '周']

@Component
export struct Tasks {
  @Prop route: string
  @Prop entityId: string
  @Prop initialTitle: string = ''
  @Prop initialList: string = ''
  @Prop initialDay: string = ''
  onDraftContext: (list: string, day: string) => void = () => {}
  @Prop @Watch('refresh') revision: number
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
  @State private changingId: string = ''
  @State private extra: boolean = false
  @State private similar: Obj[] = []
  @State private undo: string = ''
  @State private undoId: string = ''
  private timer: number = -1
  private generation: number = 0
  private pageCount: number = 1

  aboutToAppear(): void {
    this.closed = false
    if (this.route === 'task' || this.route === 'schedule') return
    if (this.entityId && this.route === 'todos') this.listId = this.entityId
    guard.set(this.route, this.entityId, () => this.leave())
    this.refresh()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.generation++
    clearTimeout(this.timer)
    if (this.route !== 'task' && this.route !== 'schedule') guard.clear(this.route, this.entityId)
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

  private async refresh(): Promise<void> {
    if (this.route === 'task' || this.route === 'schedule') return
    const seq = ++this.generation
    this.loading = true
    this.zone = str(api.user, 'timezone', 'UTC')
    const prior = this.today
    this.today = todayIn(this.zone)
    if (!this.day || this.day === prior) this.day = this.today
    this.shareContext()
    const todayView = this.route === 'today'
    try {
      const result = await Promise.all([
        api.get(todayView ? '/today' : listPath(this.listId)), api.get('/lists'), api.get('/tags'),
        todayView ? Promise.resolve<Obj>({}) : api.get('/tasks/counts'),
        this.listId === 'smart:today' && !todayView ? api.get(listPath('smart:done')).catch((): Obj => ({})) :
          Promise.resolve<Obj>({}),
        this.view === 2 ? api.get(calendarPath(this.week(), this.zone)) : Promise.resolve<Obj>({})
      ])
      if (seq !== this.generation) return
      this.lists = rows(result[1])
      this.tags = rows(result[2])
      this.counts = obj(result[3], 'counts')
      this.instances = rows(result[5], 'instances')
      if (todayView) {
        result[0].tasks = newestTasks(rows(result[0], 'tasks'), rows(this.dashboard, 'tasks'))
        this.dashboard = result[0]
        this.todayVersion++
      }
      let tasks = todayView ? rows(result[0], 'tasks').filter((task: Obj) =>
        !str(task, 'habitId') && openToday(task, this.today, this.zone)) : rows(result[0])
      let cursor = str(result[0], 'nextCursor')
      for (let i = 1; i < this.pageCount && cursor; i++) {
        const page = await api.get(listPath(this.listId, cursor))
        if (seq !== this.generation) return
        tasks = tasks.concat(rows(page))
        cursor = str(page, 'nextCursor')
      }
      const seen = new Set(tasks.map((task: Obj) => str(task, 'id')))
      const completed = rows(result[4]).filter((task: Obj) => !seen.has(str(task, 'id')) && task.status === 'done' &&
        localStamp(str(task, 'completedAt'), this.zone).slice(0, 10) === this.today)
      this.items = newestTasks(tasks.concat(completed), this.items).filter((row: Obj) => !str(row, 'deletedAt') && str(row, 'status') !== 'canceled')
      this.cursor = cursor
      this.loaded = true
      this.error = ''
    } catch (err) {
      if (seq === this.generation) this.error = (err as Error).message
    } finally {
      if (seq === this.generation) this.loading = false
    }
  }

  private async more(): Promise<void> {
    if (!this.cursor || this.loading) return
    const seq = this.generation
    this.loading = true
    try {
      const page = await api.get(listPath(this.listId, this.cursor))
      if (seq !== this.generation) return
      this.items = this.items.concat(rows(page).filter((row: Obj) => !str(row, 'deletedAt') && str(row, 'status') !== 'canceled'))
      this.cursor = str(page, 'nextCursor')
      this.pageCount++
    } catch (err) {
      if (seq === this.generation) this.error = (err as Error).message
    } finally {
      if (seq === this.generation) this.loading = false
    }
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
      if (!updated.deletedAt && openToday(updated, this.today, this.zone)) tasks.push(updated)
      data.tasks = tasks
      this.dashboard = data
      this.items = tasks.filter((task: Obj) => !task.habitId && openToday(task, this.today, this.zone))
    } else {
      this.items = this.items.map((row: Obj) => row.id === updated.id ? updated : row)
        .filter((row: Obj) => !row.deletedAt && row.status !== 'canceled')
    }
  }

  private async beforeAction(task: Obj): Promise<Obj | null> {
    const id = str(task, 'id')
    if (!id || this.closed) return null
    if (id !== this.selectedId) return task
    // A split-pane action can arrive before the editor's debounce timer fires.
    // Complete the editor's leave check and base this action on its acknowledged row.
    const owner = str(api.user, 'id')
    if (!await guard.allow('task', id) || owner !== str(api.user, 'id') || this.closed) return null
    const latest = await api.get('/tasks/' + id)
    if (this.closed || latest.id !== id || latest.deletedAt || owner !== str(api.user, 'id')) return null
    return latest
  }

  private async check(task: Obj): Promise<boolean> {
    let success = false
    await this.mutate(async () => {
      const id = str(task, 'id')
      const list = this.listId
      this.changingId = id
      try {
        const live = await this.beforeAction(task)
        if (!live || list !== this.listId) return
        if (live.status === 'canceled' || (task.status === 'done') !== (live.status === 'done')) {
          this.applyTask(live)
          return
        }
        const result = await toggleTask(live)
        success = true
        clearTimeout(this.timer)
        this.undo = str(obj(result, 'undo'), 'completionId')
        this.undoId = id
        if (this.undo) this.timer = setTimeout(() => { this.undo = '' }, 6500)
        if (list !== this.listId) return
        this.applyTask(obj(result, 'task').id ? obj(result, 'task') : result)
      } finally {
        this.changingId = ''
      }
    })
    return success
  }

  private async shortcut(task: Obj, action: string, value: string): Promise<void> {
    const id = str(task, 'id')
    if (!id || this.busy) return
    if (action === 'delete') {
      const owner = str(api.user, 'id')
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: '删除任务？', message: str(task, 'title'),
          buttons: [{ text: '取消', color: $r('app.color.muted') }, { text: '删除', color: $r('app.color.danger') }]
        })
        if (result.index !== 1 || owner !== str(api.user, 'id')) return
        if (this.selectedId === id && !await guard.allow('task', id)) return
      } catch {
        return
      }
      await this.mutate(async () => {
        if (owner !== str(api.user, 'id') || this.closed) return
        await api.del('/tasks/' + id)
        this.applyTask({ id: id, deletedAt: true })
        if (this.selectedId === id) this.go(this.route, this.entityId)
      })
      return
    }
    await this.mutate(async () => {
      const live = await this.beforeAction(task)
      if (!live) return
      if (action === 'pin' && Boolean(live.pinned) !== Boolean(task.pinned)) {
        this.applyTask(live)
        return
      }
      const patch = shortcutPatch(live, action, value, this.zone)
      if (!Object.keys(patch).length) return
      const updated = await api.patch('/tasks/' + id, patch)
      this.applyTask(updated)
    })
  }

  private async reopen(): Promise<void> {
    await this.mutate(async () => {
      const result = await api.post('/tasks/' + this.undoId + '/uncomplete', { completionId: this.undo })
      this.applyTask(obj(result, 'task').id ? obj(result, 'task') : result)
      this.undo = ''
    })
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
      const slow = setTimeout(() => { this.takingLong = true }, 8000)
      let task: Obj
      try {
        task = await api.post(parse ? '/tasks/from-text' : '/tasks', input)
      } finally {
        clearTimeout(slow)
        this.creating = false
      }
      markTask('createdTask')
      this.quick = ''
      this.extra = false
      this.priority = -1
      this.quickStamp = 'preset'
      this.quickDayOnly = true
      this.quickTags = []
      this.similar = rows(task, 'similarOpenTasks')
    })
  }

  private delayed(): Obj[] {
    const source = this.route === 'today' ? rows(this.dashboard, 'tasks') : this.items
    return source.filter((item: Obj) => !item.deletedAt && !item.calendarKey && overdue(item, this.zone))
  }

  private postpone(): void {
    const overdueItems = this.delayed()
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
    this.listId = id
    this.done = id === 'smart:done'
    this.doneOpen = false
    this.pageCount = 1
    this.showLists = false
    this.items = []
    this.cursor = ''
    this.loaded = false
    this.refresh()
  }

  private week(): string[] {
    return calendarDays(this.day, 'week', num(api.user, 'weekStartsOn', 1))
  }

  private visible(status: string = ''): Obj[] {
    const selected = this.instances.filter((row: Obj) =>
      localStamp(str(row, 'occurrenceAt'), this.zone).slice(0, 10) === this.day).map((row: Obj) => str(row, 'taskId'))
    const wantDone = this.listId === 'smart:done' || this.done
    const result = this.items.filter((row: Obj) => {
      if (row.id === this.changingId) return false
      if (this.listId === 'smart:done' && row.status !== 'done') return false
      if (this.listId === 'smart:today') {
        if (row.status === 'done') {
          if (row.completedAt && localStamp(str(row, 'completedAt'), this.zone).slice(0, 10) !== this.today) return false
        } else if (!openToday(row, this.today, this.zone)) return false
      } else if (!this.listId.startsWith('smart:') && row.listId !== this.listId &&
        !this.lists.some((list: Obj) => list.id === row.listId && list.parentId === this.listId)) return false
      if (status) return str(row, 'status') === status
      if (this.view === 2) return selected.includes(str(row, 'id')) ||
        localStamp(str(row, 'dueAt'), this.zone).slice(0, 10) === this.day
      return (str(row, 'status') === 'done') === wantDone
    })
    return ordered(result, this.sort, this.asc, this.zone)
  }

  @Builder
  viewPicker() {
    VSegment({ labels: VIEWS, selected: this.view, select: (index: number) => {
      this.view = index
      this.refresh()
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

      if (this.inlineViews() && !this.showLists) {
        Column() {
          this.viewPicker()
        }.width(168).margin({ right: VSpace.xs })
      }
      if (this.showLists) {
        VAction({ mode: 'plain', label: '收起', tap: () => this.showLists = false })
      } else {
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
      }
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
    if (this.showLists) {
      Lists({ lists: this.lists, counts: this.counts, selected: this.listId, select: (id: string) => this.select(id) })
    } else {
      if (!this.inlineViews()) {
        this.viewPicker()
      }
      if (this.view === 0 && !this.listId.startsWith('smart:')) {
        VAction({ mode: 'plain', label: this.done ? '查看待办' : '查看已完成', tap: () => this.done = !this.done })
      }
      if (this.options) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
          ForEach(SORT, (key: string, index: number) => {
            VAction({ mode: 'choice', label: SORT_LABELS[index], active: this.sort === key, tap: () => {
              this.sort = key
              this.asc = key !== 'createdAt' && key !== 'updatedAt'
            } })
          })
          if (this.sort !== 'sortOrder') {
            VAction({ label: this.asc ? '升序 ↑' : '降序 ↓', tap: () => this.asc = !this.asc })
          }
        }.width('100%').padding(VSpace.xs).backgroundColor($r('app.color.surface'))
          .borderRadius(VRadius.field).border({ width: 0.5, color: $r('app.color.line') })
      }
    }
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
        ForEach(this.week(), (day: string) => {
          Column({ space: VSpace.xs }) {
            Text(WEEK[new Date(day + 'T00:00Z').getUTCDay()]).fontSize(VType.caption).fontColor($r('app.color.subtle'))
            Text(String(Number(day.slice(8)))).fontSize(VType.label).fontWeight(FontWeight.Medium)
              .fontColor(day === this.day ? $r('app.color.onAccent') :
                (day === this.today ? $r('app.color.deep') : $r('app.color.ink')))
              .width(VSize.action).height(VSize.action).borderRadius(VSize.action / 2).textAlign(TextAlign.Center)
              .backgroundColor(day === this.day ? $r('app.color.accent') :
                (day === this.today ? $r('app.color.accentSoft') : Color.Transparent))
          }.layoutWeight(1).padding({ top: VSpace.xs, bottom: VSpace.xs }).accessibilityText(day)
            .accessibilitySelected(day === this.day).onClick(() => {
              this.day = day
              this.shareContext()
            })
        })
      }.width('100%')
    }.width('100%').padding({ top: VSpace.xs, bottom: VSpace.sm, left: VSpace.xs, right: VSpace.xs })
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
  }

  @Builder
  taskRows(read: () => Obj[]) {
    // A value passed to a local @Builder is a snapshot. Read the collection in
    // the rendering context so a completed task or a new date refreshes the rows.
    if (read().length) {
      Column() {
        ForEach(read(), (row: Obj) => {
          TaskLine({ task: row, zone: this.zone, inToday: this.route === 'today' || this.listId === 'smart:today',
            showMenu: this.paneWidth >= 460 && this.view !== 1,
            lists: this.lists, tags: this.tags, selected: this.selectedId === str(row, 'id'),
            open: (id: string) => this.go('task', id), check: (task: Obj) => this.check(task),
            shortcut: (task: Obj, action: string, value: string) => this.shortcut(task, action, value) })
        })
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card).clip(true)
    } else if (!this.loading) {
      Column({ space: VSpace.xs }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(26).fontColor([$r('app.color.accent')])
        Text(this.route === 'today' ? '今天的待办已清空' : '这里暂时没有任务')
          .fontSize(VType.label).fontColor($r('app.color.muted'))
      }.width('100%').padding({ top: VSpace.xl, bottom: VSpace.xl })
        .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') })
    }
  }

  private sections(): TaskSection[] {
    return taskSections(this.visible(), this.lists, this.listId, this.zone, this.listId === 'smart:done' || this.done)
  }

  @Builder
  groupedTasks() {
    ForEach(this.sections(), (group: TaskSection) => {
      Column({ space: VSpace.xs }) {
        VSectionHeader({
          title: group.kind === 'main' && this.listId === 'smart:today' ? '今天' : group.title,
          count: String(group.count),
          tone: group.kind === 'late' ? 'danger' : (group.kind === 'pinned' ? 'accent' : 'muted'),
          rightText: group.kind === 'main' && this.listId === 'smart:today' && this.today ?
            Number(this.today.slice(5, 7)) + '月' + Number(this.today.slice(8)) + '日 周' +
            WEEK[new Date(this.today + 'T00:00Z').getUTCDay()] : '',
          actionLabel: group.kind === 'late' && this.delayed().length > 0 ? '顺延' : '',
          actionTap: () => this.postpone()
        })
        this.taskRows(() => group.items)
      }.width('100%').margin({ top: VSpace.sm })
    })
    if (!this.visible().length) {
      this.taskRows(() => this.visible())
    }
    if (this.listId.startsWith('smart:') && this.listId !== 'smart:done' && this.visible('done').length) {
      Row({ space: VSpace.sm }) {
        Text('已完成').fontSize(VType.control).fontColor($r('app.color.muted')).fontWeight(FontWeight.Medium)
        Text(String(this.visible('done').length)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
        Row().layoutWeight(1).height(0.75).backgroundColor($r('app.color.line'))
        Text(this.doneOpen ? '收起 ⌃' : '展开 ⌄').fontSize(VType.control).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
      }.width('100%').constraintSize({ minHeight: VSize.hit }).margin({ top: VSpace.sm })
        .onClick(() => this.doneOpen = !this.doneOpen)
      if (this.doneOpen) {
        this.taskRows(() => this.visible('done'))
      }
    }
  }

  private overduePreview(): string {
    const items = this.delayed()
    const names = items.slice(0, 2).map((item: Obj) => str(item, 'title')).join('、')
    return items.length + ' 项已逾期' + (names ? '：' + names + (items.length > 2 ? ' 等' : '') : '')
  }

  @Builder
  todayTasksBlock() {
    Column({ space: VSpace.sm }) {
      if (this.delayed().length > 0) {
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(VSize.icon).fontColor([$r('app.color.danger')])
          Text(this.overduePreview()).fontColor($r('app.color.ink')).fontSize(VType.control).layoutWeight(1)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          VAction({ mode: 'plain', label: '顺延', tap: () => this.postpone() })
        }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.dangerSoft')).borderRadius(VRadius.panel)
          .border({ width: 0.75, color: $r('app.color.line') })
      }
      VSectionHeader({ title: '今天的待办', count: String(this.items.length), tone: 'accent' })
      this.taskRows(() => this.visible())
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  content() {
    if (this.route === 'today' && this.loaded) {
      Today({ dashboard: this.dashboard, revision: this.todayVersion, zone: this.zone, paneWidth: this.paneWidth, go: this.go,
        check: (row: Obj) => this.check(row), energyChange: (dirty: boolean, saving: boolean) => {
          this.energyDirty = dirty
          this.energySaving = saving
        } }) {
        this.todayTasksBlock()
      }
    }
    if (this.view === 2) {
      this.weekControl()
    }
    if (this.route !== 'today' && this.view !== 0 && this.delayed().length > 0) {
      Row({ space: VSpace.sm }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(VSize.icon).fontColor([$r('app.color.danger')])
        Text(this.overduePreview()).fontColor($r('app.color.ink')).fontSize(VType.control).layoutWeight(1)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        VAction({ mode: 'plain', label: '顺延', tap: () => this.postpone() })
      }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
        .backgroundColor($r('app.color.dangerSoft')).borderRadius(VRadius.panel)
        .border({ width: 0.75, color: $r('app.color.line') })
    }
    if (this.loading && !this.loaded) {
      Row() {
        LoadingProgress().width(32).height(32).color($r('app.color.accent'))
      }.width('100%').justifyContent(FlexAlign.Center).padding(VSpace.xl)
    } else if (this.view === 1) {
      Scroll() {
        Row({ space: VSpace.md }) {
          ForEach(BOARD, (key: string, index: number) => {
            Column({ space: VSpace.sm }) {
              Row({ space: VSpace.xs }) {
                Circle().width(8).height(8).fill(index === 0 ? $r('app.color.subtle') :
                  (index === 1 ? $r('app.color.blue') : $r('app.color.accent')))
                Text(BOARD_LABELS[index]).fontSize(VType.label).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.ink')).layoutWeight(1)
                Text(String(this.visible(key).length)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
                  .backgroundColor($r('app.color.surface')).padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  .borderRadius(VRadius.pill)
              }.width('100%').padding({ left: VSpace.xs, right: VSpace.xs })
              this.taskRows(() => this.visible(key))
            }.alignItems(HorizontalAlign.Start).width(Math.max(224, (this.paneWidth - 56) / 3))
              .padding(VSpace.sm).backgroundColor($r('app.color.secondarySurface'))
              .borderRadius(VRadius.panel).border({ width: 0.5, color: $r('app.color.line') })
          })
        }.alignItems(VerticalAlign.Top).padding({ bottom: VSpace.xs })
      }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
    } else if (this.view === 0 && this.route === 'todos') {
      this.groupedTasks()
    } else if (this.route !== 'today') {
      this.taskRows(() => this.visible())
    }
    if (this.cursor) {
      Row() {
        VAction({ mode: 'secondary', label: this.loading ? '加载中…' : '加载更多', tap: () => this.more() })
      }.width('100%').justifyContent(FlexAlign.Center).padding({ top: VSpace.sm })
    }
  }

  private pickQuickDate(offset: number): void {
    this.quickStamp = shiftDay(this.today, offset) + 'T09:00'
    this.quickDayOnly = true
  }

  private toggleQuickTime(): void {
    this.quickDayOnly = !this.quickDayOnly
    if (!this.quickDayOnly && (!this.quickStamp || this.quickStamp === 'preset')) {
      this.quickStamp = (this.view === 2 ? this.day : this.today) + 'T09:00'
    }
  }

  @Builder
  choices() {
    if (this.similar.length > 0) {
      Row() {
        Text('已添加，有相似任务').fontColor($r('app.color.muted')).layoutWeight(1).fontSize(VType.label)
        VAction({ label: '关闭', tap: () => this.similar = [] })
      }
      ForEach(this.similar, (row: Obj) => {
        Text(str(row, 'title')).fontSize(VType.label).maxLines(1).fontColor($r('app.color.accent'))
          .constraintSize({ minHeight: VSize.hit }).onClick(() => {
            this.similar = []
            this.go('task', str(row, 'id'))
          })
      })
    }
    if (this.extra) {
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
          })
          VAction({ label: this.quickDayOnly ? '添加时间' : '改为全天', tap: () => this.toggleQuickTime() })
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
            })
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
      }
      Scroll() {
        Row({ space: VSpace.xs }) {
          if (canParseTask(api.user, this.quickStamp, this.quickTags)) {
            VAction({ mode: 'choice', label: '智能解析', active: this.parse, tap: () => this.parse = !this.parse })
          }
          ForEach(PRIORITY, (label: string, index: number) => {
            VAction({ mode: 'choice', label: label, active: this.priority === index,
              tap: () => this.priority = this.priority === index ? -1 : index })
          })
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
    if (this.extra || this.similar.length > 0) {
      Scroll() {
        Column({ space: 6 }) {
          this.choices()
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: '45%' }).enabled(!this.busy)
        .edgeEffect(VScroll.edge, VScroll.page)
    }
    if (this.creating || this.changingId) {
      Row({ space: VSpace.sm }) {
        LoadingProgress().width(18).height(18).color($r('app.color.accent'))
        Text(this.changingId ? '正在更新任务…' : this.takingLong ? '仍在处理，请稍候…' :
          this.willParse() ? '正在解析任务…' : '正在创建任务…').fontSize(VType.label).fontColor($r('app.color.muted'))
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
        .enabled(!this.busy).onChange((s: string) => this.quick = s).onSubmit(() => this.create())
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
        TaskEditor({ entityId: this.entityId, initialTitle: this.initialTitle, initialList: this.initialList,
          initialDay: this.initialDay, revision: this.revision, paneWidth: this.paneWidth, go: this.go, back: this.back })
      } else if (this.route === 'schedule') {
        Schedule({ entityId: this.entityId, revision: this.revision, paneWidth: this.paneWidth,
          showProfile: this.showProfile, go: this.go, onDraftContext: this.onDraftContext })
      } else {
        if (this.route === 'todos') {
          this.todosNavBar()
        }
        Refresh({ refreshing: $$this.pulling }) {
          Scroll() {
            Column({ space: VSpace.xs }) {
              if (this.route === 'todos') {
                this.listToolbar()
              }
              if (!this.showLists) {
                this.content()
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
              .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.xs, bottom: VSpace.lg })
          }.width('100%').height('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
        }.width('100%').layoutWeight(1).onRefreshing(() => {
          this.refresh().finally(() => { this.pulling = false })
        })
        if (this.error) {
          Text(this.error + '  ·  点按刷新').fontColor($r('app.color.danger')).fontSize(VType.control)
            .padding({ left: VSpace.lg, right: VSpace.lg }).onClick(() => this.refresh())
        }
        if (this.undo) {
          Row({ space: VSpace.sm }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(16).fontColor([$r('app.color.accent')])
            Text('已完成任务').fontSize(VType.label).fontColor($r('app.color.ink')).layoutWeight(1)
            VAction({ mode: 'plain', label: '撤销', tap: () => this.reopen() })
          }.width('100%').padding({ left: VSpace.md, right: VSpace.xs })
            .margin({ left: VSpace.lg, right: VSpace.lg })
            .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
            .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
        }
        if (!this.showLists && this.listId !== 'smart:done') {
          Column({ space: VSpace.xs }) {
            this.composer()
          }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg })
        }
      }
    }.width('100%').height('100%')
      .padding(this.route === 'task' || this.route === 'schedule' ? 0 :
        { top: this.route === 'todos' ? 0 : VSpace.xs, bottom: VSpace.sm })
  }
}
