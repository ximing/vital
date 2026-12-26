import { Want } from '@kit.AbilityKit'
import { formBindingData, FormExtensionAbility, formInfo, formProvider } from '@kit.FormKit'
import {
  completeTaskFromWidget,
  createCardBinding,
  readFormDimensions,
  readWidgetSnapshot,
  refreshWidgets,
  registerForm,
  unregisterForm
} from './WidgetStore'

export default class VitalFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const params = want.parameters
    const formId = params ? String(params[formInfo.FormParam.IDENTITY_KEY] ?? '') : ''
    const dimension = params ? (params[formInfo.FormParam.DIMENSION_KEY] as number | string | undefined) : undefined
    const dim = registerForm(this.context, formId, dimension)
    const cached = readWidgetSnapshot(this.context)
    refreshWidgets(this.context, formId).catch(() => {})
    return createCardBinding(cached, dim)
  }

  onCastToNormalForm(formId: string): void {
    const dims = readFormDimensions(this.context)
    registerForm(this.context, formId, dims[formId] || '2*4')
    refreshWidgets(this.context, formId).catch(() => {})
  }

  onUpdateForm(formId: string): void {
    refreshWidgets(this.context, formId).catch(() => {})
  }

  onFormEvent(formId: string, message: string): void {
    try {
      const payload = JSON.parse(message) as Record<string, string>
      const action = payload.action || ''
      if (action === 'toggleTask' && payload.taskId) {
        completeTaskFromWidget(this.context, payload.taskId).catch(() => {})
        return
      }
      if (action === 'refresh') {
        refreshWidgets(this.context, formId).catch(() => {})
      }
    } catch {
      refreshWidgets(this.context, formId).catch(() => {})
    }
  }

  onSizeChanged(formId: string, newDimension: formInfo.FormDimension): void {
    const dim = registerForm(this.context, formId, newDimension)
    const cached = readWidgetSnapshot(this.context)
    formProvider.updateForm(formId, createCardBinding(cached, dim)).catch(() => {})
  }

  onRemoveForm(formId: string): void {
    unregisterForm(this.context, formId)
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY
  }
}
