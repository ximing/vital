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
    if (this.rail > 100) {
      Row({ space: VSpace.md }) {
        SymbolGlyph(glyphs[index]).fontSize(VSize.icon)
          .fontColor([this.current === route ? $r('app.color.accent') : $r('app.color.muted')])
          .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
        Text(titles[route]).fontSize(VType.label).maxLines(1).layoutWeight(1)
          .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.current === route ? $r('app.color.deep') : $r('app.color.muted'))
      }.width('100%').height(VSize.hit)
        .padding({ left: VSpace.md, right: VSpace.md })
        .backgroundColor(this.current === route ? $r('app.color.accentSoft') : Color.Transparent)
        .borderRadius(VRadius.field)
        .accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
        .accessibilitySelected(this.current === route).focusable(true)
        .onClick(() => this.choose(route))
    } else if (this.rail > 0) {
      Column({ space: 3 }) {
        Stack() {
          SymbolGlyph(glyphs[index]).fontSize(20)
            .fontColor([this.current === route ? $r('app.color.accent') : $r('app.color.muted')])
            .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
        }.width(46).height(30).borderRadius(VRadius.pill)
          .backgroundColor(this.current === route ? $r('app.color.accentSoft') : Color.Transparent)
        Text(titles[route]).fontSize(VType.micro).maxLines(1)
          .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.current === route ? $r('app.color.deep') : $r('app.color.muted'))
      }.width('100%').height(VSize.nav + 2).justifyContent(FlexAlign.Center)
        .accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
        .accessibilitySelected(this.current === route).focusable(true)
        .onClick(() => this.choose(route))
    } else {
      Column({ space: 2 }) {
        Stack() {
          SymbolGlyph(glyphs[index]).fontSize(20)
            .fontColor([this.current === route ? $r('app.color.accent') : $r('app.color.muted')])
            .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
        }.width(44).height(26).borderRadius(VRadius.pill)
          .backgroundColor(this.current === route ? $r('app.color.accentSoft') : Color.Transparent)
        Text(titles[route]).fontSize(VType.micro).maxLines(1)
          .fontWeight(this.current === route ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.current === route ? $r('app.color.deep') : $r('app.color.muted'))
      }.width('100%').height(VSize.nav).justifyContent(FlexAlign.Center)
        .accessibilityGroup(true).accessibilityText(titles[route]).id('tab-' + route)
        .accessibilitySelected(this.current === route).focusable(true)
        .onClick(() => this.choose(route))
    }
  }

  @Builder
  strip(items: string[], offset: number) {
    Row() {
      ForEach(items, (route: string, index: number) => {
        Column() {
          this.item(route, index + offset)
        }.layoutWeight(1)
      }, (route: string) => route)
    }.height(VSize.nav + 4).padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 })
      .width(!this.gap ? '100%' : offset > 0 ? this.side : this.main)
  }

  build() {
    if (this.rail) {
      Row() {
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
        }.height('100%').layoutWeight(1).align(Alignment.Top)
          .edgeEffect(VScroll.edge, VScroll.page)
          .scrollBar(BarState.Auto)
        Divider().vertical(true).strokeWidth(0.5).color($r('app.color.line')).height('100%')
      }.height('100%').width(this.rail).backgroundColor($r('app.color.secondarySurface'))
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
