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
      .padding({ left: 12, right: 12 }).height(44).constraintSize({ minWidth: 44 })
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

// Equal hit targets for touch devices; the selected state is also announced
// by the system button, without relying on the background tint alone.
@Component
export struct ChoiceStrip {
  @Prop labels: string[]
  @Prop selected: number
  select: (index: number) => void = () => {}

  build() {
    Row({ space: 2 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Button(label).layoutWeight(1).padding({ left: 2, right: 2 }).height(44)
          .fontSize(14).fontWeight(this.selected === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.selected === index ? $r('app.color.deep') : $r('app.color.muted'))
          .backgroundColor(this.selected === index ? $r('app.color.elevated') : Color.Transparent)
          .accessibilityText(label + (this.selected === index ? '，已选中' : ''))
          .onClick(() => this.select(index))
      }, (label: string) => label)
    }.width('100%').padding(4).backgroundColor($r('app.color.mutedSurface')).borderRadius(26)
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
        Text('可能相关的待办').fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink')).layoutWeight(1)
        Button('收起').fontColor($r('app.color.deep')).fontSize(14).padding({ left: 8, right: 8 })
          .height(44).backgroundColor(Color.Transparent).onClick(() => this.close())
      }.width('100%')
      Text('系统根据已有待办匹配，请核对是否重复。')
        .fontSize(13).fontColor($r('app.color.muted')).width('100%')
      ForEach(this.rows, (row: Obj) => {
        Button({ type: ButtonType.Normal }) {
          Text(str(row, 'title')).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor($r('app.color.deep')).fontSize(15)
        }.width('100%').constraintSize({ minHeight: 44 }).backgroundColor(Color.Transparent)
        .onClick(() => this.choose(str(row, 'id')))
      }, (row: Obj) => str(row, 'id'))
    }.width('100%').padding({ left: 14, right: 12, top: 4, bottom: 8 }).borderRadius(18)
      .backgroundColor($r('app.color.accentSoft'))
  }
}

export function notice(context: UIContext, message: string): void {
  try {
    context.getPromptAction().showToast({ message: message })
  } catch {
    // A navigation may already have detached the page.
  }
}
