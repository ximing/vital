import { common } from '@kit.AbilityKit'
import { updateManager } from '@kit.StoreKit'
import { UpdateGate } from './UpdateGate'

const gate = new UpdateGate()
let active = false

export function updateForeground(visible: boolean): void {
  active = visible
}

export function checkUpdates(context: common.UIAbilityContext, manual: boolean): Promise<string> {
  return gate.check(manual, Date.now(), async () => {
    const result = await updateManager.checkAppUpdate(context)
    if (result.updateAvailable !== updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) return ''
    return String(result.versionCode ?? result.versionName ?? 'available')
  }, async () => {
    const response = await updateManager.showUpdateDialog(context)
    return response === updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS
  }, () => active)
}
