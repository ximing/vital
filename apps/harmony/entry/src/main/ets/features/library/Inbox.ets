import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction, VSegment, VIconButton, VSectionHeader } from '../../design/Controls'
import { common } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, str, rows, obj } from '../../core/Json'
import { eventTime, captureInput, captureSource, inboxPage, matchesInbox, ReportLine, webUrl } from './Model'
import { Markdown } from './Markdown'
import { DocumentTitle, notice, Issue, markChecklist, RelatedTasks, shareOriginal } from './Controls'

const filters: string[] = ['all', 'unread', 'later', 'archived']
const names: string[] = ['全部', '未读', '收藏', '归档']

@Component
export struct Inbox {
  @Prop paneWidth: number = 360
  @State private refreshing: boolean = false
  @State private similar: Obj[] = []
  @State private converted: string = ''
  private scroller: Scroller = new Scroller()
  @Prop selectedId: string = ''
  @Prop @Watch('refresh') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private selected: number = 0
  @State private items: Obj[] = []
  @State private next: string = ''
  @State private loading: boolean = false
  @State private error: string = ''
  private pending: boolean = false
  private generation: number = 0
  private pages: number = 1
  private timezone: string = str(api.user, 'timezone', 'UTC')

  aboutToAppear(): void {
    this.refresh()
  }

  aboutToDisappear(): void {
    this.generation++
  }

  private refresh(): void {
    this.load(false)
  }

  private async load(more: boolean): Promise<void> {
    const serial = ++this.generation
    this.error = ''
    this.loading = true
    const filter = filters[this.selected]
    const path = '/inbox?limit=50' + (filter === 'all' ? '' : '&status=' + filter)
    let cursor = more ? this.next : ''
    let loaded: Obj[] = more ? this.items : []
    const count = more ? 1 : this.pages
    try {
      for (let i = 0; i < count; i++) {
        const response = await api.get(path + (cursor ? '&cursor=' + encodeURIComponent(cursor) : ''))
        if (serial !== this.generation) return
        loaded = inboxPage(loaded, rows(response))
        cursor = str(response, 'nextCursor')
        if (!cursor) break
      }
      this.next = cursor
      this.items = loaded.filter((item: Obj) => matchesInbox(item, filter))
      if (more) this.pages++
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
    this.next = ''
    this.pages = 1
    this.refresh()
  }

  private date(date: Date): string {
    return new Intl.DateTimeFormat('zh-CN', { timeZone: this.timezone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(date)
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
    const time = eventTime(str(item, 'capturedAt') || str(item, 'createdAt'), this.timezone, true)
    const source = str(item, 'siteName') || captureSource(str(item, 'source'))
    return source + (time ? ' · ' + time : '')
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
        if (this.selectedId === id) this.go('inbox', '')
      } else if (action === 'convert') {
        const result = await api.post(path + '/convert', {})
        const task = obj(result, 'task')
        this.converted = str(task, 'id')
        this.similar = rows(result, 'similarOpenTasks')
        if (!this.similar.length) this.similar = rows(task, 'similarOpenTasks')
        this.scroller.scrollToIndex(0, false, ScrollAlign.START)
      } else if (action === 'export') {
        await api.post(path + '/export-inwit', {})
        notice(this.getUIContext(), '已转存至 Inwit')
      } else if (action === 'share') {
        await shareOriginal(this.getUIContext().getHostContext() as common.UIAbilityContext,
          str(item, 'title'), str(item, 'originalUrl'))
      } else if (action === 'copy') {
        const link = webUrl(str(item, 'originalUrl'))
        if (!link) return
        await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link))
        notice(this.getUIContext(), '已复制原文链接')
      } else if (action === 'read') {
        await api.patch(path, { readAt: str(item, 'readAt') ? null : new Date().toISOString() })
      } else {
        await api.patch(path, { status: str(item, 'status') === action ? 'unread' : action })
      }
    } catch (err) {
      notice(this.getUIContext(), (err as Error).message)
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

  // The folder tracks status. The individual unread dot also considers readAt.
  private folderCount(): string {
    return this.selected ? names[this.selected] + ' ' + this.items.length :
      '未读 ' + this.items.filter((item: Obj) => matchesInbox(item, 'unread')).length
  }

  @Builder
  private story(item: Obj, index: number) {
    Column({ space: VSpace.xs }) {
      if (index > 0 && this.bucket(this.items[index - 1]) !== this.bucket(item)) {
        VSectionHeader({ title: this.bucket(item) }).margin({ top: VSpace.md, bottom: VSpace.xs })
      }
      Column({ space: VSpace.sm }) {
        Row({ space: VSpace.sm }) {
          Stack() {
            Text(this.tileChar(item)).fontSize(VType.caption).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.onAccent'))
          }.width(24).height(24).borderRadius(VRadius.small)
            .backgroundColor(this.sourceTileColor(str(item, 'source')))
          Text(str(item, 'title')).fontSize(VType.body).lineHeight('22fp')
            .fontWeight(this.isItemUnread(item) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.isItemUnread(item) ? $r('app.color.ink') : $r('app.color.muted'))
            .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.isItemUnread(item)) {
            Circle().width(8).height(8).fill($r('app.color.accent')).margin({ top: 6 })
          }
        }.width('100%').alignItems(VerticalAlign.Top)

        if (str(item, 'excerpt') && str(item, 'excerpt').trim() !== str(item, 'title').trim()) {
          Text(str(item, 'excerpt')).fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Row({ space: VSpace.sm }) {
          Text(this.meta(item)).fontSize(VType.caption).fontColor($r('app.color.subtle')).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (str(item, 'status') === 'later') {
            SymbolGlyph($r('sys.symbol.star_fill')).fontSize(14).fontColor([$r('app.color.amber')])
          }
          if (str(item, 'status') === 'converted') {
            Text('已转任务').fontSize(VType.micro).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
              .padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 }).borderRadius(VRadius.pill)
          } else if (str(item, 'inwitDocumentId')) {
            Text('已转存').fontSize(VType.micro).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.blue')).backgroundColor($r('app.color.blueSoft'))
              .padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 }).borderRadius(VRadius.pill)
          }
          Button('···', { type: ButtonType.Normal }).fontColor($r('app.color.subtle')).fontSize(VType.body)
            .height(VSize.denseHit).width(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
            .accessibilityText('整理 ' + str(item, 'title')).bindMenu(() => { this.actions(item) })
        }.width('100%').alignItems(VerticalAlign.Center)
      }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.md, bottom: VSpace.xs })
        .backgroundColor(this.selectedId === str(item, 'id') ? $r('app.color.selected') : $r('app.color.surface'))
        .borderRadius(VRadius.panel)
        .border({ width: this.selectedId === str(item, 'id') ? 1 : 0.5,
          color: this.selectedId === str(item, 'id') ? $r('app.color.accent') : $r('app.color.line') })
        .shadow(VShadow.card)
        .accessibilityGroup(true).accessibilityDescription('轻点阅读，长按可分享或整理')
        .accessibilitySelected(this.selectedId === str(item, 'id'))
        .onClick(() => this.go('article', str(item, 'id')))
        .bindContextMenu(() => { this.actions(item) }, ResponseType.LongPress)
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: VSpace.sm })
  }

  private gutter(): number {
    return this.paneWidth < 330 ? VSpace.sm : VSpace.lg
  }

  build() {
    Column({ space: VSpace.xs }) {
      Column() {
        VSegment({ labels: names, selected: this.selected, select: (index: number) => this.select(index) })
      }.width('100%').padding({ left: this.gutter(), right: this.gutter() })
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
          ForEach(this.items, (item: Obj, index: number) => {
            ListItem() {
              this.story(item, index)
            }.padding({ left: this.gutter(), right: this.gutter() })
          }, (item: Obj, index: number) => str(item, 'id') + str(item, 'updatedAt') + index.toString())
          ListItem() {
            Column({ space: VSpace.xs }) {
              if (this.loading) {
                LoadingProgress().color($r('app.color.accent')).width(32).height(32)
              } else if (this.next) {
                VAction({ label: '加载更多', mode: 'secondary', tap: () => this.load(true) })
              } else if (!this.error && this.items.length === 0) {
                SymbolGlyph($r('sys.symbol.bookmark')).fontSize(26).fontColor([$r('app.color.subtle')])
                Text(this.selected === 0 ? '采集链接或记下一个想法，留待稍后阅读。' : '这里还没有内容')
                  .fontSize(VType.label).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
              }
            }.width('100%').padding({ top: VSpace.lg, left: VSpace.lg, right: VSpace.lg, bottom: this.paneWidth < 600 ? VSpace.lg : VSpace.xl })
          }
        }.width('100%').height('100%').edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').onRefreshing(() => this.refresh())
    }.width('100%').height('100%').padding({ top: VSpace.xs })
  }
}

@Component
export struct Capture {
  @Prop paneWidth: number = 360
  go: (route: string, id: string) => void = () => {}
  @State private showPreview: boolean = false
  @Prop initial: string
  back: () => void = () => {}
  @State private link: string = ''
  @State private title: string = ''
  @State private notes: string = ''
  @State private preview: Obj = {}
  @State private busy: boolean = false
  @State private error: string = ''
  private saved: boolean = false

  aboutToAppear(): void {
    this.link = webUrl(this.initial)
    if (!this.link) this.notes = this.initial
    guard.set('capture', this.initial, () => this.canLeave())
  }

  aboutToDisappear(): void {
    guard.clear('capture', this.initial)
  }

  private async canLeave(): Promise<boolean> {
    if (this.saved) return true
    if (this.busy) return false
    if (!this.title.trim() && !this.link.trim() && !this.notes.trim()) return true
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '放弃这次采集？', message: '离开后，未保存的输入会被清除。',
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃', color: $r('app.color.danger') }]
      })
      return result.index === 1
    } catch {
      return false
    }
  }

  private changeLink(value: string): void {
    if (this.title === str(this.preview, 'title')) this.title = ''
    this.link = value
    this.preview = {}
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
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      const url = webUrl(this.link)
      if (!url) throw new Error('请输入 HTTP 或 HTTPS 链接')
      this.preview = await api.post('/inbox/extract', { url: url })
      if (!this.title.trim()) this.title = str(this.preview, 'title')
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private async save(): Promise<void> {
    if (this.busy || this.saved) return
    this.busy = true
    this.error = ''
    try {
      const input = captureInput(this.title, this.link, this.notes, this.preview)
      const item = await api.post('/inbox', input)
      this.saved = true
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
        VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', disabled: this.busy, tap: () => this.back() })
        Text('新建收集').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ label: this.busy ? '处理中…' : '存入', mode: 'primary',
          disabled: this.busy || this.saved, tap: () => this.save() })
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
              VAction({ mode: 'secondary', label: '提取正文', disabled: this.busy || !this.link.trim() || this.notes.trim() !== '',
                tap: () => this.extract() })
            }.width('100%')
            if (str(this.preview, 'title')) {
              Row({ space: VSpace.sm }) {
                Text(str(this.preview, 'siteName', '网页预览')).layoutWeight(1)
                  .fontColor($r('app.color.deep')).fontSize(VType.control).fontWeight(FontWeight.Medium)
                VAction({ label: '移除提取内容', mode: 'plain', disabled: this.busy, tap: () => { this.preview = {} } })
              }.width('100%')
              Divider().color($r('app.color.line'))
              Text(str(this.preview, 'excerpt', str(this.preview, 'extractedText', '已提取链接信息')))
                .fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('25fp').maxLines(10)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            } else {
              Row({ space: VSpace.sm }) {
                Column() {
                  VSegment({ labels: ['正文', '预览'], selected: this.showPreview ? 1 : 0,
                    select: (index: number) => {
                      // Clear focus before the TextArea disappears to avoid reopening the keyboard.
                      if (index === 1) this.getUIContext().getFocusController().clearFocus()
                      this.showPreview = index === 1
                    } })
                }.width(142)
                Blank()
                Text('Markdown').fontSize(VType.caption).fontColor($r('app.color.subtle'))
              }.width('100%')
              Divider().color($r('app.color.line'))
              if (this.showPreview) {
                if (this.notes.trim()) {
                  Markdown({ body: this.notes, follow: (url: string) => this.follow(url),
                    reference: (line: ReportLine) => this.go(line.kind === 'task' ? 'task' : 'article', line.id) })
                } else {
                  Text('还没有正文').fontColor($r('app.color.subtle')).fontSize(VType.body)
                }
              } else {
                TextArea({ text: this.notes, placeholder: '写下想法，或留空提取正文。' })
                  .fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('26fp')
                  .backgroundColor(Color.Transparent).padding({ top: VSpace.xs, bottom: VSpace.sm, left: 0, right: 0 })
                  .placeholderColor($r('app.color.subtle')).height(this.paneWidth >= 540 ? 310 : 230)
                  .enabled(!this.busy).onChange((v: string) => { this.notes = v })
              }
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
