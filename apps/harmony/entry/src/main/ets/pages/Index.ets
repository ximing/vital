import { common } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { device } from '../core/Device'
import { str } from '../core/Json'
import { guard } from '../core/Guard'
import { navigate, Page, PaneLayout, pushTarget, tabs, titles } from '../core/Workspace'
import { sync } from '../core/Sync'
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
  private seq: number = 0
  private navigating: boolean = false
  private refreshTimer: number = -1
  private foreground: boolean = true

  aboutToAppear(): void {
    device.init(this.getUIContext().getHostContext() as common.UIAbilityContext)
    api.onExpired = () => this.guest()
    api.onChange = () => this.scheduleRefresh()
    sync.onStatus = (offline: boolean) => {
      if (this.offline && !offline) this.scheduleRefresh()
      this.offline = offline
    }
    this.restore()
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
    this.state = 'boot'
    this.error = ''
    try {
      if (await api.restore()) this.enter()
      else this.state = 'login'
    } catch (err) {
      if (this.state !== 'login') this.error = (err as Error).message
    }
  }

  private enter(): void {
    if (!this.pending && showWelcome(api.user)) this.state = 'welcome'
    else this.ready('today')
  }

  private ready(route: string): void {
    this.state = 'ready'
    this.display([new Page(route, '', ++this.seq)])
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
    this.state = 'login'
    this.pending = ''
    this.offline = false
    this.error = ''
    this.display([new Page('today', '', ++this.seq)])
  }

  onPageShow(): void {
    this.foreground = true
    if (this.state !== 'ready') return
    sync.start()
    device.start()
    this.scheduleRefresh()
  }

  onPageHide(): void {
    this.foreground = false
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
    if (!this.pending || this.state !== 'ready') return
    const target = pushTarget(this.pending)
    this.pending = ''
    if (target) this.open(this.stack[0], target.route, target.id)
  }

  private display(pages: Page[]): void {
    this.stack = pages
    this.layout = new PaneLayout(this.widthVp, pages.length > 1)
  }

  private async change(next: Page[]): Promise<void> {
    if (this.navigating || this.state !== 'ready' || next.length < 1) return
    this.navigating = true
    const owner = str(api.user, 'id')
    try {
      for (let i = this.stack.length - 1; i >= 0; i--) {
        const item = this.stack[i]
        if (next.some((page: Page) => page.key === item.key)) break
        if (!(await guard.allow(item.route, item.id))) return
      }
      if (this.state === 'ready' && owner === str(api.user, 'id')) this.display(next)
    } catch (e) {
      this.toast((e as Error).message)
    } finally {
      this.navigating = false
    }
  }

  private open(from: Page, route: string, id: string = ''): void {
    this.change(navigate(this.stack, from, route, id, ++this.seq))
  }

  private back(page: Page): void {
    const index = this.stack.findIndex((current: Page) => current.key === page.key)
    if (index > 0) this.change(this.stack.slice(0, index))
  }

  onBackPress(): boolean {
    if (this.state !== 'ready' || this.stack.length < 2) return false
    this.back(this.stack[this.stack.length - 1])
    return true
  }

  @Builder
  navItem(route: string, index: number) {
    Flex({ direction: this.layout.rail > 100 ? FlexDirection.Row : FlexDirection.Column,
      justifyContent: this.layout.rail > 100 ? FlexAlign.Start : FlexAlign.Center, alignItems: ItemAlign.Center }) {
      SymbolGlyph(glyphs[index]).fontSize(22)
        .fontColor([this.stack[0].route === route ? $r('app.color.accent') : $r('app.color.muted')])
      Text(titles[route]).fontSize(this.layout.rail > 100 ? 16 : 12).maxLines(1)
        .margin({ top: this.layout.rail > 100 ? 0 : 4, left: this.layout.rail > 100 ? 14 : 0 })
        .fontWeight(this.stack[0].route === route ? FontWeight.Bold : FontWeight.Regular)
        .fontColor(this.stack[0].route === route ? $r('app.color.deep') : $r('app.color.muted'))
    }.width(this.layout.rail > 0 ? '100%' : '92%').height(this.layout.rail === 76 ? 62 : 52).padding({ left: this.layout.rail > 100 ? 14 : 0 })
      .backgroundColor(this.stack[0].route === route ? $r('app.color.accentSoft') : Color.Transparent)
      .borderRadius(16).accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
      .onClick(() => this.open(this.stack[0], route))
  }

  @Builder
  rail() {
    Scroll() {
      Column({ space: 8 }) {
        Row({ space: 12 }) {
          Image($r('app.media.logo')).width(38).height(38).borderRadius(11)
          if (this.layout.rail > 100) {
            Text('Vital').fontSize(24).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          }
        }.margin({ top: 12, bottom: 14 })
        ForEach(tabs, (route: string, index: number) => {
          this.navItem(route, index)
        })
      }.padding(9).width('100%')
    }.height('100%').width(this.layout.rail).align(Alignment.Top).backgroundColor($r('app.color.surface'))
  }

  @Builder
  tool(icon: Resource, label: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(20).fontColor([$r('app.color.deep')])
    }.height(42).width(42).accessibilityText(label).backgroundColor($r('app.color.accentSoft')).onClick(action)
  }

  @Builder
  pane(page: Page) {
    Column() {
      Row({ space: 8 }) {
        if (page.key !== this.stack[0].key) {
          this.tool($r('sys.symbol.chevron_left'), '返回', () => this.back(page))
        }
        Text(page.route === 'task' && !page.id ? '新建任务' : titles[page.route]).layoutWeight(1)
          .fontColor($r('app.color.ink')).fontSize(page.key === this.stack[0].key ? 26 : 21)
          .fontWeight(FontWeight.Bold).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (page.key === this.stack[0].key) {
          this.tool($r('sys.symbol.magnifyingglass'), '搜索', () => this.open(page, 'search'))
          this.tool($r('sys.symbol.plus'), '新建任务', () => this.open(page, 'task'))
        }
      }.height(64).width('100%').padding({ left: 16, right: 14 })
      Column() {
        if (['today', 'todos', 'schedule', 'task'].includes(page.route)) {
          Tasks({ route: page.route, entityId: page.id, revision: this.revision,
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (['inbox', 'capture', 'article', 'reports', 'report', 'search'].includes(page.route)) {
          Library({ route: page.route, entityId: page.id, revision: this.revision,
            selectedId: this.stack[this.stack.length - 1].id,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (page.route === 'me' || page.route === 'account') {
          Account({ route: page.route, revision: this.revision,
            go: (route: string, id: string) => this.open(page, route, id) })
        } else {
          Personal({ route: page.route, entityId: page.id, revision: this.revision,
            paneWidth: this.layout.widthFor(this.stack, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        }
      }.layoutWeight(1).width('100%')
    }.width(this.layout.widthFor(this.stack, page)).height('100%').clip(true).id('page-' + page.route)
      .visibility(this.layout.widthFor(this.stack, page) > 0 ? Visibility.Visible : Visibility.None)
      .backgroundColor(this.layout.side > 0 && page.key !== this.stack[0].key ?
        $r('app.color.surface') : $r('app.color.canvas'))
  }

  @Builder
  workspace() {
    if (this.offline) {
      Text('同步暂停，点此重试').width('100%').padding(8).textAlign(TextAlign.Center)
        .fontColor($r('app.color.danger')).fontSize(14).onClick(() => { sync.pull() })
    }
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
    }.layoutWeight(1).width('100%')
    if (this.layout.rail === 0 && this.stack.length === 1) {
      Row() {
        ForEach(tabs, (route: string, index: number) => {
          Column() {
            this.navItem(route, index)
          }.layoutWeight(1)
        })
      }.height(64).padding({ left: 5, right: 5 }).width('100%').backgroundColor($r('app.color.surface'))
    }
  }

  build() {
    Column() {
      if (this.state === 'ready') {
        this.workspace()
      } else if (this.state === 'welcome') {
        Welcome({ finish: (route: string) => this.ready(route) })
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
      .onAreaChange((_: Area, area: Area) => {
        const width = parseFloat(String(area.width))
        if (width > 0 && this.widthVp !== width) {
          this.widthVp = width
          this.layout = new PaneLayout(width, this.stack.length > 1)
        }
      })
  }
}
