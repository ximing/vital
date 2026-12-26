import { VSpace, VType } from './Tokens'

// In-app wordmark. The launcher icon remains on its own OS-managed background.
@Component
export struct VBrand {
  @Prop compact: boolean = false
  @Prop markOnly: boolean = false

  build() {
    Row({ space: this.compact ? VSpace.xs : VSpace.sm }) {
      Image($r('app.media.vital_mark')).width(this.compact ? 30 : 38).height(this.compact ? 30 : 38)
        .objectFit(ImageFit.Contain)
      if (!this.markOnly) {
        Text('Vital').fontSize(this.compact ? VType.title : VType.hero)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).letterSpacing(-0.6)
      }
    }.accessibilityGroup(true).accessibilityText('Vital')
  }
}
