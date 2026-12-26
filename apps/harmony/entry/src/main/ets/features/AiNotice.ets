import { VRadius, VSpace, VType } from '../design/Tokens'

// Keep the source and the review prompt together when text wraps on small screens.
@Component
export struct AiNotice {
  @Prop label: string = 'AI 生成，请核对内容'

  build() {
    Text(this.label)
      .fontSize(VType.control).lineHeight('20fp').fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
      .padding({ left: VSpace.sm, right: VSpace.sm, top: VSpace.xs, bottom: VSpace.xs })
      .borderRadius(VRadius.small)
  }
}
