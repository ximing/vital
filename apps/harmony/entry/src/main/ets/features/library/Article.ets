import { LengthMetrics } from '@kit.ArkUI'
import { common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../../core/Api'
import { Obj, obj, rows, str } from '../../core/Json'
import { articleOpenPatch, captureSource, renewArticleAssets, webUrl } from './Model'
import { notice, Chip, Issue, RelatedTasks, shareOriginal } from './Controls'
import { Block, ReaderSource, ReadingBlock } from './Reader'

@Component
export struct Article {
  @Prop itemId: string
  @Prop @Watch('refresh') revision: number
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
  @State private errandQueued: boolean = false
  private labelSequence: number = 0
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
    this.refresh()
  }

  aboutToDisappear(): void {
    this.sequence++
    this.labelSequence++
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
      if (markRead) await this.change('patch', markRead)
    } catch (err) {
      if (serial === this.sequence) this.error = (err as Error).message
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
      } else if (mode === 'errand') {
        await api.post(this.path() + '/errand', {})
        this.errandQueued = true
        this.toast('已请助手阅读')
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
    Column({ space: 10 }) {
      Text('标签').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.tags, (tag: Obj) => {
          Chip({ label: '#' + str(tag, 'name'), active: this.tagIds().includes(str(tag, 'id')),
            action: () => this.updateTag(str(tag, 'id')) })
        }, (tag: Obj) => str(tag, 'id'))
      }
      Row({ space: 8 }) {
        TextInput({ text: this.newTag, placeholder: '新标签' }).layoutWeight(1).fontSize(15)
          .backgroundColor($r('app.color.surface')).fontColor($r('app.color.ink'))
          .onChange((v: string) => { this.newTag = v }).onSubmit(() => this.updateTag(''))
        Chip({ label: '添加', disabled: !this.newTag.trim(), action: () => this.updateTag('') })
      }.width('100%')
      if (str(this.item, 'status') === 'converted') {
        Text('这篇收集已转为待办，请在待办中关联线程。').fontSize(14).fontColor($r('app.color.muted'))
      } else {
        Text('所属线程').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          Chip({ label: '未关联', active: !str(this.item, 'outcomeId'), action: () => this.change('patch', { outcomeId: null }) })
          ForEach(this.threads, (thread: Obj) => {
            Chip({ label: str(thread, 'name'), active: str(this.item, 'outcomeId') === str(thread, 'id'),
              action: () => this.change('patch', { outcomeId: str(thread, 'id') }) })
          }, (thread: Obj) => str(thread, 'id'))
        }
      }
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        if (webUrl(str(this.item, 'originalUrl'))) {
          Chip({ label: '复制链接', action: () => this.linkAction(false) })
          Chip({ label: '分享', action: () => this.linkAction(true) })
        }
        Chip({ label: str(this.item, 'readAt') ? '标为未读' : '标为已读',
          action: () => this.change('patch', { readAt: str(this.item, 'readAt') ? null : new Date().toISOString() }) })
        Chip({ label: '删除', danger: true, action: () => this.remove() })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(12).borderRadius(14)
    .backgroundColor($r('app.color.elevated')).enabled(!this.busy)
  }

  @Builder
  private header() {
    Column({ space: 12 }) {
      Text(str(this.item, 'title')).fontSize(25).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        .lineHeight(34).copyOption(CopyOptions.LocalDevice)
      Text([captureSource(str(this.item, 'source')), str(this.item, 'siteName'), str(this.item, 'byline'),
        (str(this.item, 'capturedAt') || str(this.item, 'createdAt')).slice(0, 10)]
        .filter((v: string) => v.length > 0).join(' · ')).fontSize(13).fontColor($r('app.color.muted'))
      if (webUrl(str(this.item, 'originalUrl'))) {
        Text('原文 ↗  ' + str(this.item, 'originalUrl')).fontColor($r('app.color.accent')).fontSize(14)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ minHeight: 44 })
          .onClick(() => this.follow(str(this.item, 'originalUrl')))
      }
      if (this.expanded) {
        this.organize()
      } else {
        Scroll() {
          Row({ space: 6 }) {
            Chip({ label: str(this.item, 'status') === 'converted' ? '管理标签' : '标签与线程', action: () => this.toggleMore() })
            Chip({ label: this.errandQueued ? '已请助手阅读' : '请助手阅读', disabled: this.busy || this.errandQueued,
              action: () => this.change('errand') })
            if (str(this.item, 'outcomeId')) {
              Chip({ label: this.threadName(), action: () => this.go('thread', str(this.item, 'outcomeId')) })
            }
            ForEach(this.tags.filter((tag: Obj) => this.tagIds().includes(str(tag, 'id'))), (tag: Obj) => {
              Chip({ label: '#' + str(tag, 'name'), active: true, disabled: this.busy,
                action: () => this.updateTag(str(tag, 'id')) })
            }, (tag: Obj) => str(tag, 'id') + str(tag, 'name'))
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Auto)
      }
      if (this.similar.length) {
        RelatedTasks({ rows: this.similar, close: () => { this.similar = [] },
          choose: (id: string) => this.go('task', id) })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 14, bottom: 12 })
  }

  build() {
    Column({ space: 6 }) {
      if (this.error) {
        Issue({ message: this.error, retry: () => this.refresh() })
      }
      if (str(this.item, 'id')) {
        Scroll() {
          Row({ space: 6 }) {
            Chip({ label: 'Aa ' + this.fontPx.toString(), action: () => this.changeSize() })
            if (str(this.item, 'status') !== 'converted') {
              Chip({ label: str(this.item, 'status') === 'later' ? '已收藏' : '收藏',
                active: str(this.item, 'status') === 'later', disabled: this.busy,
                action: () => this.change('patch', { status: str(this.item, 'status') === 'later' ? 'unread' : 'later' }) })
              Chip({ label: str(this.item, 'status') === 'archived' ? '取消归档' : '归档', disabled: this.busy,
                action: () => this.change('patch', { status: str(this.item, 'status') === 'archived' ? 'unread' : 'archived' }) })
            }
            Chip({ label: this.expanded ? '收起' : '更多', active: this.expanded, action: () => this.toggleMore() })
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
        List({ space: 6, scroller: this.scroller }) {
          ListItem() {
            this.header()
          }
          LazyForEach(this.reader, (block: Block) => {
            ListItem() {
              ReadingBlock({ block: block, fontPx: this.fontPx, follow: (url: string) => this.follow(url),
                openFile: (url: string, id: string) => this.openAttachment(url, id) })
            }
          }, (_block: Block, index: number) => this.reader.key(index))
        }.layoutWeight(1).width('100%')
        Row({ space: 8 }) {
          Chip({ label: this.exporting ? '转存中…' : str(this.item, 'inwitDocumentId') ? '已转存 Inwit' : '转存 Inwit',
            disabled: this.busy || !!str(this.item, 'inwitDocumentId'), action: () => this.change('export-inwit') })
          if (str(this.item, 'convertedTaskId')) {
            Chip({ label: '查看待办', active: true, action: () => this.go('task', str(this.item, 'convertedTaskId')) })
          } else if (str(this.item, 'status') !== 'converted') {
            Chip({ label: '转为待办', active: true, disabled: this.busy, action: () => this.change('convert') })
          }
        }.width('100%').justifyContent(FlexAlign.End)
      } else if (!this.error) {
        LoadingProgress().width(38).height(38).color($r('app.color.accent'))
      }
    }.width('100%').height('100%').padding({ left: 16, right: 16, top: 6, bottom: 10 }).backgroundColor($r('app.color.surface'))
  }
}
