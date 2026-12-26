import { VScroll } from '../design/Scrolling'
import { VRadius, VSize, VSpace, VType } from '../design/Tokens'
import { VAction, VIconButton } from '../design/Controls'
import { VBrand } from '../design/Brand'
import { VAvatar } from '../design/Rows'
import { VNavigation } from '../design/Navigation'
import { common } from '@kit.AbilityKit'
import { KeyboardAvoidMode as WindowKeyboardMode } from '@kit.ArkUI'
import { api } from '../core/Api'
import { device } from '../core/Device'
import { Obj, rows, str } from '../core/Json'
import { guard } from '../core/Guard'
import { checkUpdates, updateForeground } from '../core/Store'
import { parseWidgetAction } from '../widgets/WidgetModel'
import { clearWidgets, refreshWidgets } from '../widgets/WidgetStore'
import { AiNotice } from '../features/AiNotice'
import { canParseTask, quickCreate, todayIn, WEEK } from '../features/tasks/Model'
import { markTask } from '../features/tasks/Controls'
import { quickTabs, navigate, Page, FoldGap, PaneLayout, pushTarget, titles } from '../core/Workspace'
import { sync } from '../core/Sync'
import { PrivacyGate } from '../features/Privacy'
import { Login } from '../features/Login'
import { Welcome, showWelcome } from '../features/Welcome'
import { Companion } from '../features/Companion'
import { Account } from '../features/Account'
import { Tasks } from '../features/Tasks'
import { Library } from '../features/Library'
import { Personal } from '../features/Personal'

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
  @StorageLink('vital.widget') @Watch('followWidget') widgetAction: string = ''
  @StorageProp('vital.crease') @Watch('reflow') crease: FoldGap = new FoldGap()
  @StorageLink('vital.keyboard') keyboard: boolean = false
  @State private quickOpen: boolean = false
  @State private quickText: string = ''
  @State private quickError: string = ''
  @State private quickBusy: boolean = false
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

  private syncWidgets(): void {
    const context = this.getUIContext().getHostContext()
    if (context && this.state === 'ready' && device.privacyAccepted()) {
      refreshWidgets(context as common.UIAbilityContext).catch(() => {})
    }
  }

  private scheduleRefresh(): void {
    if (this.refreshTimer !== -1 || this.state !== 'ready') return
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1
      if (this.state !== 'ready' || !this.foreground) return
      this.revision++
      sync.badge()
      this.syncWidgets()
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
    this.followWidget()
    if (this.foreground) {
      sync.start()
      device.start()
      this.syncWidgets()
    }
  }

  private guest(): void {
    sync.stop()
    device.disconnect().catch(() => {})
    const context = this.getUIContext().getHostContext()
    if (context) clearWidgets(context as common.UIAbilityContext).catch(() => {})
    guard.reset()
    this.quickOpen = false
    this.quickText = ''
    this.quickError = ''
    this.quickBusy = false
    this.previousTab = new Page('today')
    this.reportPeriod = ''
    this.reportDate = ''
    this.state = 'login'
    this.pending = ''
    this.widgetAction = ''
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
    this.syncWidgets()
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

  private followWidget(): void {
    if (!this.widgetAction || this.state !== 'ready' || this.navigating) return
    const target = parseWidgetAction(this.widgetAction)
    this.widgetAction = ''
    if (!target) return
    if (target.quick) {
      this.quick()
      return
    }
    this.quickOpen = false
    this.open(this.stack[0], target.route, target.id)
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
      this.followWidget()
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
  quickNotice() {
    if (this.useModel && canParseTask(api.user)) {
      AiNotice({ label: 'AI 生成任务，请核对内容和时间' })
    }
  }

  @Builder
  quickField() {
    Row({ space: 10 }) {
      TextInput({ text: this.quickText, placeholder: this.useModel ? '明早九点提醒我寄快递' : '想做什么？' })
        .layoutWeight(1).height(VSize.field).fontSize(VType.body).borderRadius(VRadius.field).fontColor($r('app.color.ink')).defaultFocus(true)
        .enterKeyType(EnterKeyType.Send).maxLength(this.useModel ? 2000 : Math.max(500, this.quickText.length))
        .backgroundColor($r('app.color.field')).placeholderColor($r('app.color.subtle'))
        .enabled(!this.quickBusy).id('quick-title')
        .onChange((text: string) => { this.quickText = text; this.quickError = '' })
        .onSubmit(() => { this.submitQuick() })
      VIconButton({ glyph: $r('sys.symbol.arrow_up'), label: '提交新任务', primary: true, busy: this.quickBusy,
        disabled: !this.quickText.trim(), tap: () => { this.submitQuick() } })
    }.width('100%')
    if (this.quickError) {
      Text(this.quickError).fontSize(VType.control).fontColor($r('app.color.danger'))
    }
  }

  @Builder
  quickOptions() {
    Row({ space: 6 }) {
      if (canParseTask(api.user)) {
        Toggle({ type: ToggleType.Switch, isOn: this.useModel }).selectedColor($r('app.color.accent'))
          .accessibilityText('智能解析').onChange((value: boolean) => { this.useModel = value })
        Text('智能解析').fontSize(VType.control).fontColor($r('app.color.ink')).layoutWeight(1)
      } else {
        Text('默认存入收集箱').fontSize(VType.control).fontColor($r('app.color.muted')).layoutWeight(1)
      }
      VAction({ label: '详细编辑', mode: 'plain', tap: () => { this.detailedCreate() } })
    }.width('100%').enabled(!this.quickBusy)
  }

  @Builder
  quickComposer() {
    Scroll() {
      Column() {
        if (!this.layout.gap) {
          Row().width(36).height(4).borderRadius(2).backgroundColor($r('app.color.line'))
            .margin({ top: VSpace.sm, bottom: VSpace.xs })
        }
        Row({ space: this.layout.gap }) {
          Column({ space: VSpace.sm }) {
            Row() {
              Text('快速新建').fontSize(VType.section).fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.ink')).layoutWeight(1)
              VIconButton({ glyph: $r('sys.symbol.xmark'), label: '关闭并保留输入', disabled: this.quickBusy,
                tap: () => { this.quickOpen = false } })
            }.width('100%')
            if (!this.layout.gap) {
              this.quickNotice()
            }
            this.quickField()
            if (!this.layout.gap) {
              this.quickOptions()
            }
          }.width(this.layout.gap ? this.layout.rail + this.layout.main : '100%')
            .padding({ left: VSpace.xl, right: VSpace.md, top: 0, bottom: VSpace.lg })
            .alignItems(HorizontalAlign.Start)
          if (this.layout.gap > 0) {
            Column({ space: VSpace.sm }) {
              this.quickNotice()
              this.quickOptions()
            }.width(this.layout.side).padding(VSpace.lg).alignItems(HorizontalAlign.Start)
          }
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Center)
    }.width('100%').scrollBar(BarState.Off).edgeEffect(VScroll.edge, VScroll.nested)
  }

  @Builder
  tool(icon: Resource, label: string, action: () => void) {
    VIconButton({ glyph: icon, label: label, tap: action })
  }

  @Builder
  avatar(page: Page) {
    Button({ type: ButtonType.Circle }) {
      VAvatar({ name: str(api.user, 'displayName'), url: str(api.user, 'avatarUrl'), small: true })
    }.padding(0).height(VSize.hit).width(VSize.hit).backgroundColor(Color.Transparent).accessibilityText('我的')
      .id('tab-me').onClick(() => this.open(page, 'me'))
  }

  private todayCaption(): string {
    const stamp = todayIn(str(api.user, 'timezone', 'UTC'))
    return Number(stamp.slice(5, 7)) + '月' + Number(stamp.slice(8)) + '日 · 周' +
      WEEK[new Date(stamp + 'T00:00Z').getUTCDay()]
  }

  private hasIntegratedNav(route: string): boolean {
    return ['todos', 'schedule', 'task', 'article', 'capture', 'report'].includes(route)
  }

  @Builder
  pane(page: Page) {
    Column() {
      if (!this.hasIntegratedNav(page.route)) {
        Row() {
          if (page.key !== this.stack[0].key) {
            this.tool($r('sys.symbol.chevron_left'), '返回', () => this.back(page))
          } else if (page.route === 'me' && !this.layout.rail) {
            this.tool($r('sys.symbol.chevron_left'), '返回', () => this.open(page, this.previousTab.route, this.previousTab.id))
          }
          Row({ space: VSpace.sm }) {
            Text(titles[page.route])
              .fontColor($r('app.color.ink')).fontSize(page.key === this.stack[0].key ? VType.hero : VType.section)
              .fontWeight(page.key === this.stack[0].key ? FontWeight.Bold : FontWeight.Medium)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            if (page.key === this.stack[0].key && page.route === 'today' && this.layout.widthFor(this.stack, page) >= 310) {
              Text(this.todayCaption()).fontSize(VType.control).fontColor($r('app.color.subtle'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            }
          }.layoutWeight(1).alignItems(VerticalAlign.Bottom)
          if (page.key === this.stack[0].key) {
            if (page.route === 'inbox') {
              VAction({ mode: 'choice', active: true, label: '采集', tap: () => this.open(page, 'capture') })
            }
            this.tool($r('sys.symbol.magnifyingglass'), '搜索', () => this.open(page, 'search'))
            if (!quickTabs.includes(page.route)) {
              this.tool($r('sys.symbol.plus'), '新建任务', () => this.open(page, 'task'))
            } else {
              VIconButton({ glyph: $r('sys.symbol.plus'), label: '快速新建任务', tap: () => this.quick() }).id('quick-add')
            }
            if (!this.layout.rail && page.route !== 'me') {
              this.avatar(page)
            }
          }
        }.constraintSize({ minHeight: VSize.nav }).width('100%')
          .padding({ left: page.key === this.stack[0].key && (this.layout.rail || page.route !== 'me') ? VSpace.lg : 0,
            right: VSpace.xs })
        if (page.key !== this.stack[0].key) {
          Divider().strokeWidth(0.5).color($r('app.color.line'))
        }
      }
      Column() {
        if (['today', 'todos', 'schedule', 'task'].includes(page.route)) {
          Tasks({ route: page.route, entityId: page.id, initialTitle: page.initialTitle, revision: this.revision,
            initialList: page.route === 'task' ? page.initialList : '',
            initialDay: page.route === 'task' ? page.initialDay : '',
            showProfile: !this.layout.rail && page.key === this.stack[0].key,
            onDraftContext: (list: string, day: string) => {
              page.initialList = list
              page.initialDay = day
            },
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (['inbox', 'capture', 'article', 'reports', 'report', 'search'].includes(page.route)) {
          Library({ route: page.route, entityId: page.id, revision: this.revision,
            reportPeriod: this.reportPeriod, reportDate: this.reportDate,
            rememberReport: (period: string, at: string) => {
              this.reportPeriod = period
              this.reportDate = at
            },
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (page.route === 'me' || page.route === 'account') {
          Account({ route: page.route, revision: this.revision,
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
      .border({ width: { left: page.key !== this.stack[0].key && this.layout.side > 0 && !this.layout.gap ? 0.5 : 0 },
        color: $r('app.color.line') })
      .visibility(this.layout.widthFor(this.stack, page) > 0 ? Visibility.Visible : Visibility.None)
      .backgroundColor(page.key === this.stack[0].key ? $r('app.color.canvas') : $r('app.color.surface'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  workspace() {
    if (this.offline) {
      Text('同步暂停，点此重试').width('100%').constraintSize({ minHeight: VSize.denseHit })
        .textAlign(TextAlign.Center).fontColor($r('app.color.danger')).fontSize(VType.control).onClick(() => { sync.pull() })
    }
    Row() {
      if (this.layout.rail > 0) {
        VNavigation({ current: this.stack[0].route, rail: this.layout.rail,
          choose: (route: string) => this.open(this.stack[0], route) })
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
    }.layoutWeight(1).width('100%')
    if (!this.layout.rail && (this.stack.length === 1 || this.layout.side > 0) && !this.keyboard) {
      VNavigation({ current: this.stack[0].route, main: this.layout.main, side: this.layout.side, gap: this.layout.gap,
        choose: (route: string) => this.open(this.stack[0], route) })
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
        Login({ done: () => this.enter() })
      } else {
        Column({ space: 18 }) {
          VBrand()
          if (this.error) {
            Text(this.error).fontSize(VType.label).fontColor($r('app.color.muted'))
            VAction({ label: '重新连接', mode: 'primary', tap: () => { this.restore() } })
            VAction({ label: '退出当前账号', danger: true,
              tap: () => { api.logout().catch((err: Error) => this.toast(err.message)) } })
          } else {
            LoadingProgress().color($r('app.color.accent')).width(24).height(24)
          }
        }.padding(22).width('100%').height('100%').justifyContent(FlexAlign.Center)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.canvas'))
      .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT])
      .bindSheet($$this.quickOpen, this.quickComposer(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false,
        // Center sheets on API 20–22 clamp FIT_CONTENT to at least 320 vp.
        preferType: SheetType.BOTTOM, width: this.layout.gap ? this.widthVp : Math.min(this.widthVp, 480),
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
