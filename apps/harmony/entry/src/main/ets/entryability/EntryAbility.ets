import { callbackPrefix } from '../core/LoginAttempt'
import { Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit'
import { display, window } from '@kit.ArkUI'
import { pushService } from '@kit.PushKit'
import { device } from '../core/Device'
import { FoldGap } from '../core/Workspace'

export default class EntryAbility extends UIAbility {
  private main?: window.Window
  private observingToken: boolean = false
  private readonly tokenChanged = (token: string): void => { device.tokenUpdated(token) }
  private readonly keyboardChanged = (height: number): void => {
    AppStorage.setOrCreate('vital.keyboard', height > 0)
  }

  private readonly readCrease = (): void => {
    let gap = new FoldGap()
    try {
      if (!this.main) return
      const properties = this.main.getWindowProperties()
      const rect = properties.windowRect
      const displayRegion = display.getCurrentFoldCreaseRegion()
      if (displayRegion && displayRegion.displayId === properties.displayId) {
        const unit = this.main.getUIContext()
        for (const crease of displayRegion.creaseRects) {
          if (crease.width >= crease.height || crease.top >= rect.top + rect.height ||
            crease.top + crease.height <= rect.top) continue
          const candidate = new FoldGap(unit.px2vp(crease.left - rect.left),
            unit.px2vp(crease.width), unit.px2vp(rect.width))
          if (candidate.width > 0 && (!gap.width || Math.abs(candidate.left - candidate.width / 2) <
            Math.abs(gap.left - gap.width / 2))) gap = candidate
        }
      }
    } catch { /* A fold transition may temporarily have no display geometry. */ }
    AppStorage.setOrCreate('vital.crease', gap)
  }

  private observeToken(enabled: boolean): void {
    if (this.observingToken === enabled) return
    try {
      if (enabled) pushService.on('tokenUpdate', this, this.tokenChanged)
      else pushService.off('tokenUpdate', this.tokenChanged)
      this.observingToken = enabled
    } catch { /* Retry on the next change in push preference or foreground check. */ }
  }

  onCreate(want: Want): void {
    device.onPushInterest = (enabled: boolean) => this.observeToken(enabled)
    this.receive(want)
  }

  onDestroy(): void {
    device.onPushInterest = () => {}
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
    } catch { /* Some window modes manage their own system bars. */ }
  }

  onConfigurationUpdate(config: Configuration): void {
    if (config.colorMode !== undefined) this.styleStatusBar(config.colorMode)
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      this.main = stage.getMainWindowSync()
      await this.styleStatusBar(this.context.config.colorMode)
    } catch { /* The page can still load without a main window handle. */ }
    try { this.main?.on('keyboardHeightChange', this.keyboardChanged) } catch {}
    try {
      await stage.loadContent('pages/Index')
    } catch {
      console.error('Vital could not load the main page')
      return
    }
    try {
      if (display.isFoldable()) {
        this.readCrease()
        try { display.on('foldDisplayModeChange', this.readCrease) } catch {}
        try { this.main?.on('windowRectChange', this.readCrease) } catch {}
      }
    } catch { /* Window-width breakpoints also work without a crease provider. */ }
  }

  onWindowStageDestroy(): void {
    try { this.main?.off('keyboardHeightChange', this.keyboardChanged) } catch {}
    try { display.off('foldDisplayModeChange', this.readCrease) } catch {}
    try { this.main?.off('windowRectChange', this.readCrease) } catch {}
    this.main = undefined
    AppStorage.setOrCreate('vital.crease', new FoldGap())
    AppStorage.setOrCreate('vital.keyboard', false)
  }
}
