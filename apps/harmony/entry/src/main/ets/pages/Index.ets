import { openDrafts, closeDrafts, hasLocalDraft } from '../core/Drafts'
import { startDiagnostics, stopDiagnostics } from '../core/Diagnostics'
import { VScroll } from '../design/Scrolling'
import { VRadius, VSize, VSpace, VType } from '../design/Tokens'
import { VAction, VIconButton } from '../design/Controls'
import { VBrand } from '../design/Brand'
import { VAvatar } from '../design/Rows'
import { VNavigation } from '../design/Navigation'
import { VToastHost, vToast } from '../design/Feedback'
import { common } from '@kit.AbilityKit'
import { KeyboardAvoidMode as WindowKeyboardMode } from '@kit.ArkUI'
import { ApiError, api } from '../core/Api'
import { device } from '../core/Device'
import { Obj, rows, str } from '../core/Json'
import { vLog } from '../core/Log'
import { guard } from '../core/Guard'
import { SharedDraft, HoverState, NativeAction, emptyHover } from '../core/NativeBridge'
import { readerSpeech } from '../core/ReaderSpeech'
import { checkUpdates, updateForeground } from '../core/Store'
import { taskWrites } from '../core/TaskWrites'
import { parseWidgetAction } from '../widgets/WidgetModel'
import { beginWidgets, clearWidgets, refreshWidgets } from '../widgets/WidgetStore'
import { AiNotice } from '../features/AiNotice'
import { canParseTask, quickCreate, todayIn, WEEK } from '../features/tasks/Model'
import { markTask } from '../features/tasks/Controls'
import { quickTabs, navigate, Page, FoldGap, PaneLayout, pushTarget, tabs, titles } from '../core/Workspace'
import { sync } from '../core/Sync'
import { PrivacyGate } from '../features/Privacy'
import { Login } from '../features/Login'
import { Welcome, showWelcome } from '../features/Welcome'
import { Companion } from '../features/Companion'
import { Account } from '../features/Account'
import { Tasks } from '../features/Tasks'
import { Library } from '../features/Library'
import { Personal } from '../features/Personal'

interface RecoveryPageEntry {
  route: string
  id: string
}

interface RecoverySnapshot {
  version: number
  tab: string
  stack: RecoveryPageEntry[]
  reportPeriod: string
  reportDate: string
}

@Entry
@Component
struct Index {
  @State private state: string = 'boot'
  @State private error: string = ''
  @State private widthVp: number = 360
  @State private layout: PaneLayout = new PaneLayout(360, false)
  @State private stack: Page[] = [new Page('today')]
  @State private activeTab: string = 'today'
  @State private mountedTabs: string[] = []
  @State private tabStacks: Record<string, Page[]> = {}
  @State private sessionEpoch: number = 0
  @State private revision: number = 0
  @State private taskRevision: number = 0
  @State private inboxRevision: number = 0
  @State private reportRevision: number = 0
  @State private personalRevision: number = 0
  @State private offline: boolean = false
  @State private offlineSession: boolean = false
  @State private cachedOfflineUser: Obj | null = null
  @StorageLink('vital.link') @Watch('follow') pending: string = ''
  @StorageLink('vital.widget') @Watch('followWidget') widgetAction: string = ''
  @StorageProp('vital.nativeAction') @Watch('consumeNativeAction') private nativeActionRaw: string = ''
  @StorageProp('vital.crease') @Watch('reflow') crease: FoldGap = new FoldGap()
  @StorageProp('vital.hover') private hover: HoverState = emptyHover()
  @StorageLink('vital.keyboard') keyboard: boolean = false
  @State private quickOpen: boolean = false
  @State private quickText: string = ''
  @State private quickError: string = ''
  @State private quickBusy: boolean = false
  @State private useModel: boolean = false
  @State private selectionRevision: number = 0
  private previousTab: Page = new Page('today')
  private currentOwner: string = ''
  private reportPeriod: string = ''
  private reportDate: string = ''
  private pendingNativeAction: NativeAction | null = null
  private updateTimer: number = -1
  private reconnectTimer: number = -1
  private reconnecting: boolean = false
  private seq: number = 0
  private navigating: boolean = false
  private refreshTimer: number = -1
  private pendingScopes: Set<string> = new Set()
  @State private foreground: boolean = true
  private pageRevisions: Map<number, number> = new Map()
  private offChange: () => void = () => {}
  private offExpired: () => void = () => {}
  private offStatus: () => void = () => {}

  aboutToAppear(): void {
    AppStorage.setOrCreate('vital_foreground', true)
    try { this.getUIContext().setKeyboardAvoidMode(WindowKeyboardMode.RESIZE) } catch { /* OS default avoidance */ }
    device.init(this.getUIContext().getHostContext() as common.UIAbilityContext)
    this.offExpired = api.addExpiredListener((manual?: boolean) => this.guest(manual === true))
    this.offChange = api.addChangeListener((scope?: string) => this.scheduleRefresh(scope))
    this.offStatus = sync.addStatusListener((offline: boolean) => {
      if (this.offline && !offline) this.scheduleRefresh('all')
      this.offline = offline
    })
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

  private toast(message: string, isError: boolean = false): void {
    if (isError) vToast.error(message)
    else vToast.success(message)
  }

  private syncWidgets(): void {
    const context = this.getUIContext().getHostContext()
    if (context && this.state === 'ready' && !this.offlineSession && device.privacyAccepted()) {
      beginWidgets(context)
      refreshWidgets(context as common.UIAbilityContext).catch(() => {})
    }
  }

  private scheduleRefresh(scope: string = 'all'): void {
    if (this.state !== 'ready') return
    const parts = (scope || 'all').split('+')
    for (const part of parts) {
      const trimmed = part.trim()
      if (trimmed) this.pendingScopes.add(trimmed)
    }
    if (!this.pendingScopes.size) this.pendingScopes.add('all')
    if (this.refreshTimer !== -1) return
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1
      const scopes = new Set(this.pendingScopes)
      this.pendingScopes.clear()
      if (this.state !== 'ready' || !this.foreground) return
      const all = scopes.has('all')
      const tasks = all || scopes.has('tasks')
      const inbox = all || scopes.has('inbox')
      const reports = all || scopes.has('reports')
      const personal = all || scopes.has('personal')
      if (all) this.revision++
      if (tasks) this.taskRevision++
      if (inbox) this.inboxRevision++
      if (reports) this.reportRevision++
      if (personal) {
        this.personalRevision++
        if (!this.offlineSession) device.cacheUserProfile(api.user)
      }
      if (tasks) {
        sync.badge()
        this.syncWidgets()
      }
    }, 200)
  }

  private revisionFor(route: string): number {
    if (route === 'inbox' || route === 'capture' || route === 'article') return this.inboxRevision
    if (route === 'reports' || route === 'report') return this.reportRevision + this.taskRevision + this.inboxRevision
    if (route === 'search') return this.revision + this.taskRevision + this.inboxRevision + this.reportRevision
    if (route === 'me' || route === 'account' || route === 'settings') return this.personalRevision
    if (route === 'threads' || route === 'thread') return this.taskRevision + this.inboxRevision
    if (route === 'memory') return this.personalRevision + this.taskRevision
    return this.taskRevision
  }

  private initialTab(): string {
    const restored = device.lastTab()
    if (tabs.includes(restored)) return restored
    const stored = AppStorage.get<string>('vital.lastTab') || ''
    return tabs.includes(stored) ? stored : 'today'
  }

  private stopOfflineReconnect(): void {
    if (this.reconnectTimer !== -1) {
      clearInterval(this.reconnectTimer)
      this.reconnectTimer = -1
    }
  }

  private startOfflineReconnect(): void {
    this.stopOfflineReconnect()
    if (!this.offlineSession || !this.foreground) return
    this.reconnectTimer = setInterval(() => {
      this.reconnectOffline()
    }, 10000)
  }

  private resetTabs(): void {
    this.pageRevisions.clear()
    this.sessionEpoch++
    this.tabStacks = {}
    this.mountedTabs = []
    this.activeTab = 'today'
    taskWrites.reset()
    api.clearSharedCache()
  }

  private ensureOwnerSession(): void {
    const owner = str(api.user, 'id')
    if (owner && this.currentOwner && this.currentOwner !== owner) {
      this.resetTabs()
    }
    if (owner) {
      this.currentOwner = owner
      const context = this.getUIContext().getHostContext()
      if (context) openDrafts(context.filesDir, owner)
    }
  }

  private stackForTab(tab: string): Page[] {
    const existing = this.tabStacks[tab]
    if (existing && existing.length > 0) return existing
    return [new Page(tab)]
  }

  private saveRecoverySnapshot(): void {
    if (this.state !== 'ready' || !this.stack.length) return
    const rootRoute = this.stack[0].route
    if (!tabs.includes(rootRoute)) return
    const entries: RecoveryPageEntry[] = []
    for (let i = 0; i < this.stack.length && entries.length < 5; i++) {
      const page = this.stack[i]
      if (!Object.keys(titles).includes(page.route)) continue
      // Never copy incoming capture text, URLs or draft bodies into continuation data.
      entries.push({ route: page.route, id: page.route === 'capture' ? '' : page.id.slice(0, 128) })
    }
    if (!entries.length) return
    const snapshot: RecoverySnapshot = {
      version: 1,
      tab: rootRoute,
      stack: entries,
      reportPeriod: ['daily', 'weekly', 'monthly'].includes(this.reportPeriod) ? this.reportPeriod : '',
      reportDate: /^\d{4}-\d{2}-\d{2}$/.test(this.reportDate) ? this.reportDate : ''
    }
    try {
      const encoded = JSON.stringify(snapshot)
      if (encoded.length <= 16384) {
        AppStorage.setOrCreate('vital.recoverySnapshot', encoded)
      }
    } catch (e) {
      vLog.warn('Index', 'saveRecoverySnapshot failed', e as Error)
    }
  }

  private consumeRecoveredStack(): Page[] | null {
    let raw: Object | undefined = undefined
    try {
      raw = AppStorage.get<Object>('vital.recoveredState')
      AppStorage.setOrCreate('vital.recoveredState', '')
    } catch {
      return null
    }
    if (raw === undefined || raw === null || raw === '') return null
    let parsed: Obj | null = null
    try {
      if (typeof raw === 'string') {
        const decoded: Object | null = JSON.parse(raw)
        if (decoded !== null && typeof decoded === 'object' && !Array.isArray(decoded)) {
          parsed = decoded as Obj
        }
      } else if (typeof raw === 'object' && !Array.isArray(raw)) {
        parsed = raw as Obj
      }
    } catch {
      return null
    }
    if (!parsed) return null
    const period = str(parsed, 'reportPeriod')
    if (['daily', 'weekly', 'monthly'].includes(period)) this.reportPeriod = period
    const reportDate = str(parsed, 'reportDate')
    if (/^\d{4}-\d{2}-\d{2}$/.test(reportDate)) this.reportDate = reportDate
    const stackRaw = parsed['stack']
    const recovered: Page[] = []
    if (Array.isArray(stackRaw)) {
      for (let i = 0; i < stackRaw.length && recovered.length < 5; i++) {
        const item = stackRaw[i] as Obj
        if (!item || typeof item !== 'object' || Array.isArray(item)) continue
        const route = str(item, 'route')
        const id = str(item, 'id')
        if (id.length > 128) continue
        if (recovered.length === 0) {
          if (!tabs.includes(route)) return null
          recovered.push(new Page(route, id, ++this.seq))
        } else {
          if (tabs.includes(route) || !Object.keys(titles).includes(route)) continue
          if (route === 'capture' && id) continue
          if (!id && (route === 'task' || route === 'capture') && !hasLocalDraft(recovered[0].route, route)) continue
          recovered.push(new Page(route, id, ++this.seq))
        }
      }
    }
    if (recovered.length > 0) return recovered
    const tab = str(parsed, 'tab')
    if (tabs.includes(tab)) return [new Page(tab, '', ++this.seq)]
    return null
  }

  private enterOffline(cached: Obj): void {
    api.user = cached
    this.ensureOwnerSession()
    this.cachedOfflineUser = cached
    this.offlineSession = true
    this.offline = true
    this.error = ''
    this.state = 'ready'
    const recovered = !this.pending && !this.widgetAction && !this.hasPendingNativeAction() ? this.consumeRecoveredStack() : null
    this.display(recovered ?? [new Page(this.initialTab(), '', ++this.seq)])
    this.follow()
    this.followWidget()
    this.startOfflineReconnect()
  }

  private async reconnectOffline(): Promise<void> {
    if (!this.offlineSession || this.reconnecting) return
    this.reconnecting = true
    try {
      if (await api.restore()) {
        this.ensureOwnerSession()
        this.offlineSession = false
        this.cachedOfflineUser = null
        this.offline = false
        this.stopOfflineReconnect()
        device.cacheUserProfile(api.user)
        if (this.foreground) {
          sync.start()
          device.start()
          this.syncWidgets()
        }
        this.scheduleRefresh('all')
        this.follow()
        this.followWidget()
        vToast.success('已恢复在线连接')
      }
    } catch (e) {
      vLog.warn('Index', 'offline reconnect failed', e as Error)
    } finally {
      this.reconnecting = false
    }
  }

  async restore(): Promise<void> {
    if (!device.privacyAccepted()) {
      this.state = 'privacy'
      return
    }
    startDiagnostics()
    this.state = 'boot'
    this.error = ''
    this.cachedOfflineUser = null
    try {
      if (await api.restore()) {
        this.offlineSession = false
        this.offline = false
        device.cacheUserProfile(api.user)
        this.ready(this.initialTab())
      } else {
        device.clearCachedUserProfile()
        const context = this.getUIContext().getHostContext()
        if (context) clearWidgets(context).catch(() => {})
        this.state = 'login'
      }
    } catch (err) {
      if (this.state !== 'login') {
        const isNetwork = err instanceof ApiError && (err.status === 0 || err.code === 'NETWORK_ERROR')
        const cached = isNetwork ? device.readCachedUserProfile() : null
        if (cached) {
          this.cachedOfflineUser = cached
          this.enterOffline(cached)
          return
        }
        this.error = (err as Error).message
      }
    }
  }

  private enter(): void {
    this.ensureOwnerSession()
    this.offlineSession = false
    this.cachedOfflineUser = null
    this.stopOfflineReconnect()
    device.cacheUserProfile(api.user)
    if (!this.pending && !this.hasPendingNativeAction() && showWelcome(api.user)) this.state = 'welcome'
    else this.ready('today')
  }

  private ready(route: string, id: string = ''): void {
    this.ensureOwnerSession()
    this.state = 'ready'
    this.offlineSession = false
    this.stopOfflineReconnect()
    const recovered = !id && !this.pending && !this.widgetAction && !this.hasPendingNativeAction() ? this.consumeRecoveredStack() : null
    if (id || this.pending || this.widgetAction || this.hasPendingNativeAction()) {
      try { AppStorage.setOrCreate('vital.recoveredState', '') } catch {}
    }
    this.display(recovered ?? [new Page(route, id, ++this.seq)])
    this.follow()
    this.followWidget()
    this.consumeNativeAction()
    if (this.foreground) {
      sync.start()
      device.start()
      this.syncWidgets()
    }
  }

  private guest(explicitLogout: boolean = false): void {
    clearTimeout(this.refreshTimer)
    this.refreshTimer = -1
    this.pendingScopes.clear()
    this.stopOfflineReconnect()
    this.offlineSession = false
    this.cachedOfflineUser = null
    closeDrafts(explicitLogout)
    this.currentOwner = ''
    this.resetTabs()
    try {
      AppStorage.setOrCreate('vital.recoverySnapshot', '')
      AppStorage.setOrCreate('vital.recoveredState', '')
    } catch {}
    sync.stop(true)
    readerSpeech.release().catch(() => {})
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
    if (explicitLogout) {
      this.pending = ''
      this.widgetAction = ''
    }
    if (explicitLogout) {
      this.pendingNativeAction = null
      try {
        AppStorage.setOrCreate('vital.nativeAction', '')
        AppStorage.setOrCreate('vital.sharedDraft', '')
      } catch {}
    }
    this.offline = false
    this.error = ''
    this.stack = [new Page('today', '', ++this.seq)]
    this.activeTab = 'today'
    this.reflow()
  }

  onPageShow(): void {
    this.foreground = true
    AppStorage.setOrCreate('vital_foreground', true)
    updateForeground(true)
    clearTimeout(this.updateTimer)
    this.updateTimer = setTimeout(() => {
      if (!device.privacyAccepted()) return
      const context = this.getUIContext().getHostContext()
      if (context && this.foreground && !this.quickOpen) checkUpdates(context as common.UIAbilityContext, false)
    }, 1000)
    if (this.state !== 'ready') return
    if (this.offlineSession) {
      this.startOfflineReconnect()
      this.reconnectOffline()
      return
    }
    sync.start()
    device.start()
    this.scheduleRefresh('all')
  }

  onPageHide(): void {
    this.saveRecoverySnapshot()
    this.foreground = false
    AppStorage.setOrCreate('vital_foreground', false)
    clearTimeout(this.updateTimer)
    this.updateTimer = -1
    clearTimeout(this.refreshTimer)
    this.refreshTimer = -1
    this.pendingScopes.clear()
    this.stopOfflineReconnect()
    updateForeground(false)
    guard.flushAll()
    sync.stop()
    device.stop()
  }

  aboutToDisappear(): void {
    this.onPageHide()
    stopDiagnostics()
    readerSpeech.release().catch(() => {})
    clearTimeout(this.refreshTimer)
    this.refreshTimer = -1
    this.offChange()
    this.offExpired()
    this.offStatus()
    this.offChange = () => {}
    this.offExpired = () => {}
    this.offStatus = () => {}
  }

  private hasPendingNativeAction(): boolean {
    if (this.pendingNativeAction !== null) return true
    if (this.nativeActionRaw && this.nativeActionRaw.trim()) return true
    try {
      const raw = AppStorage.get<string>('vital.nativeAction')
      return typeof raw === 'string' && raw.trim().length > 0
    } catch {
      return false
    }
  }

  private parseNativeAction(raw: string): NativeAction | null {
    if (!raw || !raw.trim()) return null
    try {
      const decoded: Object | null = JSON.parse(raw)
      if (decoded === null || typeof decoded !== 'object' || Array.isArray(decoded)) return null
      const data = decoded as Obj
      const kind = str(data, 'kind').trim()
      let action: NativeAction | null = null
      if (kind === 'quick') action = { kind: 'quick' }
      else if (kind === 'capture') action = { kind: 'capture' }
      else if (kind === 'report') action = { kind: 'report' }
      else if (kind === 'energy') action = { kind: 'energy' }
      else if (kind === 'today') action = { kind: 'today' }
      else if (kind === 'habits') action = { kind: 'habits' }
      else if (kind === 'task') action = { kind: 'task' }
      else if (kind === 'search') action = { kind: 'search' }
      if (!action) return null
      const title = str(data, 'title').trim()
      const id = str(data, 'id').trim()
      const url = str(data, 'url').trim()
      const text = str(data, 'text').trim()
      if (title) action.title = title.slice(0, 500)
      if (id) action.id = id.slice(0, 128)
      if (url) action.url = url.slice(0, 2048)
      if (text) action.text = text.slice(0, 20000)
      return action
    } catch (e) {
      vLog.warn('Index', 'parseNativeAction failed', e as Error)
      return null
    }
  }

  private clearNativeActionStorage(): void {
    try {
      AppStorage.setOrCreate('vital.nativeAction', '')
    } catch {}
  }

  private openInTab(tab: string, route: string = '', id: string = ''): void {
    if (!route || route === tab) {
      this.open(this.stack[0], tab, id)
      return
    }
    if (this.activeTab === tab) {
      this.open(this.stack[0], route, id)
      return
    }
    const baseStack = this.stackForTab(tab)
    const root = baseStack[0].route === tab ? baseStack[0] : new Page(tab, '', ++this.seq)
    const next = navigate([root], root, route, id, ++this.seq)
    this.switchTab(next)
  }

  private applyNativeAction(action: NativeAction): void {
    if (action.kind === 'quick') {
      this.openQuick(action.title ?? '')
      return
    }
    this.quickOpen = false
    if (action.kind === 'capture') {
      const draft: SharedDraft = {
        url: (action.url ?? '').trim(),
        text: (action.text ?? '').trim(),
        title: (action.title ?? '').trim()
      }
      if (draft.url || draft.text || draft.title) {
        try {
          AppStorage.setOrCreate('vital.sharedDraft', JSON.stringify(draft))
        } catch (e) {
          vLog.warn('Index', 'persist sharedDraft failed', e as Error)
        }
      }
      this.openInTab('inbox', 'capture', draft.url || draft.text)
      return
    }
    if (action.kind === 'report') {
      const targetId = (action.id ?? '').trim()
      if (targetId && targetId !== 'daily' && targetId !== 'weekly' && targetId !== 'monthly' &&
        /^[A-Za-z0-9_-]{1,128}$/.test(targetId)) {
        this.openInTab('reports', 'report', targetId)
        return
      }
      const period = targetId === 'weekly' || targetId === 'monthly' ? targetId : 'daily'
      this.reportPeriod = period
      this.reportDate = ''
      this.switchTab([new Page('reports', period, ++this.seq)])
      return
    }
    if (action.kind === 'energy') {
      this.openInTab('me', 'energy')
      return
    }
    if (action.kind === 'habits') {
      this.openInTab('me', 'habits')
      return
    }
    if (action.kind === 'today') {
      this.openInTab('today')
      return
    }
    if (action.kind === 'search') {
      this.open(this.top(), 'search')
      return
    }
    if (action.kind === 'task') {
      const taskId = (action.id ?? '').trim()
      if (taskId && /^[A-Za-z0-9_-]{1,128}$/.test(taskId)) {
        this.open(this.stack[0], 'task', taskId)
      } else {
        this.open(this.stack[0], 'task', '')
      }
    }
  }

  private consumeNativeAction(): void {
    let raw = this.nativeActionRaw
    if (!raw) {
      try {
        raw = AppStorage.get<string>('vital.nativeAction') || ''
      } catch {
        raw = ''
      }
    }
    if (raw && raw.trim()) {
      const parsed = this.parseNativeAction(raw)
      this.clearNativeActionStorage()
      if (parsed) {
        this.pendingNativeAction = parsed
      }
    }
    if (this.state !== 'ready' || this.navigating || !this.pendingNativeAction) return
    const action = this.pendingNativeAction
    this.pendingNativeAction = null
    this.applyNativeAction(action)
  }

  private follow(): void {
    if (this.state !== 'ready' || this.navigating) return
    if (this.pending && !this.quickOpen) {
      const target = pushTarget(this.pending)
      this.pending = ''
      if (target) {
        this.open(this.stack[0], target.route, target.id)
        return
      }
    }
    this.consumeNativeAction()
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
    if (!pages.length) return
    const nextTab = pages[0].route
    if (this.stack.length > 0 && this.stack[0].route !== 'me' && nextTab === 'me') {
      this.previousTab = this.stack[0]
    }
    this.activeTab = nextTab
    this.stack = pages
    if (tabs.includes(nextTab)) {
      const nextMap: Record<string, Page[]> = {}
      for (const key of Object.keys(this.tabStacks)) {
        nextMap[key] = this.tabStacks[key]
      }
      for (const old of this.stackForTab(nextTab)) {
        if (!pages.some((item: Page) => item.key === old.key)) this.pageRevisions.delete(old.key)
      }
      nextMap[nextTab] = pages
      this.tabStacks = nextMap
      if (!this.mountedTabs.includes(nextTab)) {
        this.mountedTabs = this.mountedTabs.concat([nextTab])
      }
    }
    if (this.state === 'ready' && tabs.includes(nextTab)) {
      device.saveLastTab(nextTab)
      AppStorage.setOrCreate('vital.lastTab', nextTab)
      this.saveRecoverySnapshot()
    }
    this.reflow()
  }

  private reflow(): void {
    this.layout = new PaneLayout(this.widthVp, this.stack.length > 1, this.crease)
  }

  private switchTab(target: Page[]): void {
    if (this.navigating || this.state !== 'ready' || target.length < 1) return
    guard.flushAll().catch(() => {})
    this.display(target)
    this.follow()
    this.followWidget()
  }

  private async change(next: Page[], reselectSettings: boolean = false): Promise<void> {
    if (this.navigating || this.state !== 'ready' || next.length < 1) return
    this.navigating = true
    const owner = str(api.user, 'id')
    try {
      for (let i = this.stack.length - 1; i >= 0; i--) {
        const item = this.stack[i]
        if (next.some((page: Page) => page.key === item.key)) break
        if (!(await guard.allow(item.route, item.id, item.key))) return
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
    if (tabs.includes(route)) {
      if (route === this.activeTab) {
        if (this.stack.length === 1 && this.stack[0].id === id) return
        const next = navigate(this.stack, from, route, id, ++this.seq)
        this.change(next)
        return
      }
      const kept = this.tabStacks[route]
      if (kept && kept.length > 0 && (!id || kept[0].id === id)) {
        this.switchTab(kept)
        return
      }
      this.switchTab([new Page(route, id, ++this.seq)])
      return
    }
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

  private top(stack: Page[] = this.stack): Page {
    return stack.length > 0 ? stack[stack.length - 1] : new Page('today')
  }

  private pop(): void {
    if (this.stack.length > 1) {
      this.back(this.stack[this.stack.length - 1])
    }
  }

  private openQuick(initialTitle: string = ''): void {
    if (this.state !== 'ready' || this.quickBusy || this.navigating) return
    if (initialTitle && initialTitle.trim()) {
      this.quickText = initialTitle.trim().slice(0, 500)
    }
    this.quick()
  }

  private shortcutTab(route: string): void {
    if (this.state !== 'ready' || this.navigating) return
    if (this.quickOpen && !this.quickBusy) this.quickOpen = false
    this.open(this.stack[0], route)
  }

  private handleEscape(): void {
    if (this.state !== 'ready') return
    if (this.quickOpen) {
      if (!this.quickBusy) this.quickOpen = false
      return
    }
    if (this.stack.length > 1) {
      this.pop()
    }
  }

  private isHoverSplit(): boolean {
    if (this.top().route === 'article') return false
    return this.hover.active && this.hover.topHeight >= 160 && this.hover.creaseHeight > 0 && this.hover.bottomHeight >= 160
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
      .id(this.activeTab === page.route ? 'tab-me' : 'tab-me-bg-' + page.route).onClick(() => this.open(page, 'me'))
  }

  private todayCaption(): string {
    const stamp = todayIn(str(api.user, 'timezone', 'UTC'))
    return Number(stamp.slice(5, 7)) + '月' + Number(stamp.slice(8)) + '日 · 周' +
      WEEK[new Date(stamp + 'T00:00Z').getUTCDay()]
  }

  private hasIntegratedNav(route: string): boolean {
    return ['todos', 'schedule', 'task', 'article', 'capture', 'report'].includes(route)
  }

  private paneWidth(tab: string, page: Page): number {
    return this.layout.widthFor(this.stackForTab(tab), page)
  }

  private paneActive(tab: string, page: Page): boolean {
    return this.foreground && this.activeTab === tab && this.paneWidth(tab, page) > 0
  }

  // Freeze the revision delivered to a retained pane. On reveal the latest
  // revision crosses the prop boundary once, regardless of missed invalidations.
  private paneRevision(tab: string, page: Page): number {
    if (!this.paneActive(tab, page)) return this.pageRevisions.get(page.key) ?? 0
    const next = this.revisionFor(page.route)
    this.pageRevisions.set(page.key, next)
    return next
  }

  private paneGap(tab: string, page: Page): number {
    const stack = this.stackForTab(tab)
    return page.key === stack[Math.max(0, stack.length - 2)].key ? this.layout.gap : 0
  }

  // ForEach keeps the list mounted. Pass only stable identities to the builder:
  // a stack passed by value would leave that list full-width after opening a detail.
  @Builder
  pane(page: Page, tab: string) {
    Column() {
      if (!this.hasIntegratedNav(page.route)) {
        Row() {
          if (page.route !== tab) {
            this.tool($r('sys.symbol.chevron_left'), '返回', () => this.back(page))
          } else if (page.route === 'me' && !this.layout.rail) {
            this.tool($r('sys.symbol.chevron_left'), '返回', () => this.open(page, this.previousTab.route, this.previousTab.id))
          }
          Row({ space: VSpace.sm }) {
            Text(titles[page.route])
              .fontColor($r('app.color.ink')).fontSize(page.route === tab ? VType.hero : VType.section)
              .fontWeight(page.route === tab ? FontWeight.Bold : FontWeight.Medium)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            if (page.route === tab && page.route === 'today' && this.paneWidth(tab, page) >= 310) {
              Text(this.todayCaption()).fontSize(VType.control).fontColor($r('app.color.subtle'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            }
          }.layoutWeight(1).alignItems(VerticalAlign.Bottom)
          if (page.route === tab) {
            if (page.route === 'inbox') {
              VAction({ mode: 'choice', active: true, label: '采集', tap: () => this.open(page, 'capture') })
            }
            this.tool($r('sys.symbol.magnifyingglass'), '搜索', () => this.open(page, 'search'))
            if (!quickTabs.includes(page.route)) {
              this.tool($r('sys.symbol.plus'), '新建任务', () => this.open(page, 'task'))
            } else {
              VIconButton({ glyph: $r('sys.symbol.plus'), label: '快速新建任务', tap: () => this.quick() })
                .id(this.activeTab === tab ? 'quick-add' : 'quick-add-bg-' + page.route)
            }
            if (!this.layout.rail && page.route !== 'me') {
              this.avatar(page)
            }
          }
        }.constraintSize({ minHeight: VSize.nav }).width('100%')
          .padding({ left: page.route === tab && (this.layout.rail || page.route !== 'me') ? VSpace.lg : 0,
            right: VSpace.xs })
        if (page.route !== tab) {
          Divider().strokeWidth(0.5).color($r('app.color.line'))
        }
      }
      Column() {
        if (['today', 'todos', 'schedule', 'task'].includes(page.route)) {
          Tasks({ route: page.route, entityId: page.id, initialTitle: page.initialTitle,
            pageKey: page.key, draftTab: tab, selectedKey: this.top(this.stackForTab(tab)).key,
            paneActive: this.paneActive(tab, page), revision: this.paneRevision(tab, page),
            initialList: page.route === 'task' ? page.initialList : '',
            initialDay: page.route === 'task' ? page.initialDay : '',
            showProfile: !this.layout.rail && page.route === tab,
            onDraftContext: (list: string, day: string) => {
              page.initialList = list
              page.initialDay = day
            },
            selectedId: this.top(this.stackForTab(tab)).id,
            paneWidth: this.paneWidth(tab, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (['inbox', 'capture', 'article', 'reports', 'report', 'search'].includes(page.route)) {
          Library({ route: page.route, entityId: page.id, pageKey: page.key, draftTab: tab,
            paneActive: this.paneActive(tab, page), revision: this.paneRevision(tab, page),
            reportPeriod: this.reportPeriod, reportDate: this.reportDate,
            rememberReport: (period: string, at: string) => {
              this.reportPeriod = period
              this.reportDate = at
              this.saveRecoverySnapshot()
            },
            selectedId: this.top(this.stackForTab(tab)).id,
            paneWidth: this.paneWidth(tab, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        } else if (page.route === 'me' || page.route === 'account') {
          Account({ route: page.route, pageKey: page.key, revision: this.paneRevision(tab, page),
            go: (route: string, id: string) => this.open(page, route, id) })
        } else {
          Personal({ route: page.route, entityId: page.id, pageKey: page.key, paneActive: this.paneActive(tab, page),
            revision: this.paneRevision(tab, page), selectionRevision: this.selectionRevision,
            paneWidth: this.paneWidth(tab, page),
            go: (route: string, id: string) => this.open(page, route, id), back: () => this.back(page) })
        }
      }.layoutWeight(1).width('100%').constraintSize({ maxWidth: page.route === 'schedule' ? 1440 : 940 })
    }.width(this.paneWidth(tab, page)).height('100%').clip(true)
      .id(this.activeTab === tab ? 'page-' + page.route : 'page-bg-' + tab + '-' + page.route)
      .margin({ right: this.paneGap(tab, page) })
      .border({ width: { left: page.route !== tab && this.layout.side > 0 && !this.layout.gap ? 0.5 : 0 },
        color: $r('app.color.line') })
      .visibility(this.paneWidth(tab, page) > 0 ? Visibility.Visible : Visibility.None)
      .backgroundColor(page.route === tab ? $r('app.color.canvas') : $r('app.color.surface'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  workspace() {
    Column() {
      if (this.offline) {
        Text(this.offlineSession ? '当前处于离线模式，点此重连' : '同步暂停，点此重试').width('100%').constraintSize({ minHeight: VSize.denseHit })
          .textAlign(TextAlign.Center).fontColor($r('app.color.danger')).fontSize(VType.control).onClick(() => {
            if (this.offlineSession) this.reconnectOffline()
            else sync.pull()
          })
      }
      Row() {
        if (this.layout.rail > 0) {
          VNavigation({ current: this.activeTab, rail: this.layout.rail,
            choose: (route: string) => this.open(this.stack[0], route) })
        }
        // Keep visited top-level tabs mounted in one Stack so switching tabs preserves scroll and state.
        Stack({ alignContent: Alignment.TopStart }) {
          ForEach(this.mountedTabs, (tab: string) => {
            Row() {
              ForEach(this.stackForTab(tab), (page: Page) => {
                this.pane(page, tab)
              }, (page: Page) => page.key.toString())
            }.width('100%').height('100%')
              .visibility(this.activeTab === tab ? Visibility.Visible : Visibility.None)
          }, (tab: string) => tab + ':' + this.sessionEpoch)
        }.layoutWeight(1).height('100%')
        if (this.stack.length === 1 && this.layout.side > 0) {
          Column() {
            Companion({ revision: this.taskRevision,
              go: (route: string, id: string) => this.open(this.stack[0], route, id) })
          }.width(this.layout.side).height('100%')
        }
      }.layoutWeight(1).width('100%')
      if (this.isHoverSplit()) {
        Row().width('100%').height(this.hover.creaseHeight).backgroundColor($r('app.color.canvas'))
        Column({ space: VSpace.sm }) {
          Row({ space: VSpace.md }) {
            if (this.stack.length > 1) {
              VAction({ label: '返回', mode: 'secondary', tap: () => { this.pop() } })
            }
            VAction({ label: '快速新建', mode: 'primary', tap: () => { this.openQuick() } })
            VAction({ label: '搜索', mode: 'secondary', tap: () => { this.open(this.top(), 'search') } })
          }.width('100%').justifyContent(FlexAlign.Center).padding({ top: VSpace.md, left: VSpace.lg, right: VSpace.lg })
          Blank()
          if (!this.layout.rail && !this.keyboard) {
            VNavigation({ current: this.activeTab, main: this.layout.main, side: this.layout.side, gap: this.layout.gap,
              choose: (route: string) => this.open(this.stack[0], route) })
          }
        }.width('100%').height(this.hover.bottomHeight).backgroundColor($r('app.color.surface'))
      } else if (!this.layout.rail && !(this.hover.active && this.top().route === 'article') &&
        (this.stack.length === 1 || this.layout.side > 0) && !this.keyboard) {
        VNavigation({ current: this.activeTab, main: this.layout.main, side: this.layout.side, gap: this.layout.gap,
          choose: (route: string) => this.open(this.stack[0], route) })
      }
    }
    .width('100%')
    .height('100%')
    .keyboardShortcut('n', [ModifierKey.CTRL], () => { this.openQuick() })
    .keyboardShortcut('k', [ModifierKey.CTRL], () => {
      if (this.state !== 'ready') return
      this.quickOpen = false
      this.open(this.top(), 'search')
    })
    .keyboardShortcut('1', [ModifierKey.CTRL], () => { this.shortcutTab('today') })
    .keyboardShortcut('2', [ModifierKey.CTRL], () => { this.shortcutTab('todos') })
    .keyboardShortcut('3', [ModifierKey.CTRL], () => { this.shortcutTab('schedule') })
    .keyboardShortcut('4', [ModifierKey.CTRL], () => { this.shortcutTab('inbox') })
    .keyboardShortcut('5', [ModifierKey.CTRL], () => { this.shortcutTab('reports') })
    .keyboardShortcut(FunctionKey.ESC, [], () => { this.handleEscape() })
  }

  build() {
    Stack() {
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
              if (this.cachedOfflineUser) {
                VAction({ label: '离线浏览', mode: 'secondary', tap: () => {
                  if (this.cachedOfflineUser) this.enterOffline(this.cachedOfflineUser)
                } })
              }
              VAction({ label: '退出当前账号', danger: true,
                tap: () => { api.logout().catch((err: Error) => this.toast(err.message, true)) } })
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
      VToastHost()
    }.width('100%').height('100%')
  }
}
