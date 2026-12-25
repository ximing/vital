import { UIContext } from '@kit.ArkUI'

import { Obj, str } from '../../core/Json'
import { api } from '../../core/Api'
import { dateAtZone } from './Models'

export function today(): string {
  return dateAtZone(str(api.user, 'timezone', 'Asia/Shanghai'))
}

export function stamp(value: string): string {
  if (!value || !Number.isFinite(Date.parse(value))) return ''
  return new Intl.DateTimeFormat('zh-CN', {
    timeZone: str(api.user, 'timezone', 'Asia/Shanghai'),
    month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false
  }).format(new Date(value))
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
  private sequence: number = 0

  // Keep a slow response from replacing a more recent month or a refreshed list.
  async load(work: () => Promise<Obj[]>, apply: (data: Obj[]) => void): Promise<void> {
    const ticket = ++this.sequence
    this.loading = true
    try {
      const next = await work()
      if (ticket === this.sequence) {
        apply(next)
        this.loadError = ''
      }
    } catch (err) {
      if (ticket === this.sequence) this.loadError = (err as Error).message || '读取失败'
    } finally {
      if (ticket === this.sequence) this.loading = false
    }
  }

  async save(work: () => Promise<void>, message: string = '已保存'): Promise<void> {
    if (this.saving) return
    this.saving = true
    this.error = ''
    this.notice = ''
    try {
      await work()
      this.notice = message
    } catch (err) {
      this.error = (err as Error).message || '操作失败，请重试'
    } finally {
      this.saving = false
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
    Text(this.label).fontSize(18).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
  }
}

@Component
export struct Caption {
  @Prop label: string

  build() {
    Text(this.label).fontSize(13).lineHeight(20).fontColor($r('app.color.muted'))
  }
}

@Component
export struct Action {
  @Prop label: string
  @Prop active: boolean = false
  @Prop danger: boolean = false
  tap: () => void = () => {}

  build() {
    Button(this.label, { type: ButtonType.Capsule })
      .fontSize(14).height(38).padding({ left: 13, right: 13 })
      .constraintSize({ maxWidth: '100%' }).margin({ right: 6, bottom: 6 })
      .fontColor(this.danger ? $r('app.color.danger') : this.active ? $r('app.color.onAccent') : $r('app.color.deep'))
      .backgroundColor(this.active ? $r('app.color.accent') : $r('app.color.accentSoft'))
      .onClick(() => this.tap())
  }
}

@Component
export struct InputLine {
  @Prop label: string
  @Prop value: string
  @Prop limit: number = 120
  write: (text: string) => void = () => {}

  build() {
    TextInput({ placeholder: this.label, text: this.value }).maxLength(this.limit).height(46)
      .backgroundColor($r('app.color.mutedSurface')).fontColor($r('app.color.ink'))
      .borderRadius(12).onChange((v: string) => this.write(v))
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
          .width(21).height(21).color($r('app.color.accent')).margin(6)
      }
      if (this.phase.loadError || this.phase.error || this.phase.notice) {
        Row({ space: 8 }) {
          Text(this.phase.error || this.phase.loadError || this.phase.notice).fontSize(14)
            .fontColor(this.phase.error || this.phase.loadError ? $r('app.color.danger') : $r('app.color.deep'))
            .layoutWeight(1)
          if (this.phase.loadError && !this.phase.error) {
            Action({ label: '重试', tap: this.retry })
          } else {
            Action({ label: '关闭', tap: () => this.phase.clear() })
          }
        }.padding({ left: 16, right: 10, top: 6 })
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
    Row({ space: 8 }) {
      Text(this.label).fontSize(15).fontColor($r('app.color.ink')).layoutWeight(1)
      Action({ label: this.value || '选择时间', tap: () => this.choose() })
      if (this.optional && this.value) {
        Button('×').padding(0).fontSize(20).height(38).width(38)
          .fontColor($r('app.color.muted')).backgroundColor($r('app.color.mutedSurface'))
          .accessibilityText('清空' + this.label).onClick(() => this.write(''))
      }
    }.width('100%')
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
