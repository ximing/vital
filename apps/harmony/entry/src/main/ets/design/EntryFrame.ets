import { VScroll } from './Scrolling'
import { FoldGap } from '../core/Workspace'
import { VBrand } from './Brand'
import { VRadius, VSpace, VType } from './Tokens'

// Ignore measurements for a window which has since been resized.
export function hasFoldGap(width: number, gap: FoldGap): boolean {
  return width >= 600 && Math.abs(gap.width - width) <= 1 && gap.left >= 280 &&
    gap.right > gap.left && width - gap.right >= 280
}

// The same content slot stays mounted when an input method resizes the window.
// A real hinge takes precedence over the usual width breakpoint.
@Component
export struct VEntryFrame {
  @Prop subtitle: string
  @StorageProp('vital.crease') crease: FoldGap = new FoldGap()
  @State private widthVp: number = 360
  @BuilderParam content: () => void

  private folded(): boolean { return hasFoldGap(this.widthVp, this.crease) }
  private wide(): boolean { return this.folded() || this.widthVp >= 840 }

  @Builder
  introduction() {
    Column({ space: VSpace.md }) {
      VBrand()
      if (this.subtitle) {
        Text(this.subtitle).fontSize(VType.label).lineHeight('22fp').fontColor($r('app.color.muted'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Scroll() {
      Row({ space: this.folded() ? this.crease.right - this.crease.left : this.wide() ? 32 : 0 }) {
        if (this.wide()) {
          Column() {
            this.introduction()
          }.width(this.folded() ? this.crease.left : 296).padding(VSpace.xxl)
        }
        Column({ space: VSpace.xxl }) {
          if (!this.wide()) {
            this.introduction()
          }
          this.content()
        }.width(this.folded() ? this.widthVp - this.crease.right : this.wide() ? 436 : '100%')
          .constraintSize({ maxWidth: this.folded() ? '100%' : 468 })
          .padding(this.widthVp < 340 ? VSpace.lg : VSpace.xxl).alignItems(HorizontalAlign.Start)
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      }.width('100%').justifyContent(FlexAlign.Center)
    }.width('100%').height('100%').backgroundColor(this.wide() ? $r('app.color.canvas') : $r('app.color.surface'))
      .edgeEffect(VScroll.edge, VScroll.page)
      .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT])
      .onAreaChange((_: Area, area: Area) => {
        const width = Math.floor(Number(area.width))
        if (width > 0 && this.widthVp !== width) this.widthVp = width
      })
  }
}
