import { UIContext } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, flag, obj } from '../../core/Json'

export async function markChecklist(name: string): Promise<void> {
  if (flag(obj(api.user, 'onboarding'), name)) return
  const change: Obj = {}
  change[name] = true
  try {
    await api.patch('/auth/onboarding', change)
  } catch {
    // Saving the primary object succeeded. A checklist update must not cause duplicate writes.
  }
}

@Component
export struct Chip {
  @Prop label: string
  @Prop active: boolean = false
  @Prop danger: boolean = false
  @Prop disabled: boolean = false
  action: () => void = () => {}

  build() {
    Button(this.label)
      .fontSize(14).fontWeight(FontWeight.Medium)
      .fontColor(this.danger ? $r('app.color.danger') :
        (this.active ? $r('app.color.onAccent') : $r('app.color.deep')))
      .backgroundColor(this.active ? $r('app.color.accent') : $r('app.color.mutedSurface'))
      .padding({ left: 14, right: 14 }).height(38)
      .enabled(!this.disabled)
      .onClick(() => this.action())
  }
}

@Component
export struct Issue {
  @Prop message: string
  retry: () => void = () => {}

  build() {
    Row({ space: 10 }) {
      Text(this.message).layoutWeight(1).fontSize(14).fontColor($r('app.color.danger'))
      Chip({ label: '重试', action: this.retry })
    }.width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.surface'))
  }
}

export function notice(context: UIContext, message: string): void {
  try {
    context.getPromptAction().showToast({ message: message })
  } catch {
    // A navigation may already have detached the page.
  }
}
