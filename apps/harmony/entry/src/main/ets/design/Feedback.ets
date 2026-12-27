import { VRadius, VShadow, VSpace, VType } from './Tokens'
import { VAction } from './Controls'

export type VToastTone = 'pending' | 'success' | 'error'

export interface VToastOptions {
  tone?: VToastTone
  message: string
  detail?: string
  actionLabel?: string
  onAction?: () => void
  durationMs?: number
}

export interface VToastState {
  id: number
  tone: VToastTone
  message: string
  detail: string
  actionLabel: string
  onAction?: () => void
}

type ToastListener = (state: VToastState | null) => void

class VToastController {
  private seq: number = 0
  private timer: number = -1
  private current: VToastState | null = null
  private listeners: Set<ToastListener> = new Set()

  subscribe(listener: ToastListener): () => void {
    this.listeners.add(listener)
    listener(this.current)
    return () => {
      this.listeners.delete(listener)
    }
  }

  private emit(): void {
    const snapshot = this.current
    this.listeners.forEach((listener: ToastListener) => {
      try { listener(snapshot) } catch {}
    })
  }

  private clearTimer(): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer)
      this.timer = -1
    }
  }

  private scheduleDismiss(id: number, tone: VToastTone, hasAction: boolean, durationMs?: number): void {
    this.clearTimer()
    const ms = durationMs !== undefined ? durationMs :
      tone === 'pending' ? 0 :
      hasAction ? 4200 :
      tone === 'error' ? 3600 : 2600
    if (ms > 0) {
      this.timer = setTimeout(() => {
        this.timer = -1
        if (this.current && this.current.id === id) {
          this.current = null
          this.emit()
        }
      }, ms)
    }
  }

  show(options: VToastOptions): number {
    const id = ++this.seq
    const tone: VToastTone = options.tone ?? 'success'
    this.current = {
      id: id,
      tone: tone,
      message: options.message,
      detail: options.detail ?? '',
      actionLabel: options.actionLabel ?? '',
      onAction: options.onAction
    }
    this.emit()
    this.scheduleDismiss(id, tone, Boolean(options.actionLabel && options.onAction), options.durationMs)
    return id
  }

  pending(message: string, detail: string = ''): number {
    return this.show({ tone: 'pending', message: message, detail: detail, durationMs: 0 })
  }

  success(message: string, detail: string = '', actionLabel: string = '', onAction?: () => void): number {
    return this.show({
      tone: 'success',
      message: message,
      detail: detail,
      actionLabel: actionLabel,
      onAction: onAction
    })
  }

  error(message: string, detail: string = '', actionLabel: string = '', onAction?: () => void): number {
    return this.show({
      tone: 'error',
      message: message,
      detail: detail,
      actionLabel: actionLabel,
      onAction: onAction
    })
  }

  replace(id: number, options: VToastOptions): number {
    const nextId = id > 0 ? id : ++this.seq
    const tone: VToastTone = options.tone ?? 'success'
    this.current = {
      id: nextId,
      tone: tone,
      message: options.message,
      detail: options.detail ?? '',
      actionLabel: options.actionLabel ?? '',
      onAction: options.onAction
    }
    this.emit()
    this.scheduleDismiss(nextId, tone, Boolean(options.actionLabel && options.onAction), options.durationMs)
    return nextId
  }

  dismiss(id?: number): void {
    if (id !== undefined && (!this.current || this.current.id !== id)) return
    this.clearTimer()
    if (!this.current) return
    this.current = null
    this.emit()
  }
}

export const vToast = new VToastController()

@Component
export struct VToastHost {
  @State private toast: VToastState | null = null
  @StorageProp('vital.dark') private dark: boolean = false
  private unsubscribe: () => void = () => {}

  aboutToAppear(): void {
    this.unsubscribe = vToast.subscribe((state: VToastState | null) => {
      this.toast = state
    })
  }

  aboutToDisappear(): void {
    this.unsubscribe()
    this.unsubscribe = () => {}
  }

  build() {
    if (this.toast) {
      Column() {
        Row({ space: VSpace.sm }) {
          if (this.toast.tone === 'pending') {
            LoadingProgress().width(18).height(18).color($r('app.color.accent'))
          } else if (this.toast.tone === 'error') {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
              .fontSize(18).fontColor([$r('app.color.danger')])
          } else {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(18).fontColor([$r('app.color.accent')])
          }
          Column({ space: 2 }) {
            Text(this.toast.message)
              .fontSize(VType.label)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.ink'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.toast.detail) {
              Text(this.toast.detail)
                .fontSize(VType.caption)
                .fontColor($r('app.color.muted'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (this.toast.actionLabel && this.toast.onAction) {
            VAction({
              label: this.toast.actionLabel,
              mode: 'plain',
              tap: () => {
                const action = this.toast?.onAction
                vToast.dismiss()
                if (action) action()
              }
            })
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 440 })
        .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.sm, bottom: VSpace.sm })
        .borderRadius(VRadius.panel)
        .backgroundColor($r('app.color.elevated'))
        .border({
          width: 0.75,
          color: this.toast.tone === 'error' ? $r('app.color.dangerSoft') : $r('app.color.line')
        })
        .shadow(VShadow.forTheme('floating', this.dark))
        .alignItems(VerticalAlign.Center)
        .hitTestBehavior(HitTestMode.Default)
        .onClick(() => {
          if (this.toast && this.toast.tone !== 'pending' && !this.toast.actionLabel) {
            vToast.dismiss()
          }
        })
      }
      .width('100%')
      .height('100%')
      .padding({ left: VSpace.lg, right: VSpace.lg, bottom: 72 })
      .justifyContent(FlexAlign.End)
      .alignItems(HorizontalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
    }
  }
}

@Component
export struct VSkeletonRows {
  @Prop count: number = 4
  @Prop compact: boolean = false
  @Prop card: boolean = true
  @State private pulse: boolean = false

  private indices(): number[] {
    const total = Math.max(1, Math.min(12, Math.floor(this.count)))
    const list: number[] = []
    for (let i = 0; i < total; i++) list.push(i)
    return list
  }

  private primaryWidth(index: number): string {
    const widths = ['68%', '82%', '58%', '76%']
    return widths[index % widths.length]
  }

  private secondaryWidth(index: number): string {
    const widths = ['42%', '54%', '36%', '48%']
    return widths[index % widths.length]
  }

  aboutToAppear(): void {
    this.pulse = true
  }

  build() {
    Column({ space: this.compact ? VSpace.sm : VSpace.md }) {
      ForEach(this.indices(), (index: number) => {
        Row({ space: VSpace.md }) {
          Row()
            .width(this.compact ? 18 : 22)
            .height(this.compact ? 18 : 22)
            .borderRadius(VRadius.pill)
            .backgroundColor($r('app.color.mutedSurface'))
          Column({ space: VSpace.sm }) {
            Row()
              .width(this.primaryWidth(index))
              .height(this.compact ? 12 : 14)
              .borderRadius(VRadius.small)
              .backgroundColor($r('app.color.mutedSurface'))
            if (!this.compact) {
              Row()
                .width(this.secondaryWidth(index))
                .height(10)
                .borderRadius(VRadius.small)
                .backgroundColor($r('app.color.mutedSurface'))
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding(this.card ?
          { left: VSpace.md, right: VSpace.md, top: VSpace.md, bottom: VSpace.md } :
          { top: VSpace.xs, bottom: VSpace.xs })
        .borderRadius(this.card ? VRadius.panel : 0)
        .backgroundColor(this.card ? $r('app.color.surface') : Color.Transparent)
        .border(this.card ? { width: 0.5, color: $r('app.color.line') } : { width: 0 })
        .opacity(this.pulse ? 0.5 : 0.95)
        .animation({
          duration: 900,
          curve: Curve.EaseInOut,
          iterations: -1,
          playMode: PlayMode.Alternate
        })
      }, (index: number) => 'sk-' + index)
    }.width('100%').accessibilityText('正在加载')
  }
}
