import { VScroll } from './Scrolling'
import { bottomTabs, tabs, titles } from '../core/Workspace'
import { VBrand } from './Brand'
import { VRadius, VSize, VSpace, VType } from './Tokens'

const glyphs: Resource[] = [$r('sys.symbol.sun_max'), $r('sys.symbol.checkmark_square'),
  $r('sys.symbol.calendar'), $r('sys.symbol.bookmark'), $r('sys.symbol.book'), $r('sys.symbol.person')]

// All three navigation widths share the route, accessible state and tap logic.
// Only the geometry changes. The keyed editor stack stays in the parent.
@Component
export struct VNavigation {
  @Prop current: string
  @Prop rail: number = 0
  @Prop main: number = 0
  @Prop side: number = 0
  @Prop gap: number = 0
  choose: (route: string) => void = () => {}

  @Builder
  item(route: string, index: number) {
    Flex({ direction: this.rail > 100 ? FlexDirection.Row : FlexDirection.Column,
      justifyContent: this.rail > 100 ? FlexAlign.Start : FlexAlign.Center, alignItems: ItemAlign.Center }) {
      SymbolGlyph(glyphs[index]).fontSize(this.rail > 100 ? VSize.icon : 20)
        .fontColor([this.current === route ? $r('app.color.accent') : $r('app.color.muted')])
        .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
      Text(titles[route]).fontSize(this.rail > 100 ? VType.label : VType.micro).maxLines(1)
        .margin({ top: this.rail > 100 ? 0 : 2, left: this.rail > 100 ? VSpace.md : 0 })
        .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.current === route ? $r('app.color.deep') : $r('app.color.muted'))
    }.width('100%').height(this.rail > 100 ? VSize.hit : VSize.nav)
      .padding({ left: this.rail > 100 ? VSpace.md : 0 })
      .backgroundColor(this.rail && this.current === route ? $r('app.color.accentSoft') : Color.Transparent)
      .borderRadius(VRadius.control)
      .accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
      .accessibilitySelected(this.current === route).focusable(true)
      .onClick(() => this.choose(route))
  }

  @Builder
  strip(items: string[], offset: number) {
    Row() {
      ForEach(items, (route: string, index: number) => {
        Column() {
          this.item(route, index + offset)
        }.layoutWeight(1)
      }, (route: string) => route)
    }.height(VSize.nav).padding({ left: VSpace.xs, right: VSpace.xs })
      .width(!this.gap ? '100%' : offset > 0 ? this.side : this.main)
  }

  build() {
    if (this.rail) {
      Scroll() {
        Column({ space: VSpace.xs }) {
          Row() {
            VBrand({ compact: true, markOnly: this.rail < 100 })
          }.width('100%').height(56).justifyContent(this.rail < 100 ? FlexAlign.Center : FlexAlign.Start)
            .padding({ left: this.rail > 100 ? VSpace.sm : 0 }).margin({ bottom: VSpace.md })
          ForEach(tabs, (route: string, index: number) => {
            this.item(route, index)
          }, (route: string) => route)
        }.width('100%').padding({ left: VSpace.md, right: VSpace.md, bottom: VSpace.lg })
      }.height('100%').width(this.rail).align(Alignment.Top).backgroundColor($r('app.color.secondarySurface'))
        .edgeEffect(VScroll.edge, VScroll.page)
        .scrollBar(BarState.Auto)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    } else {
      Column() {
        Divider().strokeWidth(0.5).color($r('app.color.line'))
        if (this.gap > 0) {
          Row({ space: this.gap }) {
            this.strip(bottomTabs.slice(0, 3), 0)
            this.strip(bottomTabs.slice(3), 3)
          }.width('100%')
        } else {
          this.strip(bottomTabs, 0)
        }
      }.width('100%').backgroundColor($r('app.color.surface'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    }
  }
}
