import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction, VIconButton } from '../../design/Controls'
import { LengthMetrics } from '@kit.ArkUI'
import { common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../../core/Api'
import { Obj, obj, rows, str } from '../../core/Json'
import { HoverState, emptyHover } from '../../core/NativeBridge'
import { readerSpeech } from '../../core/ReaderSpeech'
import { articleOpenPatch, captureSource, renewArticleAssets, webUrl } from './Model'
import { notice, Issue, RelatedTasks, shareOriginal } from './Controls'
import { Block, ReaderSource, ReadingBlock } from './Reader'

@Component
export struct Article {
  @Prop paneWidth: number = 360
  @Prop @Watch('onItemChange') itemId: string
  @Prop @Watch('refresh') revision: number
  @StorageProp('vital.hover') private hover: HoverState = emptyHover()
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State private item: Obj = {}
  @State private fontPx: number = 16
  @State private tags: Obj[] = []
  @State private threads: Obj[] = []
  @State private similar: Obj[] = []
  @State private newTag: string = ''
  @State private expanded: boolean = false
  @State private busy: boolean = false
  @State private exporting: boolean = false
  @State private errandBusy: boolean = false
  @State private errandQueued: boolean = false
  @State private speaking: boolean = false
  @State private speechBusy: boolean = false
  private labelSequence: number = 0
  private errandSequence: number = 0
  @State private error: string = ''
  private scroller: Scroller = new Scroller()
  private readerLoaded: number = 0
  private reader: ReaderSource = new ReaderSource()
  private sequence: number = 0
  private pref?: preferences.Preferences

  aboutToAppear(): void {
    try {
      this.pref = preferences.getPreferencesSync(this.contextOfPage(), { name: 'article' })
      const size = this.pref.getSync('readerSize', 16) as number
      this.fontPx = Math.max(14, Math.min(18, Math.floor(size / 2) * 2))
    } catch {
      this.fontPx = 16
    }
    this.speaking = readerSpeech.isPlaying(this.itemId)
    this.refresh()
  }

  aboutToDisappear(): void {
    this.sequence++
    this.labelSequence++
    this.errandSequence++
    this.speaking = readerSpeech.isPlaying(this.itemId)
    this.speechBusy = false
  }

  private onItemChange(): void {
    this.sequence++
    this.labelSequence++
    this.errandSequence++
    this.item = {}
    this.tags = []
    this.threads = []
    this.similar = []
    this.newTag = ''
    this.expanded = false
    this.busy = false
    this.exporting = false
    this.errandBusy = false
    this.errandQueued = false
    this.speaking = readerSpeech.isPlaying(this.itemId)
    this.speechBusy = false
    this.error = ''
    this.readerLoaded = 0
    this.reader.update({})
    this.refresh()
  }

  private contextOfPage(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext
  }

  private path(): string {
    return '/inbox/' + encodeURIComponent(this.itemId)
  }

  private toast(message: string): void {
    notice(this.getUIContext(), message)
  }

  private collectInlineText(nodes: Obj[], depth: number): string {
    if (depth > 32) return ''
    let text = ''
    for (const node of nodes) {
      const kind = str(node, 'type')
      if (kind === 'text') {
        text += str(node, 'text')
      } else if (kind === 'hardBreak') {
        text += '\n'
      } else {
        const children = rows(node, 'content')
        if (children.length > 0) text += this.collectInlineText(children, depth + 1)
      }
    }
    return text
  }

  private collectContentParagraphs(nodes: Obj[], out: string[], depth: number): void {
    if (depth > 32) return
    for (const node of nodes) {
      const kind = str(node, 'type')
      const children = rows(node, 'content')
      if (kind === 'paragraph' || kind === 'heading' || kind === 'codeBlock') {
        const line = this.collectInlineText(children, depth + 1).trim()
        if (line) out.push(line)
      } else if (children.length > 0) {
        this.collectContentParagraphs(children, out, depth + 1)
      }
    }
  }

  private articleSpeechText(): string {
    const extracted = str(this.item, 'extractedText').replace(/\r\n?/g, '\n').replace(/\n{3,}/g, '\n\n').trim()
    if (extracted) return extracted
    const paragraphs: string[] = []
    this.collectContentParagraphs(rows(obj(this.item, 'contentJson'), 'content'), paragraphs, 0)
    if (paragraphs.length > 0) return paragraphs.join('\n\n')
    const summary = str(this.item, 'summary').trim()
    if (summary) return summary
    return str(this.item, 'excerpt').trim()
  }

  private async toggleSpeech(): Promise<void> {
    if (this.speechBusy) return
    this.speechBusy = true
    const targetId = this.itemId
    try {
      if (this.speaking || readerSpeech.isPlaying(targetId)) {
        await readerSpeech.stop()
        if (targetId === this.itemId) this.speaking = false
        return
      }
      const plainText = this.articleSpeechText()
      if (!plainText) {
        this.toast('这篇文章暂无可朗读的正文')
        return
      }
      const title = str(this.item, 'title') || '未命名文章'
      const author = str(this.item, 'byline') || str(this.item, 'siteName') || captureSource(str(this.item, 'source'))
      const started = await readerSpeech.speak(
        this.getUIContext().getHostContext() as common.UIAbilityContext,
        targetId,
        title,
        author,
        plainText
      )
      if (targetId === this.itemId) {
        this.speaking = started || readerSpeech.isPlaying(targetId)
        if (!this.speaking) this.toast('当前设备暂不支持语音朗读')
      }
    } catch {
      if (targetId === this.itemId) {
        this.speaking = readerSpeech.isPlaying(targetId)
        this.toast('朗读启动失败，请稍后再试')
      }
    } finally {
      this.speechBusy = false
    }
  }

  private async changeSize(): Promise<void> {
    this.fontPx = this.fontPx >= 18 ? 14 : this.fontPx + 2
    try {
      this.pref?.putSync('readerSize', this.fontPx)
      await this.pref?.flush()
    } catch {
      this.toast('本次字号已调整，未能保存偏好')
    }
  }

  private async follow(url: string): Promise<void> {
    if (!webUrl(url)) return
    try {
      await this.contextOfPage().openLink(webUrl(url))
    } catch {
      this.toast('无法打开该链接')
    }
  }

  private async openAttachment(url: string, id: string): Promise<void> {
    if (!id || (url && !renewArticleAssets(this.readerLoaded))) {
      await this.follow(url)
      return
    }
    const seq = this.sequence
    try {
      const result = await api.get('/uploads/' + encodeURIComponent(id) + '/url')
      if (seq !== this.sequence) return
      const signed = webUrl(str(result, 'url'))
      if (!signed) throw new Error('附件暂不可用')
      await this.follow(signed)
    } catch {
      if (seq === this.sequence) this.toast('附件暂不可用，请稍后再试')
    }
  }

  private async linkAction(share: boolean): Promise<void> {
    const link = webUrl(str(this.item, 'originalUrl'))
    if (!link) return
    try {
      if (share) {
        await shareOriginal(this.contextOfPage(), str(this.item, 'title'), link)
      } else {
        await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link))
        this.toast('已复制原文链接')
      }
    } catch {
      this.toast(share ? '无法分享此链接' : '复制失败')
    }
  }

  private async refresh(): Promise<void> {
    if (this.busy) return
    const serial = ++this.sequence
    try {
      const next = await api.get(this.path())
      if (serial !== this.sequence) return
      this.error = ''
      const markRead = articleOpenPatch(!str(this.item, 'id'), next, new Date().toISOString())
      if (str(next, 'updatedAt') !== str(this.item, 'updatedAt') || !str(this.item, 'id') ||
        (rows(next, 'assets').length > 0 && renewArticleAssets(this.readerLoaded))) {
        this.reader.update(next)
        this.readerLoaded = Date.now()
        this.item = next
        if (this.tagIds().length || str(next, 'outcomeId')) this.loadLabels()
      }
      if (markRead) this.markReadSilently(markRead, serial)
      this.speaking = readerSpeech.isPlaying(this.itemId)
    } catch (err) {
      if (serial === this.sequence) this.error = (err as Error).message
    }
  }

  private async markReadSilently(patch: Obj, serial: number): Promise<void> {
    const targetId = this.itemId
    try {
      const updated = await api.patch(this.path(), patch)
      if (serial === this.sequence && targetId === this.itemId && !this.busy) {
        this.item = updated
      }
    } catch {
      // Background read-mark failure must not block reading or swallow user actions.
    }
  }

  private async requestErrand(): Promise<void> {
    if (this.errandBusy) return
    const serial = ++this.errandSequence
    this.errandBusy = true
    try {
      await api.post(this.path() + '/errand', {})
      if (serial === this.errandSequence) {
        this.errandQueued = true
        this.toast('已请助手阅读')
      }
    } catch (err) {
      if (serial === this.errandSequence) this.toast((err as Error).message)
    } finally {
      if (serial === this.errandSequence) this.errandBusy = false
    }
  }

  private toggleMore(): void {
    this.expanded = !this.expanded
    if (!this.expanded) return
    this.scroller.scrollToIndex(0, false, ScrollAlign.START)
    this.loadLabels()
  }

  private async loadLabels(): Promise<void> {
    const serial = ++this.labelSequence
    try {
      const data = await Promise.all([api.get('/tags'), api.get('/outcomes?status=open')])
      if (serial !== this.labelSequence) return
      this.tags = rows(data[0])
      this.threads = rows(data[1])
    } catch (err) {
      if (this.expanded && serial === this.labelSequence) this.toast((err as Error).message)
    }
  }

  private threadName(): string {
    const thread = this.threads.find((entry: Obj) => str(entry, 'id') === str(this.item, 'outcomeId'))
    return thread ? str(thread, 'name') : '打开线程'
  }

  private tagIds(): string[] {
    const ids = this.item['tagIds']
    return Array.isArray(ids) ? (ids as string[]) : []
  }

  private async updateTag(id: string): Promise<void> {
    if (this.busy) return
    const name = this.newTag.trim()
    const creating = !id
    if (creating && !name) return
    const ids = this.tagIds().slice()
    if (creating) {
      this.busy = true
      try {
        const old = this.tags.find((tag: Obj) => str(tag, 'name').toLowerCase() === name.toLowerCase())
        const tag = old || await api.post('/tags', { name: name })
        if (!old) this.tags = this.tags.concat([tag])
        id = str(tag, 'id')
        this.newTag = ''
        if (ids.includes(id)) return
      } catch (err) {
        this.toast((err as Error).message)
        return
      } finally {
        this.busy = false
      }
    }
    if (!ids.includes(id)) ids.push(id)
    else ids.splice(ids.indexOf(id), 1)
    await this.change('patch', { tagIds: ids })
  }

  private async remove(): Promise<void> {
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: '从收集箱删除？', message: str(this.item, 'title'),
        buttons: [{ text: '取消', color: $r('app.color.muted') }, { text: '删除', color: $r('app.color.danger') }]
      })
      if (answer.index === 1) await this.change('delete')
    } catch {
      // Dismissing the prompt leaves the article untouched.
    }
  }

  private async change(mode: string, data: Obj = {}): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.sequence++
    this.exporting = mode === 'export-inwit'
    try {
      if (mode === 'delete') {
        await api.del(this.path())
        this.back()
      } else if (mode === 'patch') {
        this.item = await api.patch(this.path(), data)
      } else {
        const result = await api.post(this.path() + '/' + mode, {})
        this.item = obj(result, 'inbox')
        if (mode === 'convert') {
          this.similar = rows(result, 'similarOpenTasks')
          if (!this.similar.length) this.similar = rows(obj(result, 'task'), 'similarOpenTasks')
          if (this.similar.length) this.scroller.scrollToIndex(0, false, ScrollAlign.START)
          this.toast('已转为待办')
        } else this.toast('已转存至 Inwit')
      }
    } catch (err) {
      this.toast((err as Error).message)
    } finally {
      this.busy = false
      this.exporting = false
    }
  }

  @Builder
  private organize() {
    Column({ space: VSpace.md }) {
      if (webUrl(str(this.item, 'originalUrl'))) {
        Text('原文 ↗  ' + str(this.item, 'originalUrl')).fontSize(VType.control).fontColor($r('app.color.deep'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ minHeight: VSize.hit })
          .onClick(() => this.follow(str(this.item, 'originalUrl')))
        Divider().color($r('app.color.line'))
      }
      Text('标签').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(VSpace.xs) } }) {
        ForEach(this.tags, (tag: Obj) => {
          VAction({ label: '#' + str(tag, 'name'), mode: 'choice', active: this.tagIds().includes(str(tag, 'id')),
            tap: () => this.updateTag(str(tag, 'id')) })
        }, (tag: Obj) => str(tag, 'id'))
      }
      Row({ space: VSpace.sm }) {
        TextInput({ text: this.newTag, placeholder: '新标签' }).layoutWeight(1).fontSize(VType.body).height(VSize.field).borderRadius(VRadius.field)
          .placeholderColor($r('app.color.subtle')).backgroundColor($r('app.color.field')).fontColor($r('app.color.ink'))
          .onChange((v: string) => { this.newTag = v }).onSubmit(() => this.updateTag(''))
        VAction({ label: '添加', mode: 'plain', disabled: !this.newTag.trim(), tap: () => this.updateTag('') })
      }.width('100%')
      Text('所属线程').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(VSpace.xs) } }) {
        VAction({ label: '未关联', mode: 'choice', active: !str(this.item, 'outcomeId'), tap: () => this.change('patch', { outcomeId: null }) })
        ForEach(this.threads, (thread: Obj) => {
          VAction({ label: str(thread, 'name'), mode: 'choice', active: str(this.item, 'outcomeId') === str(thread, 'id'),
            tap: () => this.change('patch', { outcomeId: str(thread, 'id') }) })
        }, (thread: Obj) => str(thread, 'id'))
      }
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(VSpace.xs) } }) {
        if (webUrl(str(this.item, 'originalUrl'))) {
          VAction({ label: '复制链接', mode: 'plain', tap: () => this.linkAction(false) })
          VAction({ label: '分享', mode: 'plain', tap: () => this.linkAction(true) })
        }
        VAction({ mode: 'plain', label: str(this.item, 'readAt') ? '标为未读' : '标为已读',
          tap: () => this.change('patch', { readAt: str(this.item, 'readAt') ? null : new Date().toISOString() }) })
        VAction({ label: '删除', danger: true, tap: () => this.remove() })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md)
      .backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).enabled(!this.busy)
  }

  private sourceTileColor(): Resource {
    const source = str(this.item, 'source')
    if (source === 'extension') return $r('app.color.srcExtension')
    if (source === 'wechat') return $r('app.color.srcWechat')
    if (source === 'web') return $r('app.color.srcWeb')
    if (source === 'mobile') return $r('app.color.srcMobile')
    return $r('app.color.srcManual')
  }

  private tileChar(): string {
    const label = (str(this.item, 'siteName') || captureSource(str(this.item, 'source')) || '收').trim()
    return String.fromCodePoint(label.codePointAt(0) ?? 0x6536).toUpperCase()
  }

  @Builder
  private header() {
    Column({ space: VSpace.sm }) {
      Text(str(this.item, 'title')).fontSize(this.paneWidth < 380 ? VType.title : VType.hero)
        .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        .lineHeight(this.paneWidth < 380 ? '30fp' : '34fp').copyOption(CopyOptions.LocalDevice)
      Row({ space: VSpace.sm }) {
        Stack() {
          Text(this.tileChar()).fontSize(VType.micro).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.onAccent'))
        }.width(20).height(20).borderRadius(5).backgroundColor(this.sourceTileColor())
        Text([str(this.item, 'siteName') || captureSource(str(this.item, 'source')), str(this.item, 'byline'),
          (str(this.item, 'capturedAt') || str(this.item, 'createdAt')).slice(0, 10)]
          .filter((v: string) => v.length > 0).join(' · ')).fontSize(VType.control).lineHeight('20fp')
          .fontColor($r('app.color.subtle')).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').alignItems(VerticalAlign.Center)
      if (this.expanded) {
        this.organize()
      } else {
        Scroll() {
          Row({ space: VSpace.xs }) {
            if (webUrl(str(this.item, 'originalUrl'))) {
              VAction({ label: '查看原文 ↗', mode: 'soft', tap: () => this.follow(str(this.item, 'originalUrl')) })
            }
            VAction({ label: this.errandBusy ? '请求中…' : this.errandQueued ? '再次请助手阅读' : '请 AI 助手阅读',
              mode: 'choice', active: !this.errandBusy,
              disabled: this.errandBusy, tap: () => this.requestErrand() })
            if (str(this.item, 'outcomeId')) {
              VAction({ label: this.threadName(), mode: 'soft', tap: () => this.go('thread', str(this.item, 'outcomeId')) })
            }
            ForEach(this.tags.filter((tag: Obj) => this.tagIds().includes(str(tag, 'id'))), (tag: Obj) => {
              VAction({ label: '#' + str(tag, 'name'), mode: 'choice', active: true, disabled: this.busy,
                tap: () => this.updateTag(str(tag, 'id')) })
            }, (tag: Obj) => str(tag, 'id') + str(tag, 'name'))
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
          .edgeEffect(VScroll.edge, VScroll.nested)
      }
      if (this.similar.length) {
        RelatedTasks({ rows: this.similar, close: () => { this.similar = [] },
          choose: (id: string) => this.go('task', id) })
      }
      Divider().color($r('app.color.line')).strokeWidth(0.5)
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: VSpace.md, bottom: VSpace.sm })
  }

  private gutter(): number {
    return this.paneWidth < 340 ? VSpace.md : VSpace.xl
  }

  @Builder
  private tools() {
    Column() {
      Row({ space: 2 }) {
        VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
        Scroll() {
          Row({ space: 2 }) {
            VAction({ label: 'Aa ' + this.fontPx.toString(), mode: 'soft', tap: () => this.changeSize() })
            VAction({
              label: this.speechBusy ? '准备中…' : this.speaking ? '停止朗读' : '听文章',
              mode: 'choice',
              active: this.speaking,
              disabled: this.speechBusy,
              tap: () => this.toggleSpeech()
            })
            if (str(this.item, 'status') !== 'converted') {
              VAction({ label: str(this.item, 'status') === 'later' ? '已收藏' : '收藏', mode: 'choice',
                active: str(this.item, 'status') === 'later', disabled: this.busy,
                tap: () => this.change('patch', { status: str(this.item, 'status') === 'later' ? 'unread' : 'later' }) })
              VAction({ label: str(this.item, 'status') === 'archived' ? '已归档' : '归档',
                mode: 'choice', active: str(this.item, 'status') === 'archived', disabled: this.busy,
                tap: () => this.change('patch', { status: str(this.item, 'status') === 'archived' ? 'unread' : 'archived' }) })
            }
            VAction({ label: this.expanded ? '收起' : '整理', mode: 'choice', active: this.expanded, tap: () => this.toggleMore() })
          }
        }.layoutWeight(1).scrollable(ScrollDirection.Horizontal).align(Alignment.End).scrollBar(BarState.Off)
          .edgeEffect(VScroll.edge, VScroll.nested)
      }.width('100%').constraintSize({ minHeight: VSize.nav }).padding({ right: VSpace.sm })
      Divider().color($r('app.color.line')).strokeWidth(0.5)
    }.width('100%').backgroundColor($r('app.color.surface'))
  }

  @Builder
  private hoverLayout() {
    Column() {
      Column() {
        List({ scroller: this.scroller }) {
          LazyForEach(this.reader, (block: Block) => {
            ListItem() {
              ReadingBlock({ block: block, fontPx: this.fontPx, follow: (url: string) => this.follow(url),
                openFile: (url: string, id: string) => this.openAttachment(url, id) })
            }.padding({ left: this.gutter(), right: this.gutter() })
          }, (_block: Block, index: number) => this.reader.key(index))
          ListItem() {
            Row().width('100%').height(VSpace.lg)
          }
        }.layoutWeight(1).width('100%').padding({ top: VSpace.sm }).edgeEffect(VScroll.edge, VScroll.page)
      }.width('100%').height(this.hover.topHeight > 0 ? this.hover.topHeight : '50%')
        .backgroundColor($r('app.color.surface'))

      Row().width('100%').height(Math.max(0, this.hover.creaseHeight)).backgroundColor($r('app.color.canvas'))

      Column() {
        Divider().color($r('app.color.line')).strokeWidth(0.5)
        Scroll() {
          Column({ space: VSpace.sm }) {
            Row({ space: VSpace.xs }) {
              VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
              Text('悬停阅读').fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
                .padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 })
                .backgroundColor($r('app.color.accentSoft')).borderRadius(VRadius.pill)
              Blank()
              VAction({ label: 'Aa ' + this.fontPx.toString(), mode: 'soft', tap: () => this.changeSize() })
            }.width('100%').alignItems(VerticalAlign.Center)
            Text(str(this.item, 'title')).fontSize(VType.section).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: VSpace.sm }) {
              Stack() {
                Text(this.tileChar()).fontSize(VType.micro).fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.onAccent'))
              }.width(18).height(18).borderRadius(4).backgroundColor(this.sourceTileColor())
              Text([str(this.item, 'siteName') || captureSource(str(this.item, 'source')), str(this.item, 'byline'),
                (str(this.item, 'capturedAt') || str(this.item, 'createdAt')).slice(0, 10)]
                .filter((v: string) => v.length > 0).join(' · ')).fontSize(VType.caption)
                .fontColor($r('app.color.subtle')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').alignItems(VerticalAlign.Center)
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(VSpace.xs) } }) {
              VAction({
                label: this.speechBusy ? '准备中…' : this.speaking ? '停止朗读' : '听文章',
                mode: 'choice',
                active: this.speaking,
                disabled: this.speechBusy,
                tap: () => this.toggleSpeech()
              })
              if (str(this.item, 'status') !== 'converted') {
                VAction({ label: str(this.item, 'status') === 'later' ? '已收藏' : '收藏', mode: 'choice',
                  active: str(this.item, 'status') === 'later', disabled: this.busy,
                  tap: () => this.change('patch', { status: str(this.item, 'status') === 'later' ? 'unread' : 'later' }) })
                VAction({ label: str(this.item, 'status') === 'archived' ? '已归档' : '归档',
                  mode: 'choice', active: str(this.item, 'status') === 'archived', disabled: this.busy,
                  tap: () => this.change('patch', { status: str(this.item, 'status') === 'archived' ? 'unread' : 'archived' }) })
              }
              if (str(this.item, 'convertedTaskId')) {
                VAction({ label: '查看待办', mode: 'secondary', tap: () => this.go('task', str(this.item, 'convertedTaskId')) })
              } else if (str(this.item, 'status') !== 'converted') {
                VAction({ label: '转为待办', mode: 'primary', disabled: this.busy, tap: () => this.change('convert') })
              }
              VAction({ label: this.exporting ? '转存中…' : str(this.item, 'inwitDocumentId') ? '已转存 Inwit' : '转存 Inwit',
                mode: 'secondary', disabled: this.busy || !!str(this.item, 'inwitDocumentId'),
                tap: () => this.change('export-inwit') })
              if (webUrl(str(this.item, 'originalUrl'))) {
                VAction({ label: '查看原文 ↗', mode: 'soft', tap: () => this.follow(str(this.item, 'originalUrl')) })
              }
            }.width('100%')
          }.width('100%').alignItems(HorizontalAlign.Start)
            .padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.md })
        }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').backgroundColor($r('app.color.secondarySurface'))
    }.width('100%').layoutWeight(1)
  }

  @Builder
  private footer() {
    Row({ space: VSpace.sm }) {
      VAction({ label: this.exporting ? '转存中…' : str(this.item, 'inwitDocumentId') ? '已转存 Inwit' : '转存 Inwit',
        mode: 'secondary', disabled: this.busy || !!str(this.item, 'inwitDocumentId'), tap: () => this.change('export-inwit') })
      Blank()
      if (str(this.item, 'convertedTaskId')) {
        VAction({ label: '查看待办', mode: 'secondary', tap: () => this.go('task', str(this.item, 'convertedTaskId')) })
      } else if (str(this.item, 'status') !== 'converted') {
        VAction({ label: '转为待办', mode: 'primary', disabled: this.busy, tap: () => this.change('convert') })
      }
    }.width('100%').padding({ top: VSpace.xs, bottom: VSpace.sm, left: this.gutter(), right: this.gutter() })
      .backgroundColor($r('app.color.surface'))
  }

  build() {
    Column() {
      if (this.error) {
        Issue({ message: this.error, retry: () => this.refresh() })
      }
      if (str(this.item, 'id')) {
        if (this.hover.active) {
          this.hoverLayout()
        } else {
          this.tools()
          List({ scroller: this.scroller }) {
            ListItem() {
              this.header()
            }.padding({ left: this.gutter(), right: this.gutter() })
            LazyForEach(this.reader, (block: Block) => {
              ListItem() {
                ReadingBlock({ block: block, fontPx: this.fontPx, follow: (url: string) => this.follow(url),
                  openFile: (url: string, id: string) => this.openAttachment(url, id) })
              }.padding({ left: this.gutter(), right: this.gutter() })
            }, (_block: Block, index: number) => this.reader.key(index))
            ListItem() {
              Row().width('100%').height(VSpace.xxl)
            }
          }.layoutWeight(1).width('100%').edgeEffect(VScroll.edge, VScroll.page)
          Divider().color($r('app.color.line'))
          this.footer()
        }
      } else if (!this.error) {
        Row() {
          VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
          Text('阅读').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        }.width('100%').constraintSize({ minHeight: VSize.nav })
        Divider().color($r('app.color.line')).strokeWidth(0.5)
        Column() {
          LoadingProgress().width(30).height(30).color($r('app.color.accent'))
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center)
      }
    }.width('100%').height('100%').constraintSize({ maxWidth: 712 })
  }
}
