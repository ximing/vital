import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { common } from '@kit.AbilityKit'
import { formats, formatSelection, webUrl } from '../library/Model'
import { Markdown } from '../library/Markdown'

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
        Row({ space: VSpace.xs }) {
          ForEach(formats, (name: string, index: number) => {
            VAction({ mode: 'choice', label: name, tap: () => this.apply(index) })
          }, (name: string) => name)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
        .edgeEffect(VScroll.edge, VScroll.nested)
    } else {
      TextInput({ text: this.href, placeholder: 'https://…' }).type(InputType.URL)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.field')).height(VSize.field).borderRadius(VRadius.field)
        .maxLength(2048).onChange((s: string) => { this.href = s }).onSubmit(() => this.apply(9))
      Row({ space: VSpace.sm }) {
        VAction({ label: '取消', tap: () => {
          this.href = ''
          this.problem = ''
          this.linkOpen = false
          this.focus(this.start, this.end)
        } })
        VAction({ mode: 'plain', label: '插入链接', tap: () => this.apply(9) })
      }
    }
  }

  build() {
    Column({ space: VSpace.xs }) {
      if (this.editing || this.value.trim()) {
        Row() {
          Text('备注').fontSize(VType.control).fontColor($r('app.color.subtle')).layoutWeight(1)
          VAction({ mode: 'plain', label: this.editing ? '预览' : '编辑', tap: () => {
            if (this.editing) this.finish()
            else this.begin()
          } })
        }.width('100%')
      }
      if (this.editing) {
        this.markupBar()
        TextArea({ text: this.value, controller: this.controller, placeholder: '输入 Markdown 备注' })
          .id(this.editorId).fontSize(VType.body).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.field')).borderRadius(VRadius.field).padding(VSpace.md).maxLength(50000)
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
            Markdown({ body: this.value, fontPx: VType.label, follow: (link: string) => this.follow(link) })
          } else {
            Text('添加备注').fontSize(VType.body).fontColor($r('app.color.muted')).width('100%')
          }
        }.width('100%').padding({ bottom: VSpace.sm }).constraintSize({ minHeight: VSize.hit })
          .alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
          .onClick(() => this.begin())
      }
      if (this.problem) {
        Text(this.problem).fontSize(VType.control).fontColor($r('app.color.danger'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
