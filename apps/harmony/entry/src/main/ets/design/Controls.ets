import { VRadius, VSegmentMetrics, VShadow, VSize, VSpace, VType } from './Tokens'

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
    if (this.danger) return this.fullSize() ? $r('app.color.dangerSoft') : Color.Transparent
    if (this.mode === 'plain') return Color.Transparent
    if (this.mode === 'primary') return $r('app.color.accent')
    if (this.active) return $r('app.color.accentSoft')
    if (this.mode === 'secondary') return $r('app.color.surface')
    return this.mode === 'choice' ? Color.Transparent : $r('app.color.field')
  }

  private strokeWidth(): number {
    if (this.mode === 'secondary' && !this.danger && !this.active) return 0.75
    if (this.mode === 'soft' && !this.active && !this.danger) return 0.5
    return 0
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      Text(this.label)
        .width(this.fill ? '100%' : 'auto')
        .fontSize(this.fullSize() ? VType.label : VType.control)
        .fontWeight(this.mode === 'primary' || this.active ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.foreground()).textAlign(TextAlign.Center)
        .padding({ left: this.fullSize() ? VSpace.lg : VSpace.md,
          right: this.fullSize() ? VSpace.lg : VSpace.md, top: VSpace.xs, bottom: VSpace.xs })
        .constraintSize({ minHeight: this.fullSize() ? VSize.primary : VSize.action, minWidth: VSize.denseHit })
        .backgroundColor(this.face()).borderRadius(VRadius.control)
        .border({ width: this.strokeWidth(), color: $r('app.color.line') })
    }
    .width(this.fill ? '100%' : 'auto')
    .constraintSize({ minWidth: VSize.denseHit, maxWidth: '100%',
      minHeight: this.fullSize() ? VSize.hit : VSize.denseHit })
    .backgroundColor(Color.Transparent).padding(0).borderRadius(VRadius.control)
    .opacity(this.disabled ? 0.5 : 1)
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
        .backgroundColor($r('app.color.mutedSurface'))
        .border({ width: 0.5, color: $r('app.color.line') })
        .hitTestBehavior(HitTestMode.None)
      Row({ space: VSegmentMetrics.gap }) {
        ForEach(this.labels, (label: string, index: number) => {
          Button({ type: ButtonType.Normal }) {
            Text(label).width('100%').textAlign(TextAlign.Center)
              .fontSize(VType.control).fontWeight(this.selected === index ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(this.selected === index ? $r('app.color.deep') : $r('app.color.muted'))
              .padding({ top: VSpace.xs, bottom: VSpace.xs, left: 2, right: 2 })
              .constraintSize({ minHeight: VSegmentMetrics.face })
              .borderRadius(VRadius.control - 1)
              .backgroundColor(this.selected === index ? $r('app.color.segmentFace') : Color.Transparent)
              .shadow(this.selected === index ? VShadow.subtle : { radius: 0, color: '#00000000', offsetX: 0, offsetY: 0 })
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
        .shadow(this.primary && !this.disabled ? VShadow.subtle : { radius: 0, color: '#00000000', offsetX: 0, offsetY: 0 })
    }.padding(0).width(VSize.hit).height(VSize.hit).borderRadius(VSize.hit / 2)
      .opacity(this.disabled ? 0.42 : 1)
      .accessibilityText(this.label).backgroundColor(Color.Transparent)
      .enabled(!this.disabled && !this.busy).onClick(() => this.tap())
  }
}

// Editorial section header with title, optional count, hairline rule and optional right action.
@Component
export struct VSectionHeader {
  @Prop title: string
  @Prop count: string = ''
  @Prop tone: string = 'muted'
  @Prop rightText: string = ''
  @Prop actionLabel: string = ''
  actionTap: () => void = () => {}

  private titleColor(): Resource {
    if (this.tone === 'danger') return $r('app.color.danger')
    if (this.tone === 'accent') return $r('app.color.deep')
    return $r('app.color.muted')
  }

  build() {
    Row({ space: VSpace.sm }) {
      Text(this.title).fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor(this.titleColor())
      if (this.count) {
        Text(this.count).fontSize(VType.caption).fontColor($r('app.color.subtle'))
      }
      Row().layoutWeight(1).height(0.75).backgroundColor($r('app.color.line'))
      if (this.rightText) {
        Text(this.rightText).fontSize(VType.caption).fontColor($r('app.color.subtle'))
      }
      if (this.actionLabel) {
        VAction({ mode: 'plain', label: this.actionLabel, tap: () => this.actionTap() })
      }
    }.width('100%').alignItems(VerticalAlign.Center)
      .constraintSize({ minHeight: this.actionLabel ? VSize.denseHit : 24 })
  }
}
