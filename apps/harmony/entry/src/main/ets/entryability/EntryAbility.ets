import { flushDrafts } from '../core/Drafts'
import { callbackPrefix } from '../core/LoginAttempt'
import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit'
import { display, window } from '@kit.ArkUI'
import { pushService } from '@kit.PushKit'
import { systemShare } from '@kit.ShareKit'
import { device } from '../core/Device'
import { vLog } from '../core/Log'
import {
  buildHoverState,
  emptyHover,
  HoverState,
  mergeSharedDrafts,
  NativeAction,
  parseContinuePayload,
  parseSharedRecord,
  parseShortcutAction,
  SharedDraft
} from '../core/NativeBridge'
import { FoldGap } from '../core/Workspace'

const MAX_STATE_BYTES: number = 16384

export default class EntryAbility extends UIAbility {
  private main?: window.Window
  private observingToken: boolean = false
  private foldStatus: number = display.FoldStatus.FOLD_STATUS_UNKNOWN
  private offPushInterest: () => void = () => {}
  private readonly tokenChanged = (token: string): void => { device.tokenUpdated(token) }
  private readonly keyboardChanged = (height: number): void => {
    AppStorage.setOrCreate('vital.keyboard', height > 0)
  }
  private readonly foldChanged = (status: display.FoldStatus): void => {
    this.foldStatus = status
    this.readCrease()
  }

  private readonly readCrease = (): void => {
    let gap = new FoldGap()
    let hover: HoverState = emptyHover()
    try {
      if (!this.main) return
      const properties = this.main.getWindowProperties()
      const rect = properties.windowRect
      const displayRegion = display.getCurrentFoldCreaseRegion()
      if (displayRegion && displayRegion.displayId === properties.displayId) {
        const unit = this.main.getUIContext()
        for (const crease of displayRegion.creaseRects) {
          if (crease.width < crease.height) {
            if (crease.top >= rect.top + rect.height || crease.top + crease.height <= rect.top) continue
            const candidate = new FoldGap(unit.px2vp(crease.left - rect.left),
              unit.px2vp(crease.width), unit.px2vp(rect.width))
            if (candidate.width > 0 && (!gap.width || Math.abs(candidate.left - candidate.width / 2) <
              Math.abs(gap.left - gap.width / 2))) gap = candidate
          } else if (crease.width > crease.height) {
            if (crease.left >= rect.left + rect.width || crease.left + crease.width <= rect.left) continue
            const candidateHover = buildHoverState(
              this.foldStatus,
              unit.px2vp(crease.top - rect.top),
              unit.px2vp(crease.height),
              unit.px2vp(rect.height),
              true
            )
            if (candidateHover.active) hover = candidateHover
          }
        }
      }
    } catch (e) {
      vLog.warn('EntryAbility', 'readCrease failed', e as Error)
    }
    AppStorage.setOrCreate('vital.crease', gap)
    AppStorage.setOrCreate('vital.hover', hover)
  }

  private observeToken(enabled: boolean): void {
    if (this.observingToken === enabled) return
    try {
      if (enabled) pushService.on('tokenUpdate', this, this.tokenChanged)
      else pushService.off('tokenUpdate', this.tokenChanged)
      this.observingToken = enabled
    } catch (e) {
      vLog.warn('EntryAbility', 'observeToken failed', e as Error)
    }
  }

  private restoreSavedState(want: Want): void {
    const raw = want?.parameters?.['vital_state']
    if (typeof raw !== 'string' || !raw.trim() || raw.length > MAX_STATE_BYTES) return
    try {
      const parsed: Object | null = JSON.parse(raw)
      if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
        AppStorage.setOrCreate('vital.recoveredState', parsed as Record<string, Object>)
      }
    } catch (e) {
      vLog.warn('EntryAbility', 'restoreSavedState parse failed', e as Error)
    }
  }

  private applySharedDraft(draft: SharedDraft | null): void {
    if (!draft) return
    AppStorage.setOrCreate('vital.sharedDraft', JSON.stringify(draft))
    const action: NativeAction = {
      kind: 'capture',
      url: draft.url,
      text: draft.text,
      title: draft.title
    }
    AppStorage.setOrCreate('vital.nativeAction', JSON.stringify(action))
  }

  private extractFallbackShare(want: Want): SharedDraft | null {
    const params = want.parameters
    let content: string = ''
    let title: string = ''
    let desc: string = ''
    if (params) {
      const contentKeys: string[] = ['text', 'content', 'url', 'uri']
      for (let i = 0; i < contentKeys.length && !content; i++) {
        const val = params[contentKeys[i]]
        if (typeof val === 'string' && val.trim()) content = val
      }
      const titleVal = params['title'] ?? params['subject']
      if (typeof titleVal === 'string') title = titleVal
      const descVal = params['description']
      if (typeof descVal === 'string') desc = descVal
    }
    if (!content && want.uri) content = want.uri
    return parseSharedRecord('', content, title, desc)
  }

  private async receiveSharedData(want: Want): Promise<void> {
    const drafts: Array<SharedDraft | null> = []
    try {
      const sharedData = await systemShare.getSharedData(want)
      const records = sharedData.getRecords()
      for (let i = 0; i < records.length; i++) {
        const record = records[i]
        const rawContent = record.content || record.uri || ''
        drafts.push(parseSharedRecord(record.utd || '', rawContent, record.title, record.description))
      }
    } catch (e) {
      vLog.warn('EntryAbility', 'getSharedData failed, using want fallback', e as Error)
    }
    let merged = mergeSharedDrafts(drafts)
    if (!merged) {
      merged = this.extractFallbackShare(want)
    }
    this.applySharedDraft(merged)
  }

  onCreate(want: Want): void {
    try {
      this.context.setRestoreEnabled(true)
    } catch (e) {
      vLog.warn('EntryAbility', 'setRestoreEnabled failed', e as Error)
    }
    this.restoreSavedState(want)
    device.init(this.context)
    AppStorage.setOrCreate('vital.lastTab', device.lastTab())
    AppStorage.setOrCreate('vital.dark', this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
    this.offPushInterest()
    this.offPushInterest = device.addPushInterestListener((enabled: boolean) => this.observeToken(enabled))
    this.receive(want)
  }

  onSaveState(reason: AbilityConstant.StateType, wantParam: Record<string, Object>): AbilityConstant.OnSaveResult {
    flushDrafts()
    try {
      const snapshot = AppStorage.get<Object>('vital.recoverySnapshot')
      if (snapshot !== undefined && snapshot !== null) {
        const serialized = typeof snapshot === 'string' ? snapshot : JSON.stringify(snapshot)
        if (serialized && serialized.length <= MAX_STATE_BYTES) {
          wantParam['vital_state'] = serialized
        }
      }
    } catch (e) {
      vLog.warn('EntryAbility', 'onSaveState failed for reason ' + String(reason), e as Error)
    }
    return AbilityConstant.OnSaveResult.ALL_AGREE
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    try {
      if (!device.privacyAccepted()) {
        return AbilityConstant.OnContinueResult.REJECT
      }
      const snapshot = AppStorage.get<Object>('vital.recoverySnapshot')
      const payload = parseContinuePayload(snapshot)
      if (!payload) {
        return AbilityConstant.OnContinueResult.REJECT
      }
      wantParam['vital_continue'] = payload
      return AbilityConstant.OnContinueResult.AGREE
    } catch (e) {
      vLog.warn('EntryAbility', 'onContinue failed', e as Error)
      return AbilityConstant.OnContinueResult.REJECT
    }
  }

  onDestroy(): void {
    this.unbindWindow()
    this.offPushInterest()
    this.offPushInterest = () => {}
    this.observeToken(false)
  }

  onNewWant(want: Want): void {
    this.receive(want)
  }

  private receive(want: Want): void {
    if (want.uri?.startsWith(callbackPrefix)) {
      AppStorage.setOrCreate('oidc.return', want.uri)
      return
    }
    const continued = parseContinuePayload(want.parameters?.['vital_continue'])
    if (continued) {
      AppStorage.setOrCreate('vital.recoveredState', continued)
    }
    if (want.action === 'ohos.want.action.sendData') {
      this.receiveSharedData(want).catch((e: Error) => {
        vLog.warn('EntryAbility', 'receiveSharedData failed', e)
      })
      return
    }
    const shortcutKey = want.parameters?.['shortCutKey']
    if (typeof shortcutKey === 'string' && shortcutKey.trim()) {
      const action = parseShortcutAction(shortcutKey)
      if (action) {
        AppStorage.setOrCreate('vital.nativeAction', JSON.stringify(action))
      }
    }
    if (want.uri) AppStorage.setOrCreate('vital.link', want.uri)
    const rawParams = want.parameters?.['params']
    if (typeof rawParams === 'string' && rawParams.trim()) {
      AppStorage.setOrCreate('vital.widget', rawParams)
    }
  }

  // Leave layout in ArkUI's safe area. Only surface colors extend under the bars.
  private async styleStatusBar(mode?: ConfigurationConstant.ColorMode): Promise<void> {
    const main = this.main
    if (!main) return
    const dark = mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
    try {
      await main.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFFFF' : '#FF000000'
      })
    } catch (e) {
      vLog.warn('EntryAbility', 'styleStatusBar failed', e as Error)
    }
  }

  onConfigurationUpdate(config: Configuration): void {
    if (config.colorMode !== undefined) {
      this.styleStatusBar(config.colorMode)
      AppStorage.setOrCreate('vital.dark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
    }
  }

  private unbindWindow(): void {
    try { this.main?.off('keyboardHeightChange', this.keyboardChanged) } catch {}
    try { display.off('foldDisplayModeChange', this.readCrease) } catch {}
    try { display.off('foldStatusChange', this.foldChanged) } catch {}
    try { this.main?.off('windowRectChange', this.readCrease) } catch {}
    this.main = undefined
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    if (this.main) this.unbindWindow()
    device.init(this.context)
    AppStorage.setOrCreate('vital.lastTab', device.lastTab())
    AppStorage.setOrCreate('vital.dark', this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
    try {
      this.main = stage.getMainWindowSync()
      await this.styleStatusBar(this.context.config.colorMode)
    } catch (e) {
      vLog.warn('EntryAbility', 'getMainWindowSync or styleStatusBar failed', e as Error)
    }
    try { this.main?.on('keyboardHeightChange', this.keyboardChanged) } catch {}
    try {
      await stage.loadContent('pages/Index')
      AppStorage.setOrCreate('vital.pageLoaded', true)
    } catch (e) {
      vLog.error('EntryAbility', 'loadContent pages/Index failed', e as Error)
      return
    }
    try {
      if (display.isFoldable()) {
        try { this.foldStatus = display.getFoldStatus() } catch {}
        this.readCrease()
        try { display.on('foldDisplayModeChange', this.readCrease) } catch {}
        try { display.on('foldStatusChange', this.foldChanged) } catch {}
        try { this.main?.on('windowRectChange', this.readCrease) } catch {}
      }
    } catch (e) {
      vLog.warn('EntryAbility', 'foldable crease setup failed', e as Error)
    }
  }

  onWindowStageRestore(stage: window.WindowStage): void {
    this.onWindowStageCreate(stage).catch((e: Error) => {
      vLog.warn('EntryAbility', 'onWindowStageRestore failed', e)
    })
  }

  onWindowStageDestroy(): void {
    this.unbindWindow()
    AppStorage.setOrCreate('vital.pageLoaded', false)
    AppStorage.setOrCreate('vital.crease', new FoldGap())
    AppStorage.setOrCreate('vital.hover', emptyHover())
    AppStorage.setOrCreate('vital.keyboard', false)
  }
}
