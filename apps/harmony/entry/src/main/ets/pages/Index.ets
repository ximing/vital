import { common } from '@kit.AbilityKit'
import { KeyboardAvoidMode as WindowKeyboardMode } from '@kit.ArkUI'
import { api } from '../core/Api'
import { device } from '../core/Device'
import { Obj, rows, str } from '../core/Json'
import { guard } from '../core/Guard'
import { checkUpdates, updateForeground } from '../core/Store'
import { AiNotice } from '../features/AiNotice'
import { canParseTask, quickCreate } from '../features/tasks/Model'
import { markTask } from '../features/tasks/Controls'
import { bottomTabs, quickTabs, navigate, Page, FoldGap, PaneLayout, pushTarget, tabs, titles } from '../core/Workspace'
import { sync } from '../core/Sync'
import { PrivacyGate } from '../features/Privacy'
import { Login } from '../features/Login'
import { Welcome, showWelcome } from '../features/Welcome'
import { Companion } from '../features/Companion'
import { Account } from '../features/Account'
import { Tasks } from '../features/Tasks'
import { Library } from '../features/Library'
import { Personal } from '../features/Personal'

const glyphs: Resource[] = [$r('sys.symbol.sun_max'), $r('sys.symbol.checkmark_square'),
  $r('sys.symbol.calendar'), $r('sys.symbol.bookmark'), $r('sys.symbol.book'), $r('sys.symbol.person')]

@Entry
@Component
struct Index {
  @State private state: string = 'boot'
  @State private error: string = ''
  @State private widthVp: number = 360
  @State private layout: PaneLayout = new PaneLayout(360, false)
  @State private stack: Page[] = [new Page('today')]
  @State private revision: number = 0
  @State private offline: boolean = false
  @StorageLink('vital.link') @Watch('follow') pending: string = ''
  @StorageProp('vital.crease') @Watch('reflow') crease: FoldGap = new FoldGap()
  @StorageLink('vital.keyboard') keyboard: boolean = false
  @State private quickOpen: boolean = false
  @State private quickText: string = ''
  @State private quickError: string = ''
  @State private quickBusy: boolean = false
  @State private avatarError: string = ''
  @State private useModel: boolean = false
  @State private selectionRevision: number = 0
  private previousTab: Page = new Page('today')
  private reportPeriod: string = ''
  private reportDate: string = ''
  private updateTimer: number = -1
  private seq: number = 0
  private navigating: boolean = false
  private refreshTimer: number = -1
  private foreground: boolean = true

  aboutToAppear(): void {
    try { this.getUIContext().setKeyboardAvoidMode(WindowKeyboardMode.RESIZE) } catch { /* OS default avoidance */ }
    device.init(this.getUIContext().getHostContext() as common.UIAbilityContext)
    api.onExpired = () => this.guest()
    api.onChange = () => this.scheduleRefresh()
    sync.onStatus = (offline: boolean) => {
      if (this.offline && !offline) this.scheduleRefresh()
      this.offline = offline
    }
    if (!device.privacyAccepted()) {
      this.state = 'privacy'
      return
    }
    this.restore()
  }

  private consent(): void {
    if (this.state !== 'privacy') return
    try {
      device.acceptPrivacy()
      this.restore()
    } catch (e) {
      this.toast((e as Error).message)
    }
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }) } catch {}
  }

  private scheduleRefresh(): void {
    if (this.refreshTimer !== -1 || this.state !== 'ready') return
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1
      if (this.state !== 'ready' || !this.foreground) return
      this.revision++
      sync.badge()
    }, 200)
  }

  async restore(): Promise<void> {
    if (!device.privacyAccepted()) {
      this.state = 'privacy'
      return
    }
    this.state = 'boot'
    this.error = ''
    try {
      if (await api.restore()) this.ready('today')
      else this.state = 'login'
    } catch (err) {
      if (this.state !== 'login') this.error = (err as Error).message
    }
  }

  private enter(): void {
    if (!this.pending && showWelcome(api.user)) this.state = 'welcome'
    else this.ready('today')
  }

  private ready(route: string, id: string = ''): void {
    this.state = 'ready'
    this.display([new Page(route, id, ++this.seq)])
    this.follow()
    if (this.foreground) {
      sync.start()
      device.start()
    }
  }

  private guest(): void {
    sync.stop()
    device.disconnect().catch(() => {})
    guard.reset()
    this.quickOpen = false
    this.quickText = ''
    this.quickError = ''
    this.quickBusy = false
    this.previousTab = new Page('today')
    this.reportPeriod = ''
    this.reportDate = ''
    this.avatarError = ''
    this.state = 'login'
    this.pending = ''
    this.offline = false
    this.error = ''
    this.display([new Page('today', '', ++this.seq)])
  }

  onPageShow(): void {
    this.foreground = true
    updateForeground(true)
    clearTimeout(this.updateTimer)
    this.updateTimer = setTimeout(() => {
      if (!device.privacyAccepted()) return
      const context = this.getUIContext().getHostContext()
      if (context && this.foreground && !this.quickOpen) checkUpdates(context as common.UIAbilityContext, false)
    }, 1000)
    if (this.state !== 'ready') return
    sync.start()
    device.start()
    this.scheduleRefresh()
  }

  onPageHide(): void {
    this.foreground = false
    clearTimeout(this.updateTimer)
    updateForeground(false)
    guard.flushAll()
    sync.stop()
    device.stop()
  }

  aboutToDisappear(): void {
    this.onPageHide()
    clearTimeout(this.refreshTimer)
    api.onChange = () => {}
    api.onExpired = () => {}
    sync.onStatus = () => {}
  }

  private follow(): void {
    if (!this.pending || this.state !== 'ready' || this.quickOpen || this.navigating) return
    const target = pushTarget(this.pending)
    this.pending = ''
    if (target) this.open(this.stack[0], target.route, target.id)
  }

  private display(pages: Page[]): void {
    if (this.stack[0].route !== 'me' && pages[0].route === 'me') this.previousTab = this.stack[0]
    this.stack = pages
    this.reflow()
  }

  private reflow(): void {
    this.layout = new PaneLayout(this.widthVp, this.stack.length > 1, this.crease)
  }

  private async change(next: Page[], reselectSettings: boolean = false): Promise<void> {
    if (this.navigating || this.state !== 'ready' || next.length < 1) return
    this.navigating = true
    const owner = str(api.user, 'id')
    try {
      for (let i = this.stack.length - 1; i >= 0; i--) {
        const item = this.stack[i]
        if (next.some((page: Page) => page.key === item.key)) break
        if (!(await guard.allow(item.route, item.id))) return
      }
      if (this.state === 'ready' && owner === str(api.user, 'id')) {
        this.display(next)
        if (reselectSettings) this.selectionRevision++
      }
    } catch (e) {
      this.toast((e as Error).message)
    } finally {
      this.navigating = false
      this.follow()
    }
  }

  private open(from: Page, route: string, id: string = ''): void {
    const next = navigate(this.stack, from, route, id, ++this.seq)
    const last = next[next.length - 1]
    this.change(next, route === 'settings' && last.route === route && last.id === id && last.key !== this.seq)
  }

  private back(page: Page): void {
    const index = this.stack.findIndex((current: Page) => current.key === page.key)
    if (index > 0) this.change(this.stack.slice(0, index))
  }

  onBackPress(): boolean {
    if (this.state !== 'ready') return false
    if (this.quickOpen) {
      if (!this.quickBusy) this.quickOpen = false
      return true
    }
    if (this.stack.length === 1) {
      if (this.stack[0].route !== 'me' || this.layout.rail > 0) return false
      this.open(this.stack[0], this.previousTab.route, this.previousTab.id)
      return true
    }
    this.back(this.stack[this.stack.length - 1])
    return true
  }

  private quick(): void {
    if (this.quickBusy || this.navigating) return
    this.quickError = ''
    this.useModel = canParseTask(api.user)
    this.quickOpen = true
  }

  private async submitQuick(): Promise<void> {
    const text = this.quickText.trim()
    if (this.quickBusy || !text) return
    const owner = str(api.user, 'id')
    this.quickBusy = true
    this.quickError = ''
    try {
      const lists = rows(await api.get('/lists'))
      const inbox = lists.find((row: Obj) => str(row, 'kind') === 'inbox')
      if (!inbox) throw new Error('暂时无法读取收集箱，请重试')
      if (str(api.user, 'id') !== owner) return
      const parse = this.useModel && canParseTask(api.user)
      if (!parse && text.length > 500) throw new Error('任务标题最多 500 字，请缩短标题或开启智能解析')
      const request = quickCreate(text, str(inbox, 'id'), 'smart:today', str(api.user, 'timezone', 'UTC'),
        '', 'preset', true, [], -1, parse)
      await api.post(parse ? '/tasks/from-text' : '/tasks', request)
      if (str(api.user, 'id') !== owner) return
      markTask('createdTask')
      this.quickText = ''
      this.quickOpen = false
      this.toast('已添加到待办')
    } catch (err) {
      if (str(api.user, 'id') === owner) this.quickError = (err as Error).message
    } finally {
      if (str(api.user, 'id') === owner) this.quickBusy = false
    }
  }

  private async detailedCreate(): Promise<void> {
    if (this.quickBusy) return
    const source = this.stack[0]
    const draft = this.quickText.trim()
    if (draft.length > 500) {
      this.quickError = '任务标题最多 500 字，请缩短后再进入详细编辑'
      return
    }
    const editor = this.stack.find((page: Page) => page.route === 'task' && page.id === '')
    if (editor && draft) {
      this.quickError = '请先保存右侧正在新建的任务，关闭面板后会保留此处输入'
      return
    }
    const seq = ++this.seq
    this.quickOpen = false
    await this.change(navigate(this.stack, source, 'task', '', seq, draft))
    if (this.stack[this.stack.length - 1].key === seq) this.quickText = ''
  }

  @Builder
  quickComposer() {
    Scroll() {
      Column({ space: 16 }) {
        Row() {
          Text('快速新建').fontSize(21).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(17).fontColor([$r('app.color.ink')])
          }.width(44).height(44).backgroundColor($r('app.color.mutedSurface')).accessibilityText('关闭并保留输入')
            .enabled(!this.quickBusy).onClick(() => { this.quickOpen = false })
        }.width('100%')
        if (this.useModel && canParseTask(api.user)) {
          AiNotice({ label: 'AI 生成任务，请核对内容和时间' })
        }
        Row({ space: 10 }) {
          TextInput({ text: this.quickText, placeholder: this.useModel ? '明早九点提醒我寄快递' : '想做什么？' })
            .layoutWeight(1).height(52).fontSize(17).fontColor($r('app.color.ink')).defaultFocus(true)
            .enterKeyType(EnterKeyType.Send).maxLength(this.useModel ? 2000 : Math.max(500, this.quickText.length)).backgroundColor($r('app.color.mutedSurface'))
            .enabled(!this.quickBusy).id('quick-title')
            .onChange((text: string) => { this.quickText = text; this.quickError = '' })
            .onSubmit(() => { this.submitQuick() })
          Button({ type: ButtonType.Circle }) {
            if (this.quickBusy) {
              LoadingProgress().width(24).height(24).color($r('app.color.onAccent'))
            } else {
              SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(22).fontColor([$r('app.color.onAccent')])
            }
          }.width(48).height(48).backgroundColor($r('app.color.accent')).accessibilityText('提交新任务')
            .enabled(!this.quickBusy && !!this.quickText.trim()).onClick(() => { this.submitQuick() })
        }.width('100%')
        if (this.quickError) {
          Text(this.quickError).fontSize(14).fontColor($r('app.color.danger'))
        }
        Row({ space: 6 }) {
          if (canParseTask(api.user)) {
            Toggle({ type: ToggleType.Switch, isOn: this.useModel }).selectedColor($r('app.color.accent'))
              .accessibilityText('智能解析').onChange((value: boolean) => { this.useModel = value })
            Text('智能解析').fontSize(14).fontColor($r('app.color.ink')).layoutWeight(1)
          } else {
            Text('默认存入收集箱').fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
          }
          Button('详细编辑').height(44).padding({ left: 14, right: 14 }).fontSize(15)
            .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
            .onClick(() => { this.detailedCreate() })
        }.width('100%').enabled(!this.quickBusy)
      }.width('100%').padding({ left: 20, right: 20, top: 16, bottom: 24 })
        .alignItems(HorizontalAlign.Start)
    }.width('100%').scrollBar(BarState.Off)
  }

  @Builder
  navItem(route: string, index: number) {
    Flex({ direction: this.layout.rail > 100 ? FlexDirection.Row : FlexDirection.Column,
      justifyContent: this.layout.rail > 100 ? FlexAlign.Start : FlexAlign.Center, alignItems: ItemAlign.Center }) {
      SymbolGlyph(glyphs[index]).fontSize(this.layout.rail > 100 ? 22 : 24)
        .fontColor([this.stack[0].route === route ? $r('app.color.accent') : $r('app.color.muted')])
      Text(titles[route]).fontSize(this.layout.rail > 100 ? 16 : 12).maxLines(1)
        .margin({ top: this.layout.rail > 100 ? 0 : 3, left: this.layout.rail > 100 ? 14 : 0 })
        .fontWeight(this.stack[0].route === route ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.stack[0].route === route ? $r('app.color.deep') : $r('app.color.muted'))
    }.width('100%').height(this.layout.rail === 80 ? 66 : 52)
      .padding({ left: this.layout.rail > 100 ? 16 : 0 })
      .backgroundColor(this.layout.rail && this.stack[0].route === route ? $r('app.color.accentSoft') : Color.Transparent)
      .borderRadius(18).accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
      .accessibilitySelected(this.stack[0].route === route).focusable(true)
      .onClick(() => this.open(this.stack[0], route))
  }

  @Builder
  rail() {
    Scroll() {
      Column({ space: 6 }) {
        Row({ space: 10 }) {
          Image($r('app.media.logo')).width(40).height(40).borderRadius(13)
          if (this.layout.rail > 100) {
            Text('Vital').fontSize(24).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          }
        }.margin({ top: 12, bottom: 18 })
        ForEach(tabs, (route: string, index: number) => {
          this.navItem(route, index)
        })
      }.padding(10).width('100%')
    }.height('100%').width(this.layout.rail).align(Alignment.Top).backgroundColor($r('app.color.surface'))
      .scrollBar(BarState.Auto)
  }

  @Builder
  tool(icon: Resource, label: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(21).fontColor([$r('app.color.ink')])
    }.height(44).width(44).accessibilityText(label).backgroundColor(Color.Transparent).onClick(action)
  }

  @Builder
  avatar(page: Page) {
    Button({ type: ButtonType.Circle }) {
      if (str(api.user, 'avatarUrl').startsWith('https://') && this.avatarError !== str(api.user, 'avatarUrl')) {
        Image(str(api.user, 'avatarUrl')).width(34).height(34).borderRadius(17).objectFit(ImageFit.Cover)
          .onError(() => { this.avatarError = str(api.user, 'avatarUrl') })
      } else {
        SymbolGlyph($r('sys.symbol.person_crop_circle_fill')).fontSize(26).fontColor([$r('app.color.ink')])
      }
    }.height(44).width(44).backgroundColor(Color.Transparent).accessibilityText('我的')
      .id('tab-me').onClick(() => this.open(page, 'me'))
  }

  @Builder
  pane(page: Page) {
    Column() {
      Row({ space: 4 }) {
        if (page.key !== this.stack[0].key) {
          this.tool($r('sys.symbol.chevron_left'), '返回', () => this.back(page))
        } else if (page.route === 'me' && !this.layout.rail) {
          this.tool($r('sys.symbol.chevron_left'), '返回', () => this.open(page, this.previousTab.route, this.previousTab.id))
        }
        Text(page.route === 'task' && !page.id ? '新建任务' : titles[page.route]).layoutWeight(1)
          .fontColor($r('app.color.ink')).fontSize(page.key === this.stack[0].key ? 26 : 21)
          .fontWeight(FontWeight.Bold).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (page.key === this.stack[0].key) {
          this.tool($r('sys.symbol.magnifyingglass'), '搜索', () => this.open(page, 'search'))
          if (!quickTabs.includes(page.route)) {
            this.tool($r('sys.symbol.plus'), '新建任务', () => this.open(page, 'task'))
          } else if (this.widthVp >= 600) {
            this.tool($r('sys.symbol.plus'), '快速新建任务', () => this.quick())
          }
          if (!this.layout.rail && page.route !== 'me') {
            this.avatar(page)
          }
        }
      }.height(60).width('100%').padding({ left: page.key === this.stack[0].key ? 16 : 8, right: 10 })
      Column() {
        if (['today', 'todos', 'schedule', 'task'].includes(page.route)) {
          Tasks({ route: page.route, entityId: page.id, initialTitle: page.initialTitle, revision: this.revision,
            initialList: page.route === 'task' ? page.initialList : '',
            initialDay: page.route === 'task' ? page.initialDay : '',
            onDraftContext: (list: string, day: string) => {
              page.initialList = list
              page.initialDay = day
            },
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (['inbox', 'capture', 'article', 'reports', 'report', 'search'].includes(page.route)) {
          Library({ route: page.route, entityId: page.id, revision: this.revision, compact: this.widthVp < 600,
            reportPeriod: this.reportPeriod, reportDate: this.reportDate,
            rememberReport: (period: string, at: string) => {
              this.reportPeriod = period
              this.reportDate = at
            },
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (page.route === 'me' || page.route === 'account') {
          Account({ route: page.route, revision: this.revision, compact: this.widthVp < 600,
            go: (route: string, id: string) => this.open(page, route, id) })
        } else {
          Personal({ route: page.route, entityId: page.id, revision: this.revision, selectionRevision: this.selectionRevision,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        }
      }.layoutWeight(1).width('100%').constraintSize({ maxWidth: page.route === 'schedule' ? 1440 : 940 })
    }.width(this.layout.widthFor(this.stack, page)).height('100%').clip(true).id('page-' + page.route)
      .margin({ right: this.layout.gap > 0 &&
        page.key === this.stack[Math.max(0, this.stack.length - 2)].key ? this.layout.gap : 0 })
      .visibility(this.layout.widthFor(this.stack, page) > 0 ? Visibility.Visible : Visibility.None)
      .backgroundColor(this.layout.side > 0 && page.key !== this.stack[0].key ?
        $r('app.color.surface') : $r('app.color.canvas'))
  }

  @Builder
  bottomGroup(items: string[], offset: number) {
    Row() {
      ForEach(items, (route: string, index: number) => {
        Column() {
          this.navItem(route, index + offset)
        }.layoutWeight(1)
      })
    }.height(60).padding({ left: 4, right: 4 }).backgroundColor($r('app.color.surface'))
      .width(!this.layout.gap ? '100%' : offset > 0 ? this.layout.side : this.layout.main)
  }

  @Builder
  workspace() {
    if (this.offline) {
      Text('同步暂停，点此重试').width('100%').padding(8).textAlign(TextAlign.Center)
        .fontColor($r('app.color.danger')).fontSize(14).onClick(() => { sync.pull() })
    }
    Stack({ alignContent: Alignment.BottomEnd }) {
      Row() {
        if (this.layout.rail > 0) {
          this.rail()
        }
        // The keyed subtree stays mounted on both sides of each width breakpoint.
        ForEach(this.stack, (page: Page) => {
          this.pane(page)
        }, (page: Page) => page.key.toString())
        if (this.stack.length === 1 && this.layout.side > 0) {
          Column() {
            Companion({ revision: this.revision,
              go: (route: string, id: string) => this.open(this.stack[0], route, id) })
          }.width(this.layout.side).height('100%')
        }
      }.height('100%').width('100%')
      if (this.widthVp < 600 && this.stack.length === 1 && !this.keyboard && quickTabs.includes(this.stack[0].route)) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(25).fontColor([$r('app.color.onAccent')])
        }.width(56).height(56).backgroundColor($r('app.color.accent'))
          .shadow(ShadowStyle.OUTER_DEFAULT_MD).margin({ right: 20, bottom: 18 })
          .accessibilityText('快速新建任务').id('quick-add').onClick(() => this.quick())
      }
    }.layoutWeight(1).width('100%')
    if (!this.layout.rail && (this.stack.length === 1 || this.layout.side > 0) && !this.keyboard) {
      if (this.layout.gap > 0) {
        Row({ space: this.layout.gap }) {
          this.bottomGroup(bottomTabs.slice(0, 3), 0)
          this.bottomGroup(bottomTabs.slice(3), 3)
        }.width('100%').backgroundColor($r('app.color.surface'))
      } else {
        this.bottomGroup(bottomTabs, 0)
      }
    }
  }

  build() {
    Column() {
      if (this.state === 'ready') {
        this.workspace()
      } else if (this.state === 'privacy') {
        PrivacyGate({ accept: () => this.consent() })
      } else if (this.state === 'welcome') {
        Welcome({ finish: (route: string) => this.ready(route, route === 'reports' ? 'weekly' : '') })
      } else if (this.state === 'login') {
        Login({ paneWidth: this.widthVp, done: () => this.enter() })
      } else {
        Column({ space: 18 }) {
          Image($r('app.media.logo')).width(72).height(72).borderRadius(19)
          if (this.error) {
            Text(this.error).fontColor($r('app.color.muted'))
            Button('重新连接').backgroundColor($r('app.color.accent')).onClick(() => { this.restore() })
            Button('退出当前账号').backgroundColor(Color.Transparent).fontColor($r('app.color.danger'))
              .onClick(() => { api.logout().catch((err: Error) => this.toast(err.message)) })
          } else {
            LoadingProgress().color($r('app.color.accent')).width(36)
          }
        }.padding(22).width('100%').height('100%').justifyContent(FlexAlign.Center)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.canvas'))
      .bindSheet($$this.quickOpen, this.quickComposer(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false,
        preferType: this.widthVp >= 600 ? SheetType.CENTER : SheetType.BOTTOM,
        width: Math.min(Math.max(this.widthVp, 280), 480),
        backgroundColor: $r('app.color.elevated'),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
        onWillDismiss: (action: DismissSheetAction) => { if (!this.quickBusy) action.dismiss() },
        onDisappear: () => { this.quickOpen = false; this.follow() }
      })
      .onAreaChange((_: Area, area: Area) => {
        const width = parseFloat(String(area.width))
        if (width > 0 && this.widthVp !== width) {
          this.widthVp = width
          this.reflow()
        }
      })
  }
}
