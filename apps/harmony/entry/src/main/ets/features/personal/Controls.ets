import { UIContext } from '@kit.ArkUI'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VIconButton, VSegment } from '../../design/Controls'

import { Obj, str } from '../../core/Json'
import { api } from '../../core/Api'
import { dateAtZone } from './Models'

const stampFormatters = new Map<string, Intl.DateTimeFormat>()

function stampFormatter(zone: string): Intl.DateTimeFormat {
  const key = zone || 'UTC'
  let fmt = stampFormatters.get(key)
  if (!fmt) {
    try {
      fmt = new Intl.DateTimeFormat('zh-CN', {
        timeZone: key,
        month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false
      })
      stampFormatters.set(key, fmt)
    } catch {
      fmt = stampFormatters.get('UTC')
      if (!fmt) {
        fmt = new Intl.DateTimeFormat('zh-CN', {
          timeZone: 'UTC',
          month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false
        })
        stampFormatters.set('UTC', fmt)
      }
    }
  }
  return fmt
}

export function today(): string {
  return dateAtZone(str(api.user, 'timezone', 'Asia/Shanghai'))
}

export function stamp(value: string): string {
  if (!value || !Number.isFinite(Date.parse(value))) return ''
  return stampFormatter(str(api.user, 'timezone', 'Asia/Shanghai')).format(new Date(value))
}

export function strings(value: Obj, key: string): string[] {
  return Array.isArray(value[key]) ? value[key] as string[] : []
}

export function confirmChange(ui: UIContext, message: string, label: string, action: () => void): void {
  ui.showAlertDialog({
    message: message,
    primaryButton: { value: '取消', action: () => {} },
    secondaryButton: { value: label, fontColor: $r('app.color.danger'), action: action }
  })
}

@Observed
export class RequestState {
  loading: boolean = false
  saving: boolean = false
  error: string = ''
  loadError: string = ''
  notice: string = ''
  private received: boolean = false
  private sequence: number = 0
  private disposed: boolean = false

  resetLoading(): void {
    this.received = false
  }

  isDisposed(): boolean {
    return this.disposed
  }

  dispose(): void {
    this.disposed = true
    this.sequence++
    this.loading = false
    this.saving = false
  }

  // Keep a slow response from replacing a more recent month or a refreshed list.
  async load(work: () => Promise<Obj[]>, apply: (data: Obj[]) => void): Promise<void> {
    if (this.disposed) return
    const ticket = ++this.sequence
    this.loading = !this.received
    try {
      const next = await work()
      if (!this.disposed && ticket === this.sequence) {
        apply(next)
        this.received = true
        this.loadError = ''
      }
    } catch (err) {
      if (!this.disposed && ticket === this.sequence) this.loadError = (err as Error).message || '读取失败'
    } finally {
      if (!this.disposed && ticket === this.sequence) this.loading = false
    }
  }

  async save(work: () => Promise<void>, message: string = '已保存'): Promise<void> {
    if (this.saving || this.disposed) return
    this.saving = true
    this.error = ''
    this.notice = ''
    try {
      await work()
      if (!this.disposed) this.notice = message
    } catch (err) {
      if (!this.disposed) this.error = (err as Error).message || '操作失败，请重试'
    } finally {
      if (!this.disposed) this.saving = false
    }
  }

  clear(): void {
    this.error = ''
    this.notice = ''
  }
}


@Component
export struct Heading {
  @Prop label: string

  build() {
    Text(this.label).fontSize(VType.section).lineHeight('24fp').fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD)
  }
}

@Component
export struct SectionTitle {
  @Prop label: string
  icon: Resource = $r('sys.symbol.book')

  build() {
    Row({ space: VSpace.sm }) {
      SymbolGlyph(this.icon).fontSize(VSize.icon).fontColor([$r('app.color.accent')])
      Heading({ label: this.label }).flexShrink(1)
    }.constraintSize({ minHeight: 28, maxWidth: '100%' })
  }
}

@Component
export struct Caption {
  @Prop label: string

  build() {
    Text(this.label).fontSize(VType.control).lineHeight('20fp')
      .fontColor($r('app.color.muted')).wordBreak(WordBreak.BREAK_WORD)
  }
}

@Component
export struct Segment {
  @Prop labels: string[]
  @Prop selected: string
  choose: (label: string) => void = () => {}

  build() {
    VSegment({
      labels: this.labels,
      selected: this.labels.indexOf(this.selected),
      select: (index: number) => {
        if (this.labels[index] && this.labels[index] !== this.selected) this.choose(this.labels[index])
      }
    })
  }
}

@Component
export struct InputLine {
  @Prop label: string
  @Prop value: string
  @Prop limit: number = 120
  @Prop numeric: boolean = false
  @Prop decimal: boolean = false
  commit: () => void = () => {}
  write: (text: string) => void = () => {}

  build() {
    TextInput({ placeholder: this.label, text: this.value }).maxLength(this.limit).height(VSize.field)
      .fontSize(VType.body).placeholderColor($r('app.color.subtle'))
      .type(this.decimal ? InputType.NUMBER_DECIMAL : this.numeric ? InputType.Number : InputType.Normal)
      .accessibilityText(this.label)
      .onBlur(() => this.commit())
      .backgroundColor($r('app.color.field')).fontColor($r('app.color.ink'))
      .borderRadius(VRadius.field).onChange((v: string) => this.write(v))
  }
}

@Component
export struct ProposalText {
  @Prop @Watch('onBodyChange') body: string
  @State private expanded: boolean = false
  @State private multiline: boolean = false
  private lastWidth: number = 0
  private lastBody: string = ''

  private onBodyChange(): void {
    if (this.lastWidth > 0 && this.body !== this.lastBody) {
      this.measure(this.lastWidth)
    }
  }

  private measure(width: number): void {
    if (width <= 0) return
    if (this.lastWidth > 0 && Math.abs(width - this.lastWidth) < 2 && this.body === this.lastBody) return
    this.lastWidth = width
    this.lastBody = this.body
    const measure = this.getUIContext().getMeasureUtils()
    const full = measure.measureTextSize({
      textContent: this.body, fontSize: VType.body, lineHeight: '23fp', constraintWidth: width
    })
    const preview = measure.measureTextSize({
      textContent: this.body, fontSize: VType.body, lineHeight: '23fp', constraintWidth: width, maxLines: 2
    })
    this.multiline = Number(full.height) > Number(preview.height)
  }

  build() {
    Column() {
      Text(this.body).width('100%').fontColor($r('app.color.ink')).fontSize(VType.body).lineHeight('23fp').wordBreak(WordBreak.BREAK_WORD)
        .maxLines(this.expanded ? 100000 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onAreaChange((_old: Area, area: Area) => { this.measure(Number(area.width)) })
      if (this.multiline || this.expanded) {
        VAction({ label: this.expanded ? '收起' : '展开全文', mode: 'plain', tap: () => { this.expanded = !this.expanded } })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct Feedback {
  @ObjectLink phase: RequestState
  retry: () => void = () => {}

  build() {
    Column() {
      if (this.phase.saving || this.phase.loading) {
        LoadingProgress()
          .width(VSize.icon).height(VSize.icon).color($r('app.color.accent')).margin(VSpace.sm)
      }
      if (this.phase.loadError || this.phase.error || this.phase.notice) {
        Row({ space: 8 }) {
          Text(this.phase.error || this.phase.loadError || this.phase.notice).fontSize(VType.label)
            .fontColor(this.phase.error || this.phase.loadError ? $r('app.color.danger') : $r('app.color.deep'))
            .layoutWeight(1)
          if (this.phase.loadError && !this.phase.error) {
            VAction({ mode: 'plain', label: '重试', disabled: this.phase.loading, tap: this.retry })
          } else {
            VAction({ mode: 'plain', label: '关闭', tap: () => this.phase.clear() })
          }
        }.padding({ left: VSpace.lg, right: VSpace.sm }).backgroundColor($r('app.color.secondarySurface'))
      }
    }.width('100%').backgroundColor($r('app.color.surface'))
  }
}


@Component
export struct TimeChoice {
  @Prop label: string
  @Prop value: string
  @Prop optional: boolean = true
  write: (text: string) => void = () => {}

  private choose(): void {
    const time = this.value || '09:00'
    const selected = new Date(2026, 0, 1, Number(time.slice(0, 2)), Number(time.slice(3, 5)))
    this.getUIContext().showTimePickerDialog({
      selected: selected, useMilitaryTime: true,
      onAccept: (result: TimePickerResult) => {
        this.write(String(result.hour ?? 0).padStart(2, '0') + ':' + String(result.minute ?? 0).padStart(2, '0'))
      }
    })
  }

  build() {
    Row({ space: VSpace.xs }) {
      Text(this.label).fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
      VAction({ label: this.value || '选择时间', mode: this.value ? 'plain' : 'soft', tap: () => this.choose() })
      if (this.optional && this.value) {
        VIconButton({ glyph: $r('sys.symbol.xmark'), label: '清空' + this.label, tap: () => this.write('') })
      }
    }.width('100%').constraintSize({ minHeight: VSize.hit })
  }
}


export async function allowLeave(ui: UIContext, dirty: boolean, saving: boolean): Promise<boolean> {
  if (saving) return false
  if (!dirty) return true
  return new Promise<boolean>((resolve) => {
    ui.showAlertDialog({
      title: '有未保存的改动',
      message: '离开后将丢弃正在编辑的内容。',
      primaryButton: { value: '继续编辑', action: () => resolve(false) },
      secondaryButton: { value: '放弃改动', fontColor: $r('app.color.danger'), action: () => resolve(true) },
      cancel: () => resolve(false)
    })
  })
}
