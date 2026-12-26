// Scroll and List have different platform defaults. Keep feedback on short
// pages, but let nested strips, the hour grid and the quick sheet yield
// gestures to their parent when their content already fits.
export class VScroll {
  static readonly edge: EdgeEffect = EdgeEffect.Spring
  static readonly page: EdgeEffectOptions = { alwaysEnabled: true }
  static readonly nested: EdgeEffectOptions = { alwaysEnabled: false }
}
