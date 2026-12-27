import { InsightIntentExecutor, insightIntent } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { vLog } from '../core/Log'
import { parseIntentAction } from '../core/NativeBridge'

export default class VitalIntentExecutor extends InsightIntentExecutor {
  async onExecuteInUIAbilityForegroundMode(
    intentName: string,
    params: Record<string, Object>,
    windowStage: window.WindowStage
  ): Promise<insightIntent.ExecuteResult> {
    const action = parseIntentAction(intentName, params)
    if (!action) {
      vLog.warn('VitalIntentExecutor', 'Unsupported intent: ' + intentName)
      const invalid: insightIntent.ExecuteResult = { code: -1 }
      return invalid
    }
    AppStorage.setOrCreate('vital.nativeAction', JSON.stringify(action))
    const loaded = AppStorage.get<boolean>('vital.pageLoaded') === true
    if (!loaded) {
      try {
        await windowStage.loadContent('pages/Index')
        AppStorage.setOrCreate('vital.pageLoaded', true)
      } catch (e) {
        vLog.warn('VitalIntentExecutor', 'loadContent pages/Index failed', e as Error)
      }
    }
    const ok: insightIntent.ExecuteResult = { code: 0 }
    return ok
  }
}
