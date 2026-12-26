import { VRadius, VSegmentMetrics, VSize, VSpace, VType } from './Tokens'

type ActionMode = 'primary' | 'secondary' | 'soft' | 'choice' | 'plain'

// Only a commit action uses a solid fill. Choices, utilities and destructive
// links stay quieter. The native button owns focus, the hit area and activation.
@Component
export struct VAction {
  @Prop label: string
  @Prop mode: ActionMode = 'soft'
  @Prop active: boolean = false
  @Prop danger: boolean = false
  @Prop disabled: boolean = false
  @Prop fill: boolean = false
  tap: () => void = () => {}

  private fullSize(): boolean {
    return this.mode === 'primary' || this.mode === 'secondary'
  }

  private foreground(): Resource {
    if (this.danger) return $r('app.color.danger')
    if (this.mode === 'primary') return $r('app.color.onAccent')
    if (this.active || this.mode === 'plain') return $r('app.color.deep')
    return this.mode === 'choice' ? $r('app.color.muted') : $r('app.color.ink')
  }

  private face(): ResourceColor {
    if (this.danger || this.mode === 'plain') return Color.Transparent
    if (this.mode === 'primary') return $r('app.color.accent')
    if (this.active) return $r('app.color.accentSoft')
    return this.mode === 'choice' ? Color.Transparent : $r('app.color.field')
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      Text(this.label)
        .width(this.fill ? '100%' : 'auto')
        .fontSize(this.fullSize() ? VType.label : VType.control)
        .fontWeight(this.mode === 'primary' || this.active ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.foreground()).textAlign(TextAlign.Center)
        .padding({ left: this.fullSize() ? VSpace.lg : VSpace.sm,
          right: this.fullSize() ? VSpace.lg : VSpace.sm, top: VSpace.xs, bottom: VSpace.xs })
        .constraintSize({ minHeight: this.fullSize() ? VSize.primary : VSize.action, minWidth: VSize.denseHit })
        .backgroundColor(this.face()).borderRadius(VRadius.control)
    }
    .width(this.fill ? '100%' : 'auto')
    .constraintSize({ minWidth: VSize.denseHit, maxWidth: '100%',
      minHeight: this.fullSize() ? VSize.hit : VSize.denseHit })
    .backgroundColor(Color.Transparent).padding(0).borderRadius(VRadius.control)
    .accessibilityText(this.label)
    .accessibilitySelected(this.active).enabled(!this.disabled).onClick(() => this.tap())
  }
}

@Component
export struct VSegment {
  @Prop labels: string[]
  @Prop selected: number
  select: (index: number) => void = () => {}

  build() {
    Stack() {
      Row().width('100%').height(VSegmentMetrics.track).borderRadius(VRadius.field)
        .backgroundColor($r('app.color.mutedSurface')).hitTestBehavior(HitTestMode.None)
      Row({ space: VSegmentMetrics.gap }) {
        ForEach(this.labels, (label: string, index: number) => {
          Button({ type: ButtonType.Normal }) {
            Text(label).width('100%').textAlign(TextAlign.Center)
              .fontSize(VType.control).fontWeight(this.selected === index ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(this.selected === index ? $r('app.color.deep') : $r('app.color.muted'))
              .padding({ top: VSpace.xs, bottom: VSpace.xs, left: 2, right: 2 })
              .constraintSize({ minHeight: VSegmentMetrics.face })
              .borderRadius(VRadius.control - 2)
              .backgroundColor(this.selected === index ? $r('app.color.segmentFace') : Color.Transparent)
          }.layoutWeight(1).constraintSize({ minWidth: VSize.denseHit, minHeight: VSize.denseHit }).padding(0)
            .backgroundColor(Color.Transparent).borderRadius(VRadius.control)
            .accessibilityText(label)
            .accessibilitySelected(this.selected === index)
            .onClick(() => { if (this.selected !== index) this.select(index) })
        })
      }.width('100%').padding({ left: VSegmentMetrics.inset, right: VSegmentMetrics.inset })
    }.width('100%')
  }
}

@Component
export struct VIconButton {
  @Prop glyph: Resource
  @Prop label: string
  @Prop primary: boolean = false
  @Prop disabled: boolean = false
  @Prop busy: boolean = false
  tap: () => void = () => {}

  build() {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        if (this.busy) {
          LoadingProgress().width(VSize.icon).height(VSize.icon)
            .color(this.primary ? $r('app.color.onAccent') : $r('app.color.accent'))
        } else {
          SymbolGlyph(this.glyph).fontSize(VSize.icon)
            .fontColor([this.primary ? $r('app.color.onAccent') : $r('app.color.ink')])
        }
      }.width(VSize.primary).height(VSize.primary).borderRadius(VSize.primary / 2)
        .backgroundColor(this.primary ? $r('app.color.accent') : Color.Transparent)
    }.padding(0).width(VSize.hit).height(VSize.hit).borderRadius(VSize.hit / 2)
      .accessibilityText(this.label).backgroundColor(Color.Transparent)
      .enabled(!this.disabled && !this.busy).onClick(() => this.tap())
  }
}
