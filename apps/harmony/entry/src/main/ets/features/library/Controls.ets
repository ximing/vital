import { VType, VSize, VSpace, VRadius } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { common } from '@kit.AbilityKit'
import { systemShare } from '@kit.ShareKit'
import { uniformTypeDescriptor } from '@kit.ArkData'
import { webUrl } from './Model'
import { UIContext } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, flag, obj, str } from '../../core/Json'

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

// A long imported title wraps without changing its one-line stored value.
@Component
export struct DocumentTitle {
  @Prop value: string
  @Prop placeholder: string
  @Prop limit: number
  @Prop disabled: boolean = false
  edit: (value: string) => void = () => {}

  build() {
    TextArea({ text: this.value, placeholder: this.placeholder }).width('100%')
      .maxLength(this.limit).maxLines(4).enterKeyType(EnterKeyType.Done)
      .fontSize(VType.title).lineHeight('28fp').fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
      .padding({ top: VSpace.md, bottom: VSpace.md, left: 0, right: 0 })
      .backgroundColor(Color.Transparent).constraintSize({ minHeight: VSize.nav })
      .accessibilityText(this.placeholder).enabled(!this.disabled)
      .onChange((text: string) => this.edit(text.replace(/[\r\n]+/g, ' ')))
  }
}

@Component
export struct Issue {
  @Prop message: string
  retry: () => void = () => {}

  build() {
    Row({ space: VSpace.sm }) {
      Text(this.message).layoutWeight(1).fontSize(VType.label).fontColor($r('app.color.danger'))
      VAction({ label: '重试', mode: 'plain', tap: this.retry })
    }.width('100%').padding({ left: VSpace.md, right: VSpace.xs }).borderRadius(VRadius.field).backgroundColor($r('app.color.secondarySurface'))
  }
}

export async function shareOriginal(context: common.UIAbilityContext, title: string, link: string): Promise<void> {
  const url = webUrl(link)
  if (!url) throw new Error('当前条目没有可分享的原文链接')
  const record = new systemShare.SharedData({
    utd: uniformTypeDescriptor.UniformDataType.HYPERLINK, content: url, title: title
  })
  const controller = new systemShare.ShareController(record)
  try {
    await controller.show(context, {})
  } catch {
    throw new Error('无法分享此链接')
  }
}

@Component
export struct RelatedTasks {
  @Prop rows: Obj[]
  choose: (id: string) => void = () => {}
  close: () => void = () => {}

  build() {
    Column() {
      Row({ space: 6 }) {
        Text('可能相关的待办').fontSize(VType.label).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ label: '收起', mode: 'plain', tap: this.close })
      }.width('100%')
      Text('系统根据已有待办匹配，请核对是否重复。')
        .fontSize(VType.caption).fontColor($r('app.color.muted')).width('100%')
      ForEach(this.rows, (row: Obj) => {
        Button({ type: ButtonType.Normal }) {
          Text(str(row, 'title')).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor($r('app.color.deep')).fontSize(VType.body)
        }.width('100%').constraintSize({ minHeight: VSize.hit }).padding(0).backgroundColor(Color.Transparent)
        .onClick(() => this.choose(str(row, 'id')))
      }, (row: Obj) => str(row, 'id'))
    }.width('100%').padding({ left: VSpace.md, right: VSpace.md, bottom: VSpace.xs }).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.secondarySurface'))
  }
}

export function notice(context: UIContext, message: string): void {
  try {
    context.getPromptAction().showToast({ message: message })
  } catch {
    // A navigation may already have detached the page.
  }
}
