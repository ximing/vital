import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import test from 'node:test'
import { VSize, VType, VRadius, VShadow, VSegmentMetrics, VEventText } from '../entry/src/main/ets/design/Tokens.ts'

const root = new URL('../entry/src/main/', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8')

function colors(theme) {
  const entries = JSON.parse(read('resources/' + theme + '/element/color.json')).color
  const palette = Object.fromEntries(entries.map(({ name, value }) => [name, value]))
  assert.equal(Object.keys(palette).length, entries.length, theme + ' has a duplicate resource')
  return palette
}

// Relative luminance of opaque sRGB design colors. Translucent effects such as
// disabled buttons and image content still need checking on a rendered device.
function luminance(hex) {
  assert.match(hex, /^#[0-9a-f]{6}$/i)
  const [r, g, b] = hex.slice(1).match(/../g).map(pair => Number.parseInt(pair, 16) / 255)
    .map(n => n <= 0.04045 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4)
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

function contrast(palette, text, surface) {
  const a = luminance(palette[text])
  const b = luminance(palette[surface])
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

test('design surfaces keep readable text in both color modes', () => {
  assert.deepEqual(Object.keys(colors('base')).sort(), Object.keys(colors('dark')).sort())
  for (const mode of ['base', 'dark']) {
    const palette = colors(mode)
    for (const surface of ['canvas', 'surface', 'secondarySurface', 'elevated', 'field', 'mutedSurface', 'accentSoft', 'selected']) {
      for (const text of ['ink', 'muted', 'subtle', 'accent', 'deep', 'danger', 'amber', 'blue']) {
        assert.ok(contrast(palette, text, surface) >= 4.5, mode + ' ' + text + ' on ' + surface)
      }
    }
    assert.ok(contrast(palette, 'onAccent', 'accent') >= 4.5)
    assert.ok(contrast(palette, 'deep', 'segmentFace') >= 4.5)
    assert.notEqual(palette.segmentFace, palette.mutedSurface)
  }
})

test('small painted controls leave room for touch, labels and body text', () => {
  assert.ok(VSize.action <= 32 && VSize.primary <= 38)
  assert.ok(VSize.denseHit >= 40 && VSize.hit >= 44 && VSize.field >= 40)
  assert.ok(VSize.action < VSize.denseHit && VSize.primary < VSize.hit)
  assert.ok(VSize.nav >= VSize.hit && VSize.icon < VSize.action)
  assert.ok(VSegmentMetrics.track - VSegmentMetrics.face === 2 * VSegmentMetrics.inset)
  assert.ok(VType.body >= 15 && VType.body > VType.control && VType.control > VType.micro)
  assert.ok(VRadius.control < VSize.action / 2)
})

test('status and priority fit on a 280 vp outer screen with separate 40 vp tap targets', () => {
  for (let width = 280; width <= 1440; width++) {
    const group = VSegmentMetrics.editorWidth(width, 4)
    // Two 16 vp page insets, an 8 vp gap and the 3-character field title.
    assert.ok(group + 2 * 16 + 8 + 3 * VType.label <= width)
    for (const n of [3, 4]) {
      const available = group - 2 * VSegmentMetrics.inset - (n - 1) * VSegmentMetrics.gap
      assert.ok(available / n >= 40, 'width ' + width + ', count ' + n)
    }
  }
})

test('native screens share selection and action controls instead of defining feature-specific buttons', () => {
  const features = new URL('ets/features/', root)
  const paths = readdirSync(features, { recursive: true }).filter(name => name.endsWith('.ets'))
  for (const path of paths) {
    const view = readFileSync(new URL(path, features), 'utf8')
    assert.doesNotMatch(view, /struct\s+(?:Action|Chip|ChoiceStrip)\s*\{|ButtonType\.Capsule/, path)
    assert.doesNotMatch(view, /sendEventByKey\(/, path + ' should not contain test clicks')
  }
  for (const path of ['tasks/Editor.ets', 'library/Inbox.ets', 'personal/Controls.ets', 'Account.ets']) {
    assert.match(readFileSync(new URL(path, features), 'utf8'), /VSegment\(/, path)
  }
  const controls = read('ets/design/Controls.ets')
  assert.match(controls, /accessibilitySelected\(this\.selected === index\)/)
  assert.match(controls, /enabled\(!this\.disabled && !this\.busy\)/)
})

test('the in-app vector and the shared Vital mark use identical paths', () => {
  const paths = svg => Array.from(svg.matchAll(/\sd="([^"]+)"/g), match => match[1])
  const reference = paths(readFileSync(new URL('../../../packages/tokens/src/logo.svg', import.meta.url), 'utf8'))
  assert.ok(reference.length > 0)
  for (const theme of ['base', 'dark']) {
    const svg = read('resources/' + theme + '/media/vital_mark.svg')
    assert.deepEqual(paths(svg), reference)
    assert.ok(svg.includes(colors(theme).accent))
  }
})

test('system font scaling is enabled and time blocks only show complete lines', () => {
  const scope = new URL('../AppScope/', import.meta.url)
  const { app } = JSON.parse(readFileSync(new URL('app.json5', scope), 'utf8'))
  assert.equal(app.configuration, '$profile:configuration')
  const { configuration } = JSON.parse(readFileSync(new URL('resources/base/profile/configuration.json', scope), 'utf8'))
  assert.equal(configuration.fontSizeScale, 'followSystem')
  const limit = Number(configuration.fontSizeMaxScale)
  assert.equal(limit, 1.3)
  assert.equal(VEventText.lines(34, VEventText.lineFp), 2)
  assert.equal(VEventText.lines(34, VEventText.lineFp * limit), 1)
  for (const scale of [1, 1.15, limit]) {
    for (let height = 16; height <= 360; height++) {
      const line = Math.ceil(VEventText.lineFp * (height < VEventText.compactHeight ? 1 : scale))
      const count = VEventText.lines(height, line)
      assert.ok(count >= 1 && count * line + VEventText.inset(height) * 2 <= height)
    }
  }
})

test('the system bar contrasts with each window surface at launch and after a theme change', () => {
  const ability = read('ets/entryability/EntryAbility.ets')
  assert.doesNotMatch(ability, /setWindowLayoutFullScreen\(/)
  assert.match(ability, /styleStatusBar\(this\.context\.config\.colorMode\)/)
  assert.match(ability, /onConfigurationUpdate\([^)]*\)[^}]*styleStatusBar\(config\.colorMode\)/)
  assert.match(ability, /statusBarColor: '#00000000'/)
  const match = ability.match(/statusBarContentColor: dark \? '#FF(\w{6})' : '#FF(\w{6})'/)
  assert.ok(match)
  for (const [mode, content] of [['dark', match[1]], ['base', match[2]]]) {
    const palette = { ...colors(mode), bar: '#' + content }
    for (const surface of ['canvas', 'surface', 'secondarySurface', 'elevated']) {
      assert.ok(contrast(palette, 'bar', surface) >= 7, mode + ' ' + surface)
    }
  }
  for (const view of ['pages/Index.ets', 'design/EntryFrame.ets', 'design/Navigation.ets']) {
    assert.match(read('ets/' + view), /\.expandSafeArea\(\[SafeAreaType\.SYSTEM/, view)
  }
})

test('full-screen readers inset the header and close action and keep the text scrollable', () => {
  const reader = read('ets/features/Privacy.ets')
  assert.match(reader, /bindContentCover\([\s\S]*?enableSafeArea: true,[\s\S]*?backgroundColor: \$r\('app\.color\.canvas'\)/)
  const close = reader.indexOf("label: '关闭'")
  assert.ok(close > 0 && close < reader.indexOf('Scroll()'))
  assert.match(reader, /\.edgeEffect\(VScroll\.edge, VScroll\.page\)/)
})

test('pages and lists share spring feedback and fitting nested strips yield gestures', () => {
  const edges = read('ets/design/Scrolling.ets')
  assert.match(edges, /edge: EdgeEffect = EdgeEffect\.Spring/)
  assert.match(edges, /page: EdgeEffectOptions = \{ alwaysEnabled: true \}/)
  assert.match(edges, /nested: EdgeEffectOptions = \{ alwaysEnabled: false \}/)
  const rootDir = new URL('ets/', root)
  for (const file of readdirSync(rootDir, { recursive: true }).filter(name => name.endsWith('.ets'))) {
    const view = read('ets/' + file)
    const count = expr => Array.from(view.matchAll(expr)).length
    assert.equal(count(/^\s*(?:Scroll|List)\(/gm), count(/\.edgeEffect\(VScroll\.edge, VScroll\.(?:page|nested)\)/g), file)
    const strips = count(/scrollable\(ScrollDirection\.Horizontal\)/g)
    assert.ok(count(/\.edgeEffect\(VScroll\.edge, VScroll\.nested\)/g) >= strips, file)
  }
})

test('VShadow.forTheme adapts elevation shadows for light and dark modes and Feedback defines toast and skeleton primitives', () => {
  assert.deepEqual(VShadow.forTheme('card', false), VShadow.card)
  assert.deepEqual(VShadow.forTheme('subtle', false), VShadow.subtle)
  assert.deepEqual(VShadow.forTheme('floating', false), VShadow.floating)

  const darkCard = VShadow.forTheme('card', true)
  const darkSubtle = VShadow.forTheme('subtle', true)
  const darkFloating = VShadow.forTheme('floating', true)
  assert.equal(darkCard.color, '#55000000')
  assert.equal(darkFloating.color, '#70000000')
  assert.ok(darkCard.radius > VShadow.card.radius)
  assert.ok(darkFloating.radius > VShadow.floating.radius)
  assert.ok(darkSubtle.radius > VShadow.subtle.radius)

  const feedback = read('ets/design/Feedback.ets')
  assert.match(feedback, /export const vToast = new VToastController\(\)/)
  assert.match(feedback, /export struct VToastHost/)
  assert.match(feedback, /export struct VSkeletonRows/)
  assert.match(feedback, /pending\(/)
  assert.match(feedback, /success\(/)
  assert.match(feedback, /error\(/)
  assert.match(feedback, /replace\(/)
  assert.match(feedback, /actionLabel/)
  assert.match(feedback, /\$r\('app\.color\.mutedSurface'\)/)
  assert.doesNotMatch(feedback, /^\s*(?:Scroll|List)\(/gm)
  assert.doesNotMatch(feedback, /ButtonType\.Capsule/)
})

test('VCalendarSheet provides a reusable visual month picker following design tokens and scrolling rules', () => {
  const sheet = read('ets/design/CalendarSheet.ets')
  assert.match(sheet, /export struct VCalendarSheet/)
  assert.match(sheet, /@Prop(?:\s+@Watch\([^)]+\))?\s+selected: string = ''/)
  assert.match(sheet, /@Prop weekStartsOn: number = 1/)
  assert.match(sheet, /@Prop maxDate: string = ''/)
  assert.match(sheet, /@Prop title: string = '选择日期'/)
  assert.match(sheet, /pick: \(ymd: string\) => void/)
  assert.match(sheet, /close: \(\) => void/)
  assert.match(sheet, /label: '今天'/)
  assert.match(sheet, /label: '明天'/)
  assert.match(sheet, /label: '下周一'/)
  assert.match(sheet, /yearMonthPanel\(/)
  assert.match(sheet, /VAction\(/)
  assert.match(sheet, /VIconButton\(/)
  assert.match(sheet, /\.edgeEffect\(VScroll\.edge, VScroll\.nested\)/)
  assert.doesNotMatch(sheet, /ButtonType\.Capsule/)
})
