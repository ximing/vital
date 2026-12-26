// Keep the source and the review prompt together when text wraps on small screens.
@Component
export struct AiNotice {
  @Prop label: string = 'AI 生成，请核对内容'

  build() {
    Text(this.label)
      .fontSize(14).lineHeight('21fp').fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
      .padding({ left: 10, right: 10, top: 5, bottom: 5 }).borderRadius(10)
      .border({ width: 1, color: $r('app.color.deep') })
  }
}
