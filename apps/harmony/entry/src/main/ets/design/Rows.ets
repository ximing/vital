import { VSize, VSpace, VType } from './Tokens'

// Only the URL which failed falls back. A later profile change can load normally.
@Component
export struct VAvatar {
  @Prop name: string
  @Prop url: string
  @Prop small: boolean = false
  @State private failed: string = ''

  private side(): number { return this.small ? 26 : VSize.hit }

  build() {
    Stack() {
      if (this.url.startsWith('https://') && this.failed !== this.url) {
        Image(this.url).width(this.side()).height(this.side()).objectFit(ImageFit.Cover)
          .onError(() => { this.failed = this.url })
      } else {
        Text(String.fromCodePoint((this.name.trim() || 'V').codePointAt(0) ?? 86))
          .fontSize(this.small ? VType.control : VType.section).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
      }
    }.width(this.side()).height(this.side()).borderRadius(this.side() / 2)
      .clip(true).backgroundColor($r('app.color.accentSoft')).accessibilityLevel('no')
  }
}

@Component
export struct VMenuRow {
  @Prop glyph: Resource
  @Prop label: string
  @Prop hint: string = ''
  @Prop chevron: boolean = true
  tap: () => void = () => {}

  build() {
    Row({ space: VSpace.md }) {
      SymbolGlyph(this.glyph).fontSize(VSize.icon).fontColor([$r('app.color.deep')])
      Text(this.label).layoutWeight(1).fontSize(VType.body).fontColor($r('app.color.ink'))
      if (this.hint) {
        Text(this.hint).fontSize(VType.caption).fontColor($r('app.color.muted')).constraintSize({ maxWidth: '44%' })
      }
      if (this.chevron) {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.micro).fontColor([$r('app.color.subtle')])
      }
    }.constraintSize({ minHeight: 46 }).width('100%')
      .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm, bottom: VSpace.sm })
      .focusable(true).accessibilityGroup(true).accessibilityText(this.label + (this.hint ? '，' + this.hint : ''))
      .onClick(() => this.tap())
  }
}
