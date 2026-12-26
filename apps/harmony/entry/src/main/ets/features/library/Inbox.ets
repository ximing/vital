import { common } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, str, rows, obj } from '../../core/Json'
import { eventTime, captureInput, captureSource, inboxPage, matchesInbox, ReportLine, webUrl } from './Model'
import { Markdown } from './Markdown'
import { notice, Chip, ChoiceStrip, Issue, markChecklist, RelatedTasks, shareOriginal } from './Controls'

const filters: string[] = ['all', 'unread', 'later', 'archived']
const names: string[] = ['全部', '未读', '收藏', '归档']

@Component
export struct Inbox {
  @Prop compact: boolean = false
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

  private meta(item: Obj): string {
    const time = eventTime(str(item, 'capturedAt') || str(item, 'createdAt'), this.timezone, true)
    const status = str(item, 'status')
    const marker = status === 'later' ? '★  ' : status === 'converted' ? '已转待办 · ' : ''
    const source = str(item, 'siteName') || captureSource(str(item, 'source'))
    return marker + (str(item, 'inwitDocumentId') ? '已转存 · ' : '') + source + (time ? ' · ' + time : '')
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

  @Builder
  private story(item: Obj, index: number) {
    Column({ space: 7 }) {
      if (index === 0 || this.bucket(this.items[index - 1]) !== this.bucket(item)) {
        Text(this.bucket(item)).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
          .margin({ top: 8, bottom: 2, left: 4 })
      }
      Column({ space: 7 }) {
        Row({ space: 7 }) {
          if (str(item, 'status') === 'unread' && !str(item, 'readAt')) {
            Circle().width(7).height(7).fill($r('app.color.accent'))
          }
          Text(this.meta(item)).fontSize(12).fontColor($r('app.color.muted')).layoutWeight(1).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%')
        Text(str(item, 'title')).fontSize(17).lineHeight(25).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (str(item, 'excerpt')) {
          Text(str(item, 'excerpt')).fontSize(14).lineHeight(21).fontColor($r('app.color.muted'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(20)
      .backgroundColor(this.selectedId === str(item, 'id') ? $r('app.color.accentSoft') : $r('app.color.surface'))
      .accessibilityGroup(true).accessibilityDescription('轻点阅读，长按可分享或整理')
      .onClick(() => this.go('article', str(item, 'id')))
      .bindContextMenu(() => { this.actions(item) }, ResponseType.LongPress)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text(this.selected ? names[this.selected] + ' ' + this.items.length :
          '未读 ' + this.items.filter((item: Obj) => str(item, 'status') === 'unread').length)
          .layoutWeight(1).fontSize(14).fontColor($r('app.color.muted'))
        Chip({ label: '刷新', disabled: this.loading, action: () => this.refresh() })
        Chip({ label: '＋ 采集', active: true, action: () => this.go('capture', '') })
      }.width('100%')
      ChoiceStrip({ labels: names, selected: this.selected, select: (index: number) => this.select(index) })
      if (this.error) {
        Issue({ message: this.error, retry: () => this.refresh() })
      }
      Refresh({ refreshing: $$this.refreshing }) {
        List({ space: 8, scroller: this.scroller }) {
          if (this.converted) {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 6 }) {
                  Text('已转为待办').fontSize(14).fontColor($r('app.color.ink')).layoutWeight(1)
                  Chip({ label: '查看', active: true, action: () => this.go('task', this.converted) })
                  Chip({ label: '关闭', action: () => { this.converted = ''; this.similar = [] } })
                }.width('100%')
                if (this.similar.length) {
                  RelatedTasks({ rows: this.similar, close: () => { this.similar = [] },
                    choose: (id: string) => this.go('task', id) })
                }
              }.width('100%')
            }
          }
          ForEach(this.items, (item: Obj, index: number) => {
            ListItem() {
              this.story(item, index)
            }
          }, (item: Obj, index: number) => str(item, 'id') + str(item, 'updatedAt') + index.toString())
          ListItem() {
            Column() {
              if (this.loading) {
                LoadingProgress().color($r('app.color.accent')).width(32).height(32)
              } else if (this.next) {
                Chip({ label: '加载更多', action: () => this.load(true) })
              } else if (!this.error && this.items.length === 0) {
                Text(this.selected === 0 ? '采集链接或记下一个想法，留待稍后阅读。' : '这里还没有内容')
                  .fontSize(15).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
              }
            }.width('100%').padding({ top: 16, left: 16, right: 16, bottom: this.compact ? 84 : 20 })
          }
        }.width('100%').height('100%')
      }.layoutWeight(1).width('100%').onRefreshing(() => this.refresh())
    }.width('100%').height('100%').padding({ left: 14, right: 14, top: 6 })
  }
}

@Component
export struct Capture {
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
    Scroll() {
      Column({ space: 14 }) {
        Text('链接').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        Row({ space: 8 }) {
          TextInput({ text: this.link, placeholder: '粘贴网址，可选' }).layoutWeight(1)
            .fontSize(15).backgroundColor($r('app.color.elevated')).fontColor($r('app.color.ink'))
            .enabled(!this.busy).maxLength(2048).onChange((v: string) => this.changeLink(v))
          Chip({ label: '提取正文', disabled: this.busy || !this.link.trim() || this.notes.trim() !== '', action: () => this.extract() })
        }.width('100%')
        TextInput({ text: this.title, placeholder: '填写标题' }).fontSize(18).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.elevated')).enabled(!this.busy).maxLength(500)
          .onChange((v: string) => { this.title = v })
        if (str(this.preview, 'title')) {
          Column({ space: 8 }) {
            Text(str(this.preview, 'siteName', '网页预览')).fontColor($r('app.color.deep')).fontSize(13)
            Text(str(this.preview, 'excerpt', str(this.preview, 'extractedText', '已提取链接信息')))
              .fontColor($r('app.color.ink')).fontSize(15).lineHeight(23).maxLines(8)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Chip({ label: '移除提取内容', disabled: this.busy, action: () => { this.preview = {} } })
          }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
          .backgroundColor($r('app.color.accentSoft')).borderRadius(16)
        } else {
          ChoiceStrip({ labels: ['正文', '预览'], selected: this.showPreview ? 1 : 0,
            select: (index: number) => {
              // Clear focus before the TextArea disappears. Otherwise ArkUI
              // moves it to the URL field and leaves the soft keyboard open.
              if (index === 1) this.getUIContext().getFocusController().clearFocus()
              this.showPreview = index === 1
            } })
          if (this.showPreview) {
            if (this.notes.trim()) {
              Markdown({ body: this.notes, follow: (url: string) => this.follow(url),
                reference: (line: ReportLine) => this.go(line.kind === 'task' ? 'task' : 'article', line.id) })
            } else {
              Text('还没有正文').fontColor($r('app.color.muted')).fontSize(15)
            }
          } else {
            TextArea({ text: this.notes, placeholder: '手写正文，支持 Markdown。如需提取网页请先留空。' })
              .fontColor($r('app.color.ink')).fontSize(16).backgroundColor($r('app.color.elevated'))
              .height(220).enabled(!this.busy).onChange((v: string) => { this.notes = v })
          }
        }
        if (this.error) {
          Text(this.error).fontSize(14).fontColor($r('app.color.danger'))
        }
        Button(this.busy ? '正在处理…' : '存入收集箱').width('100%').height(46)
          .fontColor($r('app.color.onAccent')).backgroundColor($r('app.color.accent'))
          .enabled(!this.busy && !this.saved).onClick(() => this.save())
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
    }.width('100%').height('100%').align(Alignment.Top)
  }
}
