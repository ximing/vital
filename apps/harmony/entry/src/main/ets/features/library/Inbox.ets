import { DraftFile } from '../../core/Drafts'
import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction, VSegment, VIconButton, VSectionHeader } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { common } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, str, rows, obj } from '../../core/Json'
import { sync, SyncDelta } from '../../core/Sync'
import { SharedDraft } from '../../core/NativeBridge'
import { DROP_TYPES, extractDrop } from '../../core/DropHelper'
import { visionOcr } from '../../core/VisionOcr'
import { applyInboxDelta, eventTime, captureInput, captureSource, inboxPage, matchesInbox, ReportLine, webUrl } from './Model'
import { Markdown } from './Markdown'
import { DocumentTitle, notice, Issue, markChecklist, RelatedTasks, shareOriginal } from './Controls'

const filters: string[] = ['all', 'unread', 'later', 'archived']
const names: string[] = ['全部', '未读', '收藏', '归档']
const zhDateFormatters = new Map<string, Intl.DateTimeFormat>()

function zhDateFormatter(timezone: string): Intl.DateTimeFormat {
  const zone = timezone || 'UTC'
  let formatter = zhDateFormatters.get(zone)
  if (!formatter) {
    if (zhDateFormatters.size > 16) zhDateFormatters.clear()
    formatter = new Intl.DateTimeFormat('zh-CN', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit' })
    zhDateFormatters.set(zone, formatter)
  }
  return formatter
}

class InboxRow {
  id: string
  updatedAt: string
  header: string
  item: Obj

  constructor(id: string, updatedAt: string, header: string, item: Obj) {
    this.id = id
    this.updatedAt = updatedAt
    this.header = header
    this.item = item
  }
}

class InboxSource implements IDataSource {
  private listeners: DataChangeListener[] = []
  private rows: InboxRow[] = []

  update(items: InboxRow[], incremental: boolean = false): void {
    if (incremental && this.rows.length > 0 && items.length >= this.rows.length) {
      let samePrefix = true
      for (let i = 0; i < this.rows.length; i++) {
        const prev = this.rows[i]
        const next = items[i]
        if (prev.id !== next.id || prev.updatedAt !== next.updatedAt || prev.header !== next.header) {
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
    if (!incremental && this.rows.length > 0 && this.rows.length === items.length) {
      let sameOrder = true
      const changed: number[] = []
      for (let i = 0; i < items.length; i++) {
        const prev = this.rows[i]
        const next = items[i]
        if (prev.id !== next.id) {
          sameOrder = false
          break
        }
        if (prev.updatedAt !== next.updatedAt || prev.header !== next.header || prev.item !== next.item) {
          changed.push(i)
        }
      }
      if (sameOrder) {
        this.rows = items
        for (const index of changed) {
          this.listeners.forEach((listener: DataChangeListener) => listener.onDataChange(index))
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

  getData(index: number): InboxRow {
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
export struct Inbox {
  @Prop @Watch('resumeInbox') paneActive: boolean = true
  @Prop paneWidth: number = 360
  @State private refreshing: boolean = false
  @State private similar: Obj[] = []
  @State private converted: string = ''
  private scroller: Scroller = new Scroller()
  private source: InboxSource = new InboxSource()
  @Prop selectedId: string = ''
  @Prop @Watch('onRevision') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private selected: number = 0
  @State private items: Obj[] = []
  @State private unreadCount: number = 0
  @State private next: string = ''
  @State private loading: boolean = false
  @State private error: string = ''
  @State private dragOver: boolean = false
  private pending: boolean = false
  private generation: number = 0
  private headSequence: number = 0
  private pages: number = 1
  private offDelta: () => void = () => {}
  private deltaHandledUntil: number = 0
  private deferredChanges: Map<string, Obj> = new Map()
  private deferredDay: boolean = false
  private loadedIds: Set<string> = new Set()

  private resumeInbox(): void {
    if (!this.paneActive) return
    if (this.deferredChanges.size > 0) {
      const changes = Array.from(this.deferredChanges.values())
      this.deferredChanges.clear()
      this.mergeDelta(changes)
    } else if (this.deferredDay && this.items.length) {
      this.source.update(this.buildRows(this.items), false)
    }
    this.deferredDay = false
  }

  aboutToAppear(): void {
    this.offDelta = sync.addDeltaListener((delta: SyncDelta) => this.onSyncDelta(delta))
    this.refresh()
  }

  aboutToDisappear(): void {
    this.offDelta()
    this.offDelta = () => {}
    this.generation++
    this.headSequence++
  }

  private refresh(): void {
    this.pages = 1
    this.load(false)
  }

  private onRevision(): void {
    if (Date.now() < this.deltaHandledUntil) {
      this.deltaHandledUntil = 0
      return
    }
    if (this.items.length === 0 || this.pages <= 1) {
      this.load(false)
    } else {
      this.refreshHead()
    }
  }

  private applyVisible(visible: Obj[], incremental: boolean): void {
    const filter = filters[this.selected]
    this.items = visible
    this.source.update(this.buildRows(visible), incremental)
    if (filter === 'all') {
      this.unreadCount = visible.filter((item: Obj) => matchesInbox(item, 'unread')).length
    } else if (filter === 'unread') {
      this.unreadCount = visible.length
    } else if (!incremental) {
      this.syncUnreadCount(this.generation)
    }
  }

  private mergeDelta(changes: Obj[]): void {
    const filter = filters[this.selected]
    const visible = applyInboxDelta(this.items, changes, filter)
    this.applyVisible(visible, false)
  }

  private onSyncDelta(delta: SyncDelta): void {
    if (!this.paneActive) {
      // A head refresh cannot remove deleted items on page 2+. Keep only the
      // latest projection of each loaded id plus up to one page of new ids.
      for (const row of delta.inbox) {
        const id = str(row, 'id')
        if (id && (this.loadedIds.has(id) || this.deferredChanges.has(id) || this.deferredChanges.size < 50)) {
          this.deferredChanges.set(id, row)
        }
      }
      this.deferredDay = this.deferredDay || delta.dayChanged
      this.deltaHandledUntil = 0
      return
    }
    if (delta.inbox.length > 0) {
      this.deltaHandledUntil = Date.now() + 800
      this.mergeDelta(delta.inbox)
    } else if (delta.dayChanged && this.items.length > 0) {
      this.deltaHandledUntil = Date.now() + 800
      this.source.update(this.buildRows(this.items), false)
    }
  }

  private async refreshHead(): Promise<void> {
    // A head refresh must not steal the in-flight page's loading/finally token.
    const serial = ++this.headSequence
    const filter = filters[this.selected]
    const path = '/inbox?limit=50' + (filter === 'all' ? '' : '&status=' + filter)
    try {
      const response = await api.get(path)
      if (serial !== this.headSequence) return
      const visible = applyInboxDelta(this.items, rows(response), filter)
      this.applyVisible(visible, false)
    } catch {
      // Keep current loaded pages intact on transient background refresh error.
    }
  }

  private buildRows(items: Obj[]): InboxRow[] {
    const result: InboxRow[] = []
    this.loadedIds.clear()
    let previousBucket = ''
    for (let i = 0; i < items.length; i++) {
      const item = items[i]
      this.loadedIds.add(str(item, 'id'))
      const currentBucket = this.bucket(item)
      const header = i > 0 && currentBucket !== previousBucket ? currentBucket : ''
      previousBucket = currentBucket
      result.push(new InboxRow(str(item, 'id'), str(item, 'updatedAt'), header, item))
    }
    return result
  }

  private async syncUnreadCount(serial: number): Promise<void> {
    try {
      const response = await api.get('/inbox?status=unread&limit=100')
      if (serial !== this.generation) return
      const unread = rows(response).filter((item: Obj) => matchesInbox(item, 'unread'))
      this.unreadCount = str(response, 'nextCursor') ? Math.max(100, unread.length) : unread.length
    } catch {
      // Non-blocking badge calibration; keep previous count on transient failure.
    }
  }

  private async load(more: boolean): Promise<void> {
    if (more && (!this.paneActive || this.loading || !this.next)) return
    if (!more) this.headSequence++
    const serial = ++this.generation
    this.error = ''
    this.loading = true
    const filter = filters[this.selected]
    const path = '/inbox?limit=50' + (filter === 'all' ? '' : '&status=' + filter)
    const cursor = more ? this.next : ''
    try {
      const response = await api.get(path + (cursor ? '&cursor=' + encodeURIComponent(cursor) : ''))
      if (serial !== this.generation) return
      const loaded = inboxPage(more ? this.items : [], rows(response))
      this.next = str(response, 'nextCursor')
      const visible = loaded.filter((item: Obj) => matchesInbox(item, filter))
      this.applyVisible(visible, more)
      this.pages = more ? this.pages + 1 : 1
    } catch (err) {
      if (serial === this.generation) this.error = (err as Error).message
    } finally {
      if (serial === this.generation) {
        this.loading = false
        this.refreshing = false
      }
    }
  }

  private select(index: number): void {
    if (this.selected === index) return
    this.selected = index
    this.similar = []
    this.converted = ''
    this.items = []
    this.source.update([])
    this.next = ''
    this.pages = 1
    this.refresh()
  }

  private timezone(): string {
    return str(api.user, 'timezone', 'UTC')
  }

  private date(date: Date): string {
    return zhDateFormatter(this.timezone()).format(date)
  }

  private bucket(item: Obj): string {
    const date = new Date(str(item, 'createdAt'))
    if (!Number.isFinite(date.getTime())) return '更早'
    const stamp = this.date(date)
    if (stamp === this.date(new Date())) return '今天'
    if (stamp === this.date(new Date(Date.now() - 86400000))) return '昨天'
    return Date.now() - date.getTime() < 604800000 ? '近一周' : '更早'
  }

  private sourceTileColor(source: string): Resource {
    if (source === 'extension') return $r('app.color.srcExtension')
    if (source === 'wechat') return $r('app.color.srcWechat')
    if (source === 'web') return $r('app.color.srcWeb')
    if (source === 'mobile') return $r('app.color.srcMobile')
    return $r('app.color.srcManual')
  }

  private tileChar(item: Obj): string {
    const label = (str(item, 'siteName') || captureSource(str(item, 'source')) || '收').trim()
    return String.fromCodePoint(label.codePointAt(0) ?? 0x6536).toUpperCase()
  }

  private isItemUnread(item: Obj): boolean {
    return str(item, 'status') === 'unread' && !str(item, 'readAt')
  }

  private meta(item: Obj): string {
    const time = eventTime(str(item, 'capturedAt') || str(item, 'createdAt'), this.timezone(), true)
    const source = str(item, 'siteName') || captureSource(str(item, 'source'))
    return source + (time ? ' · ' + time : '')
  }

  private async inboxListId(): Promise<string> {
    try {
      const inbox = rows(await api.get('/lists')).find((row: Obj) => str(row, 'kind') === 'inbox')
      return inbox ? str(inbox, 'id') : ''
    } catch {
      return ''
    }
  }

  private async confirmDelete(item: Obj): Promise<boolean> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '从收集箱删除？', message: str(item, 'title'),
        buttons: [{ text: '取消', color: $r('app.color.muted') }, { text: '删除', color: $r('app.color.danger') }]
      })
      return result.index === 1
    } catch {
      return false
    }
  }

  private async quickAction(item: Obj, action: string): Promise<void> {
    if (this.pending) return
    this.pending = true
    const id = str(item, 'id')
    const path = '/inbox/' + encodeURIComponent(id)
    try {
      if (action === 'delete') {
        if (!await this.confirmDelete(item)) return
        await api.del(path)
        this.deltaHandledUntil = Date.now() + 800
        const deleted: Obj = {}
        deleted['id'] = id
        deleted['deletedAt'] = new Date().toISOString()
        this.mergeDelta([deleted])
        if (this.selectedId === id) this.go('inbox', '')
        vToast.success('已从收集箱删除')
      } else if (action === 'convert') {
        const listId = await this.inboxListId()
        const body: Obj = listId ? { listId: listId } : {}
        const result = await api.post(path + '/convert', body)
        const task = obj(result, 'task')
        const taskId = str(task, 'id')
        this.converted = taskId
        this.similar = rows(result, 'similarOpenTasks')
        if (!this.similar.length) this.similar = rows(task, 'similarOpenTasks')
        const updated = obj(result, 'inbox')
        this.deltaHandledUntil = Date.now() + 800
        if (str(updated, 'id')) {
          this.mergeDelta([updated])
        } else {
          const patched: Obj = {}
          for (const key of Object.keys(item)) patched[key] = item[key]
          patched['status'] = 'converted'
          if (taskId) patched['convertedTaskId'] = taskId
          patched['updatedAt'] = new Date().toISOString()
          this.mergeDelta([patched])
        }
        if (taskId) {
          vToast.success('已转为待办', '', '查看任务', () => this.go('task', taskId))
        } else {
          vToast.success('已转为待办')
        }
      } else if (action === 'export') {
        const exported = await api.post(path + '/export-inwit', {})
        this.deltaHandledUntil = Date.now() + 800
        if (str(exported, 'id')) this.mergeDelta([exported])
        vToast.success('已转存至 Inwit')
      } else if (action === 'share') {
        await shareOriginal(this.getUIContext().getHostContext() as common.UIAbilityContext,
          str(item, 'title'), str(item, 'originalUrl'))
      } else if (action === 'copy') {
        const link = webUrl(str(item, 'originalUrl'))
        if (!link) return
        await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link))
        vToast.success('已复制原文链接')
      } else if (action === 'read') {
        const updated = await api.patch(path, { readAt: str(item, 'readAt') ? null : new Date().toISOString() })
        this.deltaHandledUntil = Date.now() + 800
        if (str(updated, 'id')) this.mergeDelta([updated])
      } else {
        const updated = await api.patch(path, { status: str(item, 'status') === action ? 'unread' : action })
        this.deltaHandledUntil = Date.now() + 800
        if (str(updated, 'id')) this.mergeDelta([updated])
      }
    } catch (err) {
      vToast.error((err as Error).message)
    } finally {
      this.pending = false
    }
  }

  @Builder
  private actions(item: Obj) {
    Menu() {
      MenuItem({ content: '打开' }).onClick(() => this.go('article', str(item, 'id')))
      MenuItem({ content: str(item, 'readAt') ? '标为未读' : '标为已读' }).onClick(() => this.quickAction(item, 'read'))
      if (str(item, 'status') !== 'converted') {
        MenuItem({ content: str(item, 'status') === 'later' ? '取消收藏' : '收藏' })
          .onClick(() => this.quickAction(item, 'later'))
        MenuItem({ content: str(item, 'status') === 'archived' ? '取消归档' : '归档' })
          .onClick(() => this.quickAction(item, 'archived'))
        MenuItem({ content: '转为待办' }).onClick(() => this.quickAction(item, 'convert'))
      }
      if (str(item, 'convertedTaskId')) {
        MenuItem({ content: '查看待办' }).onClick(() => this.go('task', str(item, 'convertedTaskId')))
      }
      if (!str(item, 'inwitDocumentId')) {
        MenuItem({ content: '转存 Inwit' }).onClick(() => this.quickAction(item, 'export'))
      }
      if (webUrl(str(item, 'originalUrl'))) {
        MenuItem({ content: '分享原文' }).onClick(() => this.quickAction(item, 'share'))
        MenuItem({ content: '复制链接' }).onClick(() => this.quickAction(item, 'copy'))
      }
      MenuItem({ content: '删除' }).contentFontColor($r('app.color.danger')).onClick(() => this.quickAction(item, 'delete'))
    }
  }

  private segmentLabels(): string[] {
    const unread = this.unreadCount > 0 ?
      '未读 ' + (this.unreadCount > 99 ? '99+' : this.unreadCount.toString()) : '未读'
    return ['全部', unread, '收藏', '归档']
  }

  // The folder tracks status. The individual unread dot also considers readAt.
  private folderCount(): string {
    return this.selected ? names[this.selected] + ' ' + this.items.length :
      '未读 ' + this.items.filter((item: Obj) => matchesInbox(item, 'unread')).length
  }

  @Builder
  private story(row: InboxRow) {
    Column({ space: VSpace.xs }) {
      if (row.header) {
        VSectionHeader({ title: row.header }).margin({ top: VSpace.md, bottom: VSpace.xs })
      }
      Column({ space: VSpace.sm }) {
        Row({ space: VSpace.sm }) {
          Stack() {
            Text(this.tileChar(row.item)).fontSize(VType.caption).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.onAccent'))
          }.width(24).height(24).borderRadius(VRadius.small)
            .backgroundColor(this.sourceTileColor(str(row.item, 'source')))
          Text(str(row.item, 'title')).fontSize(VType.body).lineHeight('22fp')
            .fontWeight(this.isItemUnread(row.item) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.isItemUnread(row.item) ? $r('app.color.ink') : $r('app.color.muted'))
            .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.isItemUnread(row.item)) {
            Circle().width(8).height(8).fill($r('app.color.accent')).margin({ top: 6 })
          }
        }.width('100%').alignItems(VerticalAlign.Top)

        if (str(row.item, 'excerpt') && str(row.item, 'excerpt').trim() !== str(row.item, 'title').trim()) {
          Text(str(row.item, 'excerpt')).fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Row({ space: VSpace.sm }) {
          Text(this.meta(row.item)).fontSize(VType.caption).fontColor($r('app.color.subtle')).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (str(row.item, 'status') === 'later') {
            SymbolGlyph($r('sys.symbol.star_fill')).fontSize(14).fontColor([$r('app.color.amber')])
          }
          if (str(row.item, 'status') === 'converted') {
            Text('已转任务').fontSize(VType.micro).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
              .padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 }).borderRadius(VRadius.pill)
          }
          if (str(row.item, 'inwitDocumentId')) {
            Text('已转存').fontSize(VType.micro).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.blue')).backgroundColor($r('app.color.blueSoft'))
              .padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 }).borderRadius(VRadius.pill)
          }
          Button('···', { type: ButtonType.Normal }).fontColor($r('app.color.subtle')).fontSize(VType.body)
            .height(VSize.denseHit).width(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
            .accessibilityText('整理 ' + str(row.item, 'title')).bindMenu(() => { this.actions(row.item) })
        }.width('100%').alignItems(VerticalAlign.Center)
      }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.md, bottom: VSpace.xs })
        .backgroundColor(this.selectedId === row.id ? $r('app.color.selected') : $r('app.color.surface'))
        .borderRadius(VRadius.panel)
        .border({ width: this.selectedId === row.id ? 1 : 0.5,
          color: this.selectedId === row.id ? $r('app.color.accent') : $r('app.color.line') })
        .shadow(VShadow.card)
        .accessibilityGroup(true).accessibilityDescription('轻点阅读，长按可分享或整理')
        .accessibilitySelected(this.selectedId === row.id)
        .onClick(() => this.go('article', row.id))
        .bindContextMenu(() => { this.actions(row.item) }, ResponseType.LongPress)
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: VSpace.sm })
  }

  private gutter(): number {
    return this.paneWidth < 330 ? VSpace.sm : VSpace.lg
  }

  private handleDrop(event: DragEvent): void {
    this.dragOver = false
    try {
      const draft: SharedDraft | null = extractDrop(event)
      if (!draft) {
        vToast.error('未识别到可收集的链接或文本')
        return
      }
      try {
        event.setResult(DragResult.DRAG_SUCCESSFUL)
      } catch {
        // Result reporting is best-effort across HarmonyOS drag sources.
      }
      AppStorage.setOrCreate('vital.sharedDraft', JSON.stringify(draft))
      vToast.success('已接收拖入内容')
      this.go('capture', '')
    } catch {
      vToast.error('无法解析拖入内容')
    }
  }

  build() {
    Column({ space: VSpace.xs }) {
      Column() {
        VSegment({ labels: this.segmentLabels(), selected: this.selected, select: (index: number) => this.select(index) })
      }.width('100%').padding({ left: this.gutter(), right: this.gutter() })
      if (this.dragOver) {
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.plus_circle')).fontSize(16).fontColor([$r('app.color.accent')])
          Text('松手收集到 Vital').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
        }.width('100%').justifyContent(FlexAlign.Center)
          .padding({ top: VSpace.sm, bottom: VSpace.sm, left: VSpace.md, right: VSpace.md })
          .margin({ left: this.gutter(), right: this.gutter() })
          .backgroundColor($r('app.color.accentSoft'))
          .borderRadius(VRadius.control)
          .border({ width: 1, color: $r('app.color.accent') })
      }
      if (this.error) {
        Column() {
          Issue({ message: this.error, retry: () => this.refresh() })
        }.width('100%').padding({ left: this.gutter(), right: this.gutter() })
      }
      Refresh({ refreshing: $$this.refreshing }) {
        List({ scroller: this.scroller }) {
          ListItem() {
            Row({ space: VSpace.sm }) {
              if (this.items.length) {
                VSectionHeader({ title: this.bucket(this.items[0]), rightText: this.folderCount() }).layoutWeight(1)
              } else {
                Text(this.folderCount()).fontSize(VType.caption).fontColor($r('app.color.subtle')).layoutWeight(1)
              }
              VIconButton({ glyph: $r('sys.symbol.arrow_clockwise'), label: '刷新收集箱', busy: this.loading,
                tap: () => this.refresh() })
            }.width('100%').padding({ left: this.gutter(), right: Math.max(0, this.gutter() - 8) })
          }
          if (this.converted) {
            ListItem() {
              Column({ space: VSpace.sm }) {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(16).fontColor([$r('app.color.accent')])
                  Text('已转为待办').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
                  VAction({ label: '查看', mode: 'soft', tap: () => this.go('task', this.converted) })
                  VAction({ label: '关闭', mode: 'plain', tap: () => { this.converted = ''; this.similar = [] } })
                }.width('100%')
                if (this.similar.length) {
                  RelatedTasks({ rows: this.similar, close: () => { this.similar = [] },
                    choose: (id: string) => this.go('task', id) })
                }
              }.width('100%').padding(VSpace.md).backgroundColor($r('app.color.surface'))
                .borderRadius(VRadius.panel).border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
            }.padding({ left: this.gutter(), right: this.gutter(), bottom: VSpace.sm })
          }
          if (this.loading && this.items.length === 0) {
            ListItem() {
              VSkeletonRows({ count: 5 })
            }.padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.md })
          }
          LazyForEach(this.source, (row: InboxRow) => {
            ListItem() {
              this.story(row)
            }.padding({ left: this.gutter(), right: this.gutter() })
          }, (row: InboxRow) => row.id + ':' + row.updatedAt + ':' + row.header)
          ListItem() {
            Column({ space: VSpace.xs }) {
              if (this.loading && this.items.length > 0) {
                LoadingProgress().color($r('app.color.accent')).width(32).height(32)
              } else if (!this.loading && this.next) {
                VAction({ label: '加载更多', mode: 'secondary', tap: () => this.load(true) })
              } else if (!this.loading && !this.error && this.items.length === 0) {
                SymbolGlyph($r('sys.symbol.bookmark')).fontSize(26).fontColor([$r('app.color.subtle')])
                Text(this.selected === 0 ? '采集链接或记下一个想法，留待稍后阅读。' : '这里还没有内容')
                  .fontSize(VType.label).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
                VAction({ label: '新建收集', mode: 'soft', tap: () => this.go('capture', '') })
                  .margin({ top: VSpace.sm })
              }
            }.width('100%').padding({ top: VSpace.lg, left: VSpace.lg, right: VSpace.lg, bottom: this.paneWidth < 600 ? VSpace.lg : VSpace.xl })
          }
        }.width('100%').height('100%').cachedCount(6).edgeEffect(VScroll.edge, VScroll.page)
          .onReachEnd(() => {
            if (this.items.length > 8 && !this.error) this.load(true)
          })
      }.layoutWeight(1).width('100%').onRefreshing(() => this.refresh())
    }.width('100%').height('100%').padding({ top: VSpace.xs })
      .border({ width: this.dragOver ? 2 : 0, color: this.dragOver ? $r('app.color.accent') : Color.Transparent })
      .borderRadius(this.dragOver ? VRadius.panel : 0)
      .allowDrop(DROP_TYPES)
      .onDragEnter(() => { this.dragOver = true })
      .onDragLeave(() => { this.dragOver = false })
      .onDrop((event: DragEvent) => { this.handleDrop(event) })
  }
}

@Component
export struct Capture {
  @Prop pageKey: number = 0
  @Prop draftTab: string = ''
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop paneWidth: number = 360
  go: (route: string, id: string) => void = () => {}
  @State private showPreview: boolean = false
  @Prop initial: string
  back: () => void = () => {}
  @StorageProp('vital.sharedDraft') @Watch('consumeSharedDraft') private sharedDraftRaw: string = ''
  @State @Watch('stageDraft') private link: string = ''
  @State @Watch('stageDraft') private title: string = ''
  @State @Watch('stageDraft') private notes: string = ''
  @State private preview: Obj = {}
  @State private draftHint: string = ''
  @State private busy: boolean = false
  @State private ocrBusy: boolean = false
  @State private error: string = ''
  private saved: boolean = false

  private draft: DraftFile = new DraftFile()

  private onPaneActive(): void {
    if (!this.paneActive) return
    this.draft.offer(this.getUIContext(), (data: Obj) => {
      this.preview = {}
      this.link = str(data, 'link')
      this.title = str(data, 'title')
      this.notes = str(data, 'notes')
    })
    this.consumeSharedDraft()
  }

  private stageDraft(): void {
    this.draft.edit((): Obj | null => {
      if (this.saved || (!this.title && !this.link && !this.notes)) return null
      return { title: this.title, link: this.link, notes: this.notes }
    })
  }

  aboutToAppear(): void {
    this.link = webUrl(this.initial)
    if (!this.link) this.notes = this.initial
    this.draft.open(this.draftTab, 'capture')
    this.onPaneActive()
    guard.set('capture', this.initial, () => this.canLeave(), async () => this.draft.flush(), this.pageKey)
  }

  aboutToDisappear(): void {
    this.draft.close()
    guard.clear('capture', this.initial, this.pageKey)
  }

  private consumeSharedDraft(): void {
    if (!this.paneActive) return
    const raw = (this.sharedDraftRaw || (AppStorage.get<string>('vital.sharedDraft') ?? '')).trim()
    if (!raw) return
    AppStorage.setOrCreate('vital.sharedDraft', '')
    try {
      const parsed = JSON.parse(raw) as SharedDraft
      if (!parsed || typeof parsed !== 'object') return
      const draftUrl = typeof parsed.url === 'string' ? webUrl(parsed.url) : ''
      const draftTitle = typeof parsed.title === 'string' ? parsed.title.trim() : ''
      const draftText = typeof parsed.text === 'string' ? parsed.text.trim() : ''
      if (draftUrl) {
        this.link = draftUrl
        this.preview = {}
        this.draftHint = '已预填链接，可点「提取正文」获取完整内容'
      }
      if (draftTitle && !this.title.trim()) {
        this.title = draftTitle
      }
      if (draftText) {
        this.notes = this.notes.trim() ? this.notes + '\n\n' + draftText : draftText
      }
    } catch {
      // Ignore malformed shared draft payloads.
    }
  }

  private async recognizeImage(): Promise<void> {
    if (this.busy || this.ocrBusy) return
    this.ocrBusy = true
    this.error = ''
    try {
      const recognized = await visionOcr.pickAndRecognize()
      if (recognized === null) return
      const text = recognized.trim()
      if (!text) {
        vToast.error('未识别到有效文字')
        return
      }
      this.notes = this.notes.trim() ? this.notes + '\n\n' + text : text
      if (this.showPreview) this.showPreview = false
      vToast.success('已识别图片文字')
    } catch (err) {
      vToast.error((err as Error).message || '识图取字失败，请稍后重试')
    } finally {
      this.ocrBusy = false
    }
  }

  private async canLeave(): Promise<boolean> {
    if (this.saved) return true
    if (this.busy || this.ocrBusy) return false
    if (!this.title.trim() && !this.link.trim() && !this.notes.trim()) return true
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '放弃这次采集？', message: '离开后，未保存的输入会被清除。',
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃', color: $r('app.color.danger') }]
      })
      if (result.index === 1) this.draft.discard()
      return result.index === 1
    } catch {
      return false
    }
  }

  private changeLink(value: string): void {
    if (this.title === str(this.preview, 'title')) this.title = ''
    this.link = value
    this.preview = {}
    this.draftHint = ''
  }

  private async follow(url: string): Promise<void> {
    if (!webUrl(url)) return
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.openLink(url)
    } catch {
      notice(this.getUIContext(), '无法打开该链接')
    }
  }

  private async extract(): Promise<void> {
    if (this.busy || this.ocrBusy) return
    this.busy = true
    this.error = ''
    this.draftHint = ''
    try {
      const url = webUrl(this.link)
      if (!url || !/^https?:\/\//i.test(url)) throw new Error('请输入 HTTP 或 HTTPS 链接')
      this.preview = await api.post('/inbox/extract', { url: url })
      if (!this.title.trim()) this.title = str(this.preview, 'title')
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private async save(): Promise<void> {
    if (this.busy || this.ocrBusy || this.saved) return
    this.busy = true
    this.error = ''
    try {
      const input = captureInput(this.title, this.link, this.notes, this.preview)
      const item = await api.post('/inbox', input)
      this.saved = true
      this.draft.discard()
      markChecklist('capturedInbox')
      notice(this.getUIContext(), '已存入收集箱')
      if (str(item, 'id')) this.go('article', str(item, 'id'))
      else this.back()
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  build() {
    Column() {
      Row({ space: VSpace.xs }) {
        VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', disabled: this.busy || this.ocrBusy, tap: () => this.back() })
        Text('新建收集').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ label: this.busy ? '处理中…' : '存入', mode: 'primary',
          disabled: this.busy || this.ocrBusy || this.saved, tap: () => this.save() })
      }.width('100%').constraintSize({ minHeight: VSize.nav }).padding({ right: VSpace.md })
        .backgroundColor($r('app.color.surface'))
      Divider().color($r('app.color.line')).strokeWidth(0.5)
      Scroll() {
        Column({ space: VSpace.md }) {
          Column({ space: VSpace.md }) {
            DocumentTitle({ value: this.title, placeholder: '采集标题', limit: 500, disabled: this.busy,
              edit: (v: string) => { this.title = v } })
            Row({ space: VSpace.sm }) {
              Row({ space: VSpace.sm }) {
                SymbolGlyph($r('sys.symbol.link')).fontSize(VSize.icon).fontColor([$r('app.color.muted')])
                TextInput({ text: this.link, placeholder: '粘贴网址，可选' }).layoutWeight(1)
                  .height(VSize.field).fontSize(VType.label).padding(0).backgroundColor(Color.Transparent)
                  .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
                  .enabled(!this.busy).maxLength(2048).onChange((v: string) => this.changeLink(v))
              }.layoutWeight(1).padding({ left: VSpace.md, right: VSpace.sm })
                .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
                .border({ width: 0.5, color: $r('app.color.line') })
              VAction({ mode: 'secondary', label: '提取正文', disabled: this.busy || this.ocrBusy || !this.link.trim(),
                tap: () => this.extract() })
            }.width('100%')
            if (this.draftHint && !str(this.preview, 'title')) {
              Text(this.draftHint).fontSize(VType.caption).fontColor($r('app.color.deep'))
            }
            if (str(this.preview, 'title')) {
              Column({ space: VSpace.sm }) {
                Row({ space: VSpace.sm }) {
                  Text(str(this.preview, 'siteName', '网页预览')).layoutWeight(1)
                    .fontColor($r('app.color.deep')).fontSize(VType.control).fontWeight(FontWeight.Medium)
                  VAction({ label: '移除提取内容', mode: 'plain', disabled: this.busy, tap: () => { this.preview = {} } })
                }.width('100%')
                Divider().color($r('app.color.line')).strokeWidth(0.5)
                Text(str(this.preview, 'excerpt', str(this.preview, 'extractedText', '已提取链接信息')))
                  .fontColor($r('app.color.ink')).fontSize(VType.label).lineHeight('22fp').maxLines(6)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.sm)
                .backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.control)
                .border({ width: 0.5, color: $r('app.color.line') })
            }
            Row({ space: VSpace.sm }) {
              Column() {
                VSegment({ labels: str(this.preview, 'title') ? ['个人笔记', '预览'] : ['正文', '预览'],
                  selected: this.showPreview ? 1 : 0,
                  select: (index: number) => {
                    // Clear focus before the TextArea disappears to avoid reopening the keyboard.
                    if (index === 1) this.getUIContext().getFocusController().clearFocus()
                    this.showPreview = index === 1
                  } })
              }.width(str(this.preview, 'title') ? 164 : 142)
              Blank()
              if (this.ocrBusy) {
                LoadingProgress().width(18).height(18).color($r('app.color.accent'))
              }
              VAction({
                label: this.ocrBusy ? '识别中…' : '识图取字',
                mode: 'soft',
                disabled: this.busy || this.ocrBusy,
                tap: () => this.recognizeImage()
              })
            }.width('100%').alignItems(VerticalAlign.Center)
            Divider().color($r('app.color.line'))
            if (this.showPreview) {
              if (this.notes.trim()) {
                Markdown({ body: this.notes, follow: (url: string) => this.follow(url),
                  reference: (line: ReportLine) => this.go(line.kind === 'task' ? 'task' : 'article', line.id) })
              } else {
                Text(str(this.preview, 'title') ? '还没有个人笔记' : '还没有正文')
                  .fontColor($r('app.color.subtle')).fontSize(VType.body)
              }
            } else {
              TextArea({ text: this.notes,
                placeholder: str(this.preview, 'title') ? '补充个人备注或笔记（可选）' : '写下想法，或粘贴链接后提取正文。' })
                .fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('26fp')
                .backgroundColor(Color.Transparent).padding({ top: VSpace.xs, bottom: VSpace.sm, left: 0, right: 0 })
                .placeholderColor($r('app.color.subtle'))
                .height(str(this.preview, 'title') ? 160 : (this.paneWidth >= 540 ? 310 : 230))
                .enabled(!this.busy).onChange((v: string) => { this.notes = v })
            }
            if (this.error) {
              Text(this.error).fontSize(VType.label).fontColor($r('app.color.danger'))
            }
          }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md)
            .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
            .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: this.paneWidth < 340 ? VSpace.sm : VSpace.lg, right: this.paneWidth < 340 ? VSpace.sm : VSpace.lg,
            top: VSpace.md, bottom: VSpace.lg })
      }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
    }.width('100%').height('100%').constraintSize({ maxWidth: 720 }).backgroundColor($r('app.color.canvas'))
  }
}
