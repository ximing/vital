import { LengthMetrics } from '@kit.ArkUI'
import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius } from '../../design/Tokens'
import { VAction, VIconButton, VSegment } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { api } from '../../core/Api'
import { Obj, num, obj, rows, str } from '../../core/Json'
import { Issue } from './Controls'
import { captureSource, eventTime, periodNames, periods, searchPage } from './Model'

const filters: string[] = ['', 'task', 'inbox', 'report']

@Component
export struct SearchPanel {
  @Prop paneWidth: number = 360
  @Prop selectedId: string = ''
  @Prop kind: string = ''
  @Prop @Watch('refresh') revision: number = 0
  @State private filter: number = 0
  choose: (kind: string, id: string, row: Obj) => void = () => {}
  @State private query: string = ''
  @State private found: Obj[] = []
  @State private busy: boolean = false
  @State private error: string = ''
  @State private cursor: string = ''
  @State private previewOpen: boolean = false
  @State private previewTask: Obj = {}
  @State private previewLoading: boolean = false
  @State private previewBusy: boolean = false
  private scroller: Scroller = new Scroller()
  private page: number = 0
  private generation: number = 0
  private previewSeq: number = 0
  private skipRevisionUntil: number = 0
  private timer: number = -1
  private mounted: boolean = true

  aboutToDisappear(): void {
    this.mounted = false
    clearTimeout(this.timer)
    this.generation++
    this.previewSeq++
  }

  private edit(value: string, immediate: boolean): void {
    clearTimeout(this.timer)
    this.generation++
    this.query = value
    this.error = ''
    this.cursor = ''
    this.page = 0
    if (!value.trim()) {
      this.found = []
      this.busy = false
      return
    }
    this.busy = true
    this.timer = setTimeout(() => { this.load(false) }, immediate ? 0 : 180)
  }

  private async load(more: boolean): Promise<void> {
    const serial = ++this.generation
    this.busy = true
    this.error = ''
    const input: Obj = { q: this.query.trim(), limit: 20 }
    const kind = this.kind || filters[this.filter]
    if (kind) input['types'] = [kind]
    if (more) input['cursor'] = this.cursor
    try {
      const response = await api.post('/search', input)
      if (serial !== this.generation) return
      this.found = searchPage(more ? this.found : [], rows(response), kind)
      this.cursor = str(response, 'nextCursor')
      this.page = more ? this.page + 1 : 1
    } catch (err) {
      if (serial === this.generation) this.error = (err as Error).message
    } finally {
      if (serial === this.generation) this.busy = false
    }
  }

  private describe(hit: Obj): string {
    const kind = str(hit, 'type')
    const row = this.item(hit)
    if (kind === 'report') {
      const index = periods.indexOf(str(row, 'type'))
      return (index >= 0 ? periodNames[index] : '复盘') + ' · ' + str(row, 'periodStart')
    }
    if (kind === 'inbox') return '收集箱 · ' + (str(row, 'siteName') || captureSource(str(row, 'source')))
    const status = str(row, 'status')
    return '待办 · ' + (status === 'done' ? '已完成' : status === 'doing' ? '进行中' : '待处理')
  }

  private select(index: number): void {
    if (this.filter === index) return
    this.filter = index
    this.edit(this.query, true)
  }

  private refresh(): void {
    if (Date.now() < this.skipRevisionUntil) {
      this.skipRevisionUntil = 0
      return
    }
    if (!this.query.trim() || this.kind || this.busy || this.page > 1 || this.previewOpen) return
    this.load(false)
  }

  private label(kind: string): string {
    if (kind === 'task') return '待办'
    return kind === 'inbox' ? '收集箱' : '复盘'
  }

  private item(hit: Obj): Obj {
    return obj(hit, str(hit, 'type'))
  }

  private icon(kind: string): Resource {
    if (kind === 'task') return $r('sys.symbol.checkmark_square')
    return kind === 'inbox' ? $r('sys.symbol.bookmark') : $r('sys.symbol.book')
  }

  private tapHit(hit: Obj): void {
    const type = str(hit, 'type')
    const row = this.item(hit)
    const id = str(row, 'id')
    if (!this.kind && this.paneWidth < 600 && type === 'task' && id) {
      this.openTaskPreview(row)
      return
    }
    this.choose(type, id, row)
  }

  private openTaskPreview(row: Obj): void {
    const id = str(row, 'id')
    if (!id) return
    this.previewTask = row
    this.previewOpen = true
    this.previewBusy = false
    this.fetchPreviewTask(id)
  }

  private async fetchPreviewTask(id: string): Promise<void> {
    const seq = ++this.previewSeq
    this.previewLoading = true
    try {
      const fresh = await api.get('/tasks/' + encodeURIComponent(id))
      if (!this.mounted || seq !== this.previewSeq || !this.previewOpen) return
      if (str(fresh, 'id') === id) this.previewTask = fresh
    } catch {
      // Keep the search hit snapshot when detail lookup fails transiently.
    } finally {
      if (this.mounted && seq === this.previewSeq) this.previewLoading = false
    }
  }

  private updateFoundTask(task: Obj): void {
    const id = str(task, 'id')
    if (!id) return
    this.found = this.found.map((hit: Obj) => {
      if (str(hit, 'type') !== 'task' || str(this.item(hit), 'id') !== id) return hit
      const nextHit: Obj = {}
      for (const key of Object.keys(hit)) nextHit[key] = hit[key]
      const merged: Obj = {}
      const prev = this.item(hit)
      for (const key of Object.keys(prev)) merged[key] = prev[key]
      for (const key of Object.keys(task)) {
        if (task[key] !== undefined) merged[key] = task[key]
      }
      nextHit['task'] = merged
      return nextHit
    })
  }

  private async togglePreviewDone(): Promise<void> {
    const id = str(this.previewTask, 'id')
    if (!id || this.previewBusy) return
    const wasDone = str(this.previewTask, 'status') === 'done'
    this.previewBusy = true
    const path = '/tasks/' + encodeURIComponent(id)
    try {
      let updated: Obj
      if (wasDone) {
        const completionId = str(this.previewTask, 'completionId')
        if (completionId) {
          updated = await api.post(path + '/uncomplete', { completionId: completionId })
        } else {
          const patch: Obj = {}
          patch['status'] = 'todo'
          if (str(this.previewTask, 'updatedAt')) patch['expectedUpdatedAt'] = str(this.previewTask, 'updatedAt')
          updated = await api.patch(path, patch)
        }
      } else {
        updated = await api.post(path + '/complete', {})
      }
      if (!this.mounted) return
      const nextTask: Obj = {}
      for (const key of Object.keys(this.previewTask)) nextTask[key] = this.previewTask[key]
      const responseTask = obj(updated, 'task')
      const source = str(responseTask, 'id') ? responseTask : updated
      if (str(source, 'id')) {
        for (const key of Object.keys(source)) {
          if (source[key] !== undefined) nextTask[key] = source[key]
        }
      } else {
        nextTask['status'] = wasDone ? 'todo' : 'done'
      }
      const undo = obj(updated, 'undo')
      if (!wasDone && str(undo, 'completionId')) {
        nextTask['completionId'] = str(undo, 'completionId')
      } else if (wasDone) {
        nextTask['completionId'] = ''
      }
      this.previewTask = nextTask
      this.updateFoundTask(nextTask)
      this.skipRevisionUntil = Date.now() + 800
      vToast.success(wasDone ? '已重新打开待办' : '已完成待办')
    } catch (err) {
      if (this.mounted) vToast.error((err as Error).message)
    } finally {
      if (this.mounted) this.previewBusy = false
    }
  }

  private openPreviewFull(): void {
    const task = this.previewTask
    const id = str(task, 'id')
    this.previewOpen = false
    if (id) this.choose('task', id, task)
  }

  private statusLabel(status: string): string {
    if (status === 'done') return '已完成'
    if (status === 'doing') return '进行中'
    return '待处理'
  }

  private statusColor(status: string): Resource {
    if (status === 'done') return $r('app.color.deep')
    if (status === 'doing') return $r('app.color.blue')
    return $r('app.color.muted')
  }

  private statusBg(status: string): Resource {
    if (status === 'done') return $r('app.color.accentSoft')
    if (status === 'doing') return $r('app.color.blueSoft')
    return $r('app.color.mutedSurface')
  }

  private priorityLabel(priority: number): string {
    if (priority === 0) return '紧急'
    if (priority === 1) return '高优先级'
    if (priority === 2) return '中优先级'
    return '低优先级'
  }

  private priorityColor(priority: number): Resource {
    if (priority === 0) return $r('app.color.danger')
    if (priority === 1) return $r('app.color.amber')
    if (priority === 2) return $r('app.color.blue')
    return $r('app.color.muted')
  }

  private priorityBg(priority: number): Resource {
    if (priority === 0) return $r('app.color.dangerSoft')
    if (priority === 1) return $r('app.color.amberSoft')
    if (priority === 2) return $r('app.color.blueSoft')
    return $r('app.color.field')
  }

  private dueText(task: Obj): string {
    const due = str(task, 'dueAt')
    if (!due) return ''
    return eventTime(due, str(api.user, 'timezone', 'UTC'), false) || due.slice(0, 10)
  }

  @Builder
  private taskPreviewSheet() {
    Column({ space: VSpace.md }) {
      Row({ space: VSpace.sm }) {
        Button({ type: ButtonType.Normal }) {
          Stack() {
            if (this.previewBusy) {
              LoadingProgress().width(16).height(16).color($r('app.color.accent'))
            } else if (str(this.previewTask, 'status') === 'done') {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(22).fontColor([$r('app.color.accent')])
            } else {
              Circle().width(20).height(20).fill(Color.Transparent)
                .stroke($r('app.color.subtle')).strokeWidth(1.5)
            }
          }.width(VSize.denseHit).height(VSize.denseHit)
        }.width(VSize.denseHit).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
          .enabled(!this.previewBusy)
          .accessibilityText(str(this.previewTask, 'status') === 'done' ? '重新打开待办' : '勾选完成待办')
          .onClick(() => this.togglePreviewDone())
        Text(str(this.previewTask, 'title'))
          .fontSize(VType.section).fontWeight(FontWeight.Medium).lineHeight('24fp')
          .fontColor(str(this.previewTask, 'status') === 'done' ? $r('app.color.muted') : $r('app.color.ink'))
          .decoration({ type: str(this.previewTask, 'status') === 'done' ? TextDecorationType.LineThrough : TextDecorationType.None })
          .layoutWeight(1).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        VIconButton({ glyph: $r('sys.symbol.xmark'), label: '关闭预览', tap: () => { this.previewOpen = false } })
      }.width('100%').alignItems(VerticalAlign.Top)

      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(VSpace.sm), cross: LengthMetrics.vp(VSpace.xs) } }) {
        Text(this.statusLabel(str(this.previewTask, 'status')))
          .fontSize(VType.caption).fontWeight(FontWeight.Medium)
          .fontColor(this.statusColor(str(this.previewTask, 'status')))
          .backgroundColor(this.statusBg(str(this.previewTask, 'status')))
          .padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 }).borderRadius(VRadius.pill)
        Text(this.priorityLabel(num(this.previewTask, 'priority', 3)))
          .fontSize(VType.caption).fontWeight(FontWeight.Medium)
          .fontColor(this.priorityColor(num(this.previewTask, 'priority', 3)))
          .backgroundColor(this.priorityBg(num(this.previewTask, 'priority', 3)))
          .padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 }).borderRadius(VRadius.pill)
        if (this.dueText(this.previewTask)) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.calendar')).fontSize(12).fontColor([$r('app.color.deep')])
            Text('截止 ' + this.dueText(this.previewTask))
              .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
          }.padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 })
            .backgroundColor($r('app.color.field')).borderRadius(VRadius.pill)
        }
      }.width('100%')

      if (str(this.previewTask, 'notes').trim()) {
        Text(str(this.previewTask, 'notes').trim())
          .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted'))
          .width('100%').maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding(VSpace.sm).backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.field)
      } else if (this.previewLoading) {
        VSkeletonRows({ count: 1, compact: true, card: false })
      }

      Divider().color($r('app.color.line')).strokeWidth(0.5)

      Row({ space: VSpace.sm }) {
        VAction({
          label: this.previewBusy ? '处理中…' : str(this.previewTask, 'status') === 'done' ? '重新打开' : '勾选完成',
          mode: str(this.previewTask, 'status') === 'done' ? 'secondary' : 'soft',
          disabled: this.previewBusy,
          tap: () => this.togglePreviewDone()
        })
        Blank()
        VAction({ label: '打开完整编辑', mode: 'primary', tap: () => this.openPreviewFull() })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.md, bottom: VSpace.xl })
  }

  @Builder
  private result(hit: Obj) {
    Column() {
      Row({ space: VSpace.md }) {
        SymbolGlyph(this.icon(str(hit, 'type'))).fontSize(VSize.icon).fontColor([$r('app.color.deep')])
        Column({ space: VSpace.xs }) {
          Text(str(this.item(hit), 'title')).fontSize(VType.body).lineHeight('22fp')
            .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.describe(hit)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph(this.kind ? $r('sys.symbol.plus') : $r('sys.symbol.chevron_right'))
          .fontSize(this.kind ? VSize.icon : VType.caption).fontColor([$r('app.color.subtle')])
      }.width('100%').constraintSize({ minHeight: VSize.hit })
      .padding({ left: VSpace.sm, right: VSpace.sm, top: VSpace.md, bottom: VSpace.md })
      .backgroundColor(this.selectedId === str(this.item(hit), 'id') ? $r('app.color.selected') : Color.Transparent)
      .borderRadius(VRadius.control)
      Divider().color($r('app.color.line'))
    }.width('100%')
  }

  build() {
    Column({ space: VSpace.sm }) {
      Search({ value: this.query, placeholder: this.kind ? '搜索要插入的' + this.label(this.kind) :
        this.filter ? '搜索' + this.label(filters[this.filter]) : '搜索待办、收集和复盘' })
        .textFont({ size: VType.body }).fontColor($r('app.color.ink')).backgroundColor($r('app.color.field'))
        .placeholderColor($r('app.color.subtle')).borderRadius(VRadius.field)
        .maxLength(200).height(VSize.field).searchButton('搜索', { fontColor: $r('app.color.deep'), fontSize: VType.label })
        .onChange((value: string) => this.edit(value, false)).onSubmit((value: string) => this.edit(value, true))
      if (!this.kind) {
        VSegment({ labels: ['全部', '待办', '收集', '复盘'], selected: this.filter,
          select: (index: number) => this.select(index) })
      }
      if (!this.query.trim()) {
        Text(this.kind ? '输入关键词，点按结果插入当前位置' : '输入关键词后会自动搜索')
          .fontColor($r('app.color.subtle')).fontSize(VType.control).margin({ top: VSpace.md })
      }
      if (this.error) {
        Issue({ message: this.error, retry: () => this.load(this.page > 0 && this.cursor !== '') })
      }
      if (this.busy && this.found.length === 0 && this.query.trim()) {
        VSkeletonRows({ count: 4, compact: true })
      }
      if (!this.busy && !this.error && this.found.length === 0 && this.query.trim()) {
        Text('没有找到相关内容').fontSize(VType.label).fontColor($r('app.color.muted')).margin({ top: VSpace.lg })
      }
      List({ scroller: this.scroller }) {
        ForEach(this.found, (hit: Obj) => {
          ListItem() {
            this.result(hit)
          }.accessibilityGroup(true).accessibilitySelected(this.selectedId === str(this.item(hit), 'id'))
          .onClick(() => this.tapHit(hit))
        }, (hit: Obj) => str(hit, 'type') + str(this.item(hit), 'id') + str(this.item(hit), 'title') + this.describe(hit))
        ListItem() {
          Row() {
            if (this.busy && this.found.length > 0) {
              LoadingProgress().width(26).height(26).color($r('app.color.accent'))
            } else if (!this.busy && this.cursor) {
              VAction({ label: '更多结果', mode: 'plain', tap: () => this.load(true) })
            }
          }.width('100%').justifyContent(FlexAlign.Center).padding({ top: VSpace.sm, bottom: VSpace.md })
        }
      }.layoutWeight(1).width('100%').edgeEffect(VScroll.edge, VScroll.page)
    }.width('100%').height(this.kind ? 260 : '100%')
    .padding(this.kind ? 0 : this.paneWidth < 320 ? VSpace.sm : VSpace.lg)
    .bindSheet($$this.previewOpen, this.taskPreviewSheet(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      showClose: false,
      dragBar: true,
      preferType: SheetType.BOTTOM,
      backgroundColor: $r('app.color.elevated'),
      onDisappear: () => { this.previewOpen = false }
    })
  }
}
