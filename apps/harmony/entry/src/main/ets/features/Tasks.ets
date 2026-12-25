import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../core/Api'
import { guard } from '../core/Guard'
import { Obj, flag, num, obj, rows, str } from '../core/Json'
import { Chip, DateField, TaskLine, toggleTask, markTask } from './tasks/Controls'
import { TaskEditor } from './tasks/Editor'
import { Schedule } from './tasks/Schedule'
import { Today } from './tasks/Today'
import { Lists } from './tasks/Lists'
import {
  atZone, calendarDays, calendarPath, quickCreate, listPath, localStamp, openToday, ordered, overdue, PRIORITY,
  shiftDay, SMART_IDS, SMART_NAMES, todayIn, WEEK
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
  @Prop @Watch('refresh') revision: number
  @Prop paneWidth: number
  @Prop selectedId: string = ''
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
  @State private loaded: boolean = false
  @State private busy: boolean = false
  @State private error: string = ''
  @State private showLists: boolean = false
  @State private options: boolean = false
  @State private done: boolean = false
  @State private view: number = 0
  @State private sort: string = 'updatedAt'
  @State private asc: boolean = false
  @State private quick: string = ''
  @State private priority: number = -1
  @State private quickStamp: string = 'preset'
  @State private quickDayOnly: boolean = true
  @State private quickTags: string[] = []
  @State private parse: boolean = false
  @State private extra: boolean = false
  @State private similar: Obj[] = []
  @State private undo: string = ''
  @State private undoId: string = ''
  private timer: number = -1
  private generation: number = 0
  private pageCount: number = 1

  aboutToAppear(): void {
    if (this.route === 'task' || this.route === 'schedule') return
    if (this.entityId && this.route === 'todos') this.listId = this.entityId
    this.parse = this.parseReady()
    guard.set(this.route, this.entityId, () => this.leave())
    this.refresh()
  }

  aboutToDisappear(): void {
    this.generation++
    clearTimeout(this.timer)
    if (this.route !== 'task' && this.route !== 'schedule') guard.clear(this.route, this.entityId)
  }

  private async leave(): Promise<boolean> {
    if (!this.quick.trim()) return true
    if (this.busy) return false
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '放弃未提交的任务？', message: this.quick,
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃', action: () => resolve(true) }, cancel: () => resolve(false)
      })
    })
  }

  private parseReady(): boolean {
    const llm = obj(api.user, 'llm')
    const routes = obj(llm, 'routing')
    const route = obj(routes, 'task.parse')
    const target = str(route, 'providerId') ? route : obj(routes, 'default')
    return rows(llm, 'providers').some((p: Obj) => str(p, 'id') === str(target, 'providerId') &&
      flag(p, 'apiKeySet') && Array.isArray(p['models']) && (p['models'] as string[]).includes(str(target, 'model')))
  }

  private selectedLabel(): string {
    if (SMART_IDS.includes(this.listId)) return SMART_NAMES[SMART_IDS.indexOf(this.listId)]
    const row = this.lists.find((item: Obj) => str(item, 'id') === this.listId)
    return row ? str(row, 'name') : '清单'
  }

  private async refresh(): Promise<void> {
    if (this.route === 'task' || this.route === 'schedule') return
    const seq = ++this.generation
    this.loading = true
    this.zone = str(api.user, 'timezone', 'UTC')
    const prior = this.today
    this.today = todayIn(this.zone)
    if (!this.day || this.day === prior) this.day = this.today
    const todayView = this.route === 'today'
    try {
      const result = await Promise.all([
        api.get(todayView ? '/today' : listPath(this.listId)), api.get('/lists'), api.get('/tags'),
        todayView ? Promise.resolve<Obj>({}) : api.get('/tasks/counts'),
        this.listId === 'smart:today' && !todayView ? api.get(listPath('smart:done')) : Promise.resolve<Obj>({}),
        this.view === 2 ? api.get(calendarPath(this.week(), this.zone)) : Promise.resolve<Obj>({})
      ])
      if (seq !== this.generation) return
      this.lists = rows(result[1])
      this.tags = rows(result[2])
      this.counts = obj(result[3], 'counts')
      this.instances = rows(result[5], 'instances')
      if (todayView) this.dashboard = result[0]
      let tasks = todayView ? rows(result[0], 'tasks').filter((task: Obj) =>
        !str(task, 'habitId') && openToday(task, this.today, this.zone)) : rows(result[0])
      let cursor = str(result[0], 'nextCursor')
      for (let i = 1; i < this.pageCount && cursor; i++) {
        const page = await api.get(listPath(this.listId, cursor))
        if (seq !== this.generation) return
        tasks = tasks.concat(rows(page))
        cursor = str(page, 'nextCursor')
      }
      const completed = rows(result[4]).filter((task: Obj) =>
        localStamp(str(task, 'completedAt'), this.zone).slice(0, 10) === this.today)
      this.items = tasks.concat(completed).filter((row: Obj) => !str(row, 'deletedAt') && str(row, 'status') !== 'canceled')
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

  private async check(task: Obj): Promise<void> {
    await this.mutate(async () => {
      const result = await toggleTask(task)
      clearTimeout(this.timer)
      this.undo = str(obj(result, 'undo'), 'completionId')
      this.undoId = str(task, 'id')
      if (this.undo) this.timer = setTimeout(() => { this.undo = '' }, 6500)
    })
  }

  private async reopen(): Promise<void> {
    await this.mutate(async () => {
      await api.post('/tasks/' + this.undoId + '/uncomplete', { completionId: this.undo })
      this.undo = ''
    })
  }

  private willParse(): boolean {
    return this.parse && this.parseReady() && this.quickStamp === 'preset' && this.quickTags.length === 0
  }

  private async create(): Promise<void> {
    if (!this.quick.trim()) return
    await this.mutate(async () => {
      const inbox = this.lists.find((row: Obj) => str(row, 'kind') === 'inbox')
      const id = this.listId.startsWith('smart:') ? (inbox ? str(inbox, 'id') : '') : this.listId
      const parse = this.willParse()
      const day = this.view === 2 ? this.day : (this.listId === 'smart:today' ? this.today : '')
      const input = quickCreate(this.quick, id, this.listId, this.zone, day, this.quickStamp,
        this.quickDayOnly, this.quickTags, this.priority, parse)
      const task = await api.post(parse ? '/tasks/from-text' : '/tasks', input)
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
    return this.items.filter((item: Obj) => !str(item, 'calendarKey') && overdue(item, this.zone))
  }

  private postpone(): void {
    const overdueItems = this.delayed()
    this.getUIContext().showAlertDialog({
      title: '将 ' + overdueItems.length + ' 项移至今天？',
      message: '保留每项任务原来的截止时刻。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '移至今天', action: () => this.mutate(async () => {
        for (const row of overdueItems) {
          const stamp = localStamp(str(row, 'dueAt'), this.zone)
          const due = atZone(this.today + (flag(row, 'isAllDay') ? '' : stamp.slice(10)), this.zone)
          await api.patch('/tasks/' + str(row, 'id'), { dueAt: due })
        }
      }) }
    })
  }

  private select(id: string): void {
    this.listId = id
    this.done = id === 'smart:done'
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
      if (status) return str(row, 'status') === status
      if (this.view === 2) return selected.includes(str(row, 'id')) ||
        localStamp(str(row, 'dueAt'), this.zone).slice(0, 10) === this.day
      return (str(row, 'status') === 'done') === wantDone
    })
    return ordered(result, this.sort, this.asc, this.zone)
  }

  @Builder
  listToolbar() {
    Row({ space: 6 }) {
      Text(this.selectedLabel() + '  ▾').fontWeight(FontWeight.Bold).fontSize(19)
        .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .accessibilityText('切换清单 ' + this.selectedLabel()).onClick(() => this.showLists = !this.showLists)
      Chip({ label: this.showLists ? '收起' : '清单', active: this.showLists, tap: () => this.showLists = !this.showLists })
      if (!this.showLists) {
        Chip({ label: '排序', active: this.options, tap: () => this.options = !this.options })
      }
    }.width('100%')
    if (this.showLists) {
      Lists({ lists: this.lists, counts: this.counts, selected: this.listId, select: (id: string) => this.select(id) })
    } else {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(VIEWS, (name: string, index: number) => {
          Chip({ label: name, active: this.view === index, tap: () => {
            this.view = index
            this.refresh()
          } })
        })
        if (this.view === 0 && this.listId !== 'smart:done' &&
          (!this.listId.startsWith('smart:') || this.listId === 'smart:today')) {
          Chip({ label: this.done ? '看待办' : '已完成', active: this.done, tap: () => this.done = !this.done })
        }
      }
      if (this.options) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          ForEach(SORT, (key: string, index: number) => {
            Chip({ label: SORT_LABELS[index], active: this.sort === key, tap: () => {
              this.sort = key
              this.asc = key !== 'createdAt' && key !== 'updatedAt'
            } })
          })
          if (this.sort !== 'sortOrder') {
            Chip({ label: this.asc ? '升序 ↑' : '降序 ↓', tap: () => this.asc = !this.asc })
          }
        }
      }
    }
  }

  @Builder
  weekControl() {
    Row({ space: 6 }) {
      Chip({ label: '‹', tap: () => { this.day = shiftDay(this.day, -7); this.refresh() } })
      Text(this.day).textAlign(TextAlign.Center).fontColor($r('app.color.ink')).layoutWeight(1)
        .onClick(() => { this.day = this.today; this.refresh() })
      Chip({ label: '›', tap: () => { this.day = shiftDay(this.day, 7); this.refresh() } })
    }.width('100%')
    Row({ space: 4 }) {
      ForEach(this.week(), (day: string) => {
        Text(WEEK[new Date(day + 'T00:00Z').getUTCDay()] + '\n' + day.slice(8))
          .layoutWeight(1).height(52).fontSize(13).lineHeight(19).textAlign(TextAlign.Center).borderRadius(12)
          .fontColor(day === this.day ? $r('app.color.onAccent') : $r('app.color.muted'))
          .backgroundColor(day === this.day ? $r('app.color.accent') : $r('app.color.surface'))
          .onClick(() => this.day = day)
      })
    }.width('100%')
  }

  @Builder
  taskRows(items: Obj[]) {
    ForEach(items, (row: Obj) => {
      TaskLine({ task: row, zone: this.zone, lists: this.lists, tags: this.tags, selected: this.selectedId === str(row, 'id'),
        open: (id: string) => this.go('task', id), check: (task: Obj) => this.check(task) })
    })
    if (!items.length && !this.loading) {
      Text(this.route === 'today' ? '今天的待办已清空' : '这里暂时没有任务')
        .fontSize(14).fontColor($r('app.color.muted')).padding({ top: 12, bottom: 12 })
    }
  }

  @Builder
  content() {
    if (this.route === 'today' && this.loaded) {
      Today({ dashboard: this.dashboard, revision: this.revision, zone: this.zone, go: this.go, check: (row: Obj) => this.check(row) })
      Text('今天的待办  ·  ' + this.items.length).fontSize(17).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.ink')).margin({ top: 10 })
    }
    if (this.view === 2) {
      this.weekControl()
    }
    if (this.delayed().length > 0) {
      Row() {
        Text(this.delayed().length + ' 项已逾期').fontColor($r('app.color.danger')).fontSize(14).layoutWeight(1)
        Chip({ label: '移至今天', tap: () => this.postpone() })
      }.width('100%')
    }
    if (this.loading && !this.loaded) {
      LoadingProgress().width(32).height(32).color($r('app.color.accent'))
    } else if (this.view === 1) {
      Scroll() {
        Row({ space: 10 }) {
          ForEach(BOARD, (key: string, index: number) => {
            Column({ space: 6 }) {
              Text(BOARD_LABELS[index] + '  ·  ' + this.visible(key).length)
                .fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).padding({ top: 8, bottom: 6 })
              this.taskRows(this.visible(key))
            }.alignItems(HorizontalAlign.Start).width(Math.max(216, (this.paneWidth - 52) / 3))
          })
        }.alignItems(VerticalAlign.Top)
      }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
    } else {
      this.taskRows(this.visible())
    }
    if (this.cursor) {
      Chip({ label: this.loading ? '加载中…' : '加载更多', tap: () => this.more() })
    }
  }

  @Builder
  choices() {
    if (this.similar.length > 0) {
      Row() {
        Text('已添加，有相似任务').fontColor($r('app.color.muted')).layoutWeight(1).fontSize(14)
        Chip({ label: '关闭', tap: () => this.similar = [] })
      }
      ForEach(this.similar.slice(0, 3), (row: Obj) => {
        Text(str(row, 'title')).fontSize(14).maxLines(1).fontColor($r('app.color.accent'))
          .onClick(() => this.go('task', str(row, 'id')))
      })
    }
    if (this.extra) {
      Scroll() {
        Row({ space: 6 }) {
          Chip({ label: '默认', active: this.quickStamp === 'preset', tap: () => this.quickStamp = 'preset' })
          Chip({ label: '无日期', active: this.quickStamp === '', tap: () => this.quickStamp = '' })
          Chip({ label: '今天', tap: () => this.quickStamp = this.today + 'T09:00' })
          Chip({ label: '明天', tap: () => this.quickStamp = shiftDay(this.today, 1) + 'T09:00' })
          Chip({ label: '全天', active: this.quickDayOnly, tap: () => this.quickDayOnly = !this.quickDayOnly })
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      DateField({ label: '截止', stamp: this.quickStamp === 'preset' ? '' : this.quickStamp,
        dayOnly: this.quickDayOnly, fallback: this.view === 2 ? this.day : this.today,
        change: (stamp: string) => this.quickStamp = stamp })
      if (this.tags.length) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.tags, (tag: Obj) => {
              Chip({ label: '#' + str(tag, 'name'), active: this.quickTags.includes(str(tag, 'id')), tap: () => {
                const id = str(tag, 'id')
                this.quickTags = this.quickTags.includes(id)
                  ? this.quickTags.filter((value: string) => value !== id) : this.quickTags.concat([id])
              } })
            })
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      }
      Scroll() {
        Row({ space: 6 }) {
          if (this.parseReady() && this.quickStamp === 'preset' && this.quickTags.length === 0) {
            Chip({ label: '智能解析', active: this.parse, tap: () => this.parse = !this.parse })
          }
          ForEach(PRIORITY, (label: string, index: number) => {
            Chip({ label: label, active: this.priority === index,
              tap: () => this.priority = this.priority === index ? -1 : index })
          })
          if (!this.quick.trim()) {
            Chip({ label: '完整新建', tap: () => this.go('task', '') })
          }
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
    }
  }

  @Builder
  composer() {
    if (this.extra || this.similar.length > 0) {
      Scroll() {
        Column({ space: 6 }) {
          this.choices()
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: '45%' })
    }
    Row({ space: 6 }) {
      Chip({ label: '⋯', active: this.extra, tap: () => this.extra = !this.extra })
      TextInput({ text: this.quick, placeholder: this.willParse() ? '输入任务，智能解析' : '添加待办' })
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface')).layoutWeight(1)
        .fontSize(15).height(44).maxLength(500).enabled(!this.busy).onChange((s: string) => this.quick = s)
        .onSubmit(() => this.create())
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.plus')).fontSize(21).fontColor([$r('app.color.onAccent')])
      }.height(44).width(44)
        .backgroundColor($r('app.color.accent')).enabled(!this.busy && this.quick.trim().length > 0)
        .accessibilityText('添加任务').onClick(() => this.create())
    }.width('100%')
  }

  build() {
    Column({ space: 6 }) {
      if (this.route === 'task') {
        TaskEditor({ entityId: this.entityId, revision: this.revision, go: this.go, back: this.back })
      } else if (this.route === 'schedule') {
        Schedule({ entityId: this.entityId, revision: this.revision, paneWidth: this.paneWidth, go: this.go })
      } else {
        Scroll() {
          Column({ space: 9 }) {
            if (this.route === 'todos') {
              this.listToolbar()
            }
            if (!this.showLists) {
              this.content()
            }
          }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 8, bottom: 16 })
        }.width('100%').layoutWeight(1).align(Alignment.Top)
        if (this.error) {
          Text(this.error + '  ·  点按刷新').fontColor($r('app.color.danger')).fontSize(13).onClick(() => this.refresh())
        }
        if (this.undo) {
          Row() {
            Text('已完成').fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
            Chip({ label: '撤销', tap: () => this.reopen() })
          }.width('100%')
        }
        if (!this.showLists && this.listId !== 'smart:done') {
          this.composer()
        }
      }
    }.width('100%').height('100%')
      .padding(this.route === 'task' || this.route === 'schedule' ? 0 : 12)
  }
}
