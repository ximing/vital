import { common } from '@kit.AbilityKit'
import { formats, formatSelection, webUrl } from '../library/Model'
import { Markdown } from '../library/Markdown'
import { Chip } from './Controls'

// Keep the selection in UTF-16 units. Focusing the URL field must not collapse the original range.
@Component
export struct TaskNotes {
  @Prop value: string
  @Prop editorId: string
  @Prop paneWidth: number
  change: (value: string) => void = () => {}
  commit: () => void = () => {}
  @State private editing: boolean = false
  @State private linkOpen: boolean = false
  @State private href: string = ''
  @State private problem: string = ''
  private controller: TextAreaController = new TextAreaController()
  private start: number = 0
  private end: number = 0
  private restore: number = -1
  private version: number = 0

  aboutToDisappear(): void {
    clearTimeout(this.restore)
    this.version++
  }

  private focus(start: number, end: number): void {
    this.start = start
    this.end = end
    const seq = ++this.version
    clearTimeout(this.restore)
    this.restore = setTimeout(() => {
      if (seq !== this.version || !this.editing || this.linkOpen) return
      this.getUIContext().getFocusController().requestFocus(this.editorId)
      this.controller.setTextSelection(start, end)
    }, 35)
  }

  private begin(): void {
    this.editing = true
    this.focus(this.value.length, this.value.length)
  }

  private finish(): void {
    this.getUIContext().getFocusController().clearFocus()
    this.editing = false
    this.linkOpen = false
    this.problem = ''
    this.href = ''
    this.commit()
  }

  private apply(index: number): void {
    if (index === 9 && !this.linkOpen) {
      this.linkOpen = true
      this.problem = ''
      return
    }
    if (index === 9 && !webUrl(this.href)) {
      this.problem = '请输入有效的 HTTP 或 HTTPS 链接'
      return
    }
    const result = formatSelection(this.value, this.start, this.end, index, this.href)
    if (result.value.length > 50000) {
      this.problem = '备注最多 50000 个字符'
      return
    }
    this.problem = ''
    this.linkOpen = false
    this.href = ''
    this.change(result.value)
    this.focus(result.start, result.end)
  }

  private async follow(url: string): Promise<void> {
    const link = webUrl(url)
    if (!link) return
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.openLink(link)
    } catch {
      this.problem = '无法打开该链接'
    }
  }

  @Builder
  markupBar() {
    if (!this.linkOpen) {
      Scroll() {
        Row({ space: 6 }) {
          ForEach(formats, (name: string, index: number) => {
            Chip({ label: name, tap: () => this.apply(index) })
          }, (name: string) => name)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
    } else {
      TextInput({ text: this.href, placeholder: 'https://…' }).type(InputType.URL)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.mutedSurface')).height(48)
        .maxLength(2048).onChange((s: string) => { this.href = s }).onSubmit(() => this.apply(9))
      Row({ space: 8 }) {
        Chip({ label: '取消', tap: () => {
          this.href = ''
          this.problem = ''
          this.linkOpen = false
          this.focus(this.start, this.end)
        } })
        Chip({ label: '插入链接', active: true, tap: () => this.apply(9) })
      }
    }
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Text('备注').fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted')).layoutWeight(1)
        Button(this.editing ? '完成编辑' : '编辑').height(44).fontSize(14).fontColor($r('app.color.deep'))
          .backgroundColor(Color.Transparent).onClick(() => {
            if (this.editing) this.finish()
            else this.begin()
          })
      }.width('100%')
      if (this.editing) {
        this.markupBar()
        TextArea({ text: this.value, controller: this.controller, placeholder: '输入 Markdown 备注' })
          .id(this.editorId).fontSize(16).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.elevated')).maxLength(50000)
          .constraintSize({ minHeight: 130, maxHeight: this.paneWidth >= 540 ? 440 : 270 })
          .onTextSelectionChange((a: number, b: number) => {
            if (!this.linkOpen) {
              this.start = a
              this.end = b
            }
          })
          .onChange((s: string) => {
            this.version++
            this.problem = ''
            this.change(s)
          })
          .onBlur(() => this.commit())
      } else {
        Column() {
          if (this.value.trim()) {
            Markdown({ body: this.value, follow: (link: string) => this.follow(link) })
          } else {
            Text('添加备注').fontSize(16).fontColor($r('app.color.muted')).width('100%')
          }
        }.width('100%').padding({ top: 10, bottom: 12, left: 14, right: 14 }).constraintSize({ minHeight: 52 })
          .alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
          .borderRadius(16).backgroundColor($r('app.color.elevated')).onClick(() => this.begin())
      }
      if (this.problem) {
        Text(this.problem).fontSize(13).fontColor($r('app.color.danger'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
