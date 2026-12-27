// Numeric dimensions are vp. Text.fontSize takes fp and follows the system scale.
// Keep the painted face separate from the hit target so adjacent controls never overlap.
export class VSize {
  static readonly hit: number = 44
  static readonly denseHit: number = 40
  static readonly icon: number = 18
  static readonly action: number = 30
  static readonly primary: number = 36
  static readonly field: number = 44
  static readonly timeColumn: number = 44
  static readonly nav: number = 52
}

export class VType {
  static readonly hero: number = 24
  static readonly title: number = 20
  static readonly section: number = 17
  static readonly body: number = 15
  static readonly label: number = 14
  static readonly control: number = 13
  static readonly caption: number = 12
  static readonly micro: number = 11
}

export class VSpace {
  static readonly xs: number = 4
  static readonly sm: number = 8
  static readonly md: number = 12
  static readonly lg: number = 16
  static readonly xl: number = 20
  static readonly xxl: number = 24
}

export class VRadius {
  static readonly small: number = 6
  static readonly control: number = 9
  static readonly field: number = 10
  static readonly panel: number = 14
  static readonly pill: number = 999
}

// Soft organic elevation shadows aligned with Vital's Emerald Garden surface hierarchy.
export interface VShadowSpec {
  radius: number
  color: string
  offsetX: number
  offsetY: number
}

export type VShadowKind = 'card' | 'subtle' | 'floating'

export class VShadow {
  static readonly card: VShadowSpec = { radius: 14, color: '#0E142218', offsetX: 0, offsetY: 3 }
  static readonly subtle: VShadowSpec = { radius: 6, color: '#0A142218', offsetX: 0, offsetY: 1 }
  static readonly floating: VShadowSpec = { radius: 18, color: '#18142218', offsetX: 0, offsetY: 6 }

  static readonly darkCard: VShadowSpec = { radius: 18, color: '#55000000', offsetX: 0, offsetY: 4 }
  static readonly darkSubtle: VShadowSpec = { radius: 10, color: '#40000000', offsetX: 0, offsetY: 2 }
  static readonly darkFloating: VShadowSpec = { radius: 24, color: '#70000000', offsetX: 0, offsetY: 8 }

  static forTheme(kind: VShadowKind, dark: boolean): VShadowSpec {
    if (dark) {
      if (kind === 'subtle') return VShadow.darkSubtle
      if (kind === 'floating') return VShadow.darkFloating
      return VShadow.darkCard
    }
    if (kind === 'subtle') return VShadow.subtle
    if (kind === 'floating') return VShadow.floating
    return VShadow.card
  }
}

// A row of n options must contain n non-overlapping touch targets and the actual
// selector insets. Snap up to the 8 vp grid rather than truncating a fraction.
export class VSegmentMetrics {
  static readonly inset: number = 3
  static readonly gap: number = 2
  static readonly face: number = 28
  static readonly track: number = 34

  static minimumWidth(count: number): number {
    const needed = VSize.denseHit * count + VSegmentMetrics.gap * (count - 1) + VSegmentMetrics.inset * 2
    return Math.ceil(needed / VSpace.sm) * VSpace.sm
  }

  static editorWidth(pane: number, count: number): number {
    return Math.min(276, Math.max(VSegmentMetrics.minimumWidth(count), pane - 110))
  }
}

// The schedule's block height is fixed by elapsed minutes. Keep complete lines
// inside the block instead of drawing part of the following line under its edge.
export class VEventText {
  static readonly compactHeight: number = 24
  static readonly lineFp: number = VType.caption * 7 / 6

  static inset(height: number): number { return height < VEventText.compactHeight ? 0 : 2 }

  static lines(height: number, lineVp: number): number {
    return Math.max(1, Math.floor((height - 2 * VEventText.inset(height)) / Math.max(1, Math.ceil(lineVp))))
  }
}
