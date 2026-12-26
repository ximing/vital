import { VRadius, VSpace, VSize } from '../../design/Tokens'
import { Obj } from '../../core/Json'
import { previewLines, ReportLine } from './Model'
import { ReadingBlock, reportBlock } from './Reader'
import { ReportImage } from './ReportImage'

// Shared by reports, captured notes and task notes. Scope to the surrounding
// pane, so folding the device never replaces an editor with a different page.
@Component
export struct Markdown {
  @Prop @Watch('parse') body: string
  @Prop @Watch('parse') embeds: Obj = {}
  @Prop fontPx: number = 16
  @Prop copyEnabled: boolean = true
  @State private lines: ReportLine[] = []
  follow: (url: string) => void = () => {}
  reference: (line: ReportLine) => void = () => {}

  aboutToAppear(): void {
    this.parse()
  }

  private parse(): void {
    this.lines = previewLines(this.body, this.embeds)
  }

  @Builder
  private token(line: ReportLine) {
    Row({ space: VSpace.sm }) {
      if (line.kind === 'task' && !line.done) {
        Row().width(16).height(16).borderRadius(5)
          .border({ width: 1.5, color: line.gone ? $r('app.color.muted') : $r('app.color.deep') })
      } else {
        SymbolGlyph(line.kind === 'task' ? $r('sys.symbol.checkmark_circle') : $r('sys.symbol.bookmark'))
          .fontSize(VSize.icon).fontColor([line.gone ? $r('app.color.muted') : $r('app.color.deep')])
      }
      Text(line.text + (line.gone ? '（已删除）' : '')).fontSize(this.fontPx - 1).lineHeight((this.fontPx + VSpace.sm).toString() + 'fp')
        .fontColor(line.gone ? $r('app.color.muted') : $r('app.color.deep')).layoutWeight(1)
        .decoration({ type: line.done || line.gone ? TextDecorationType.LineThrough : TextDecorationType.None })
    }.width('100%').constraintSize({ minHeight: VSize.hit }).padding({ top: VSpace.sm, bottom: VSpace.sm, left: VSpace.md, right: VSpace.md })
    .backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.control).enabled(!line.gone)
    .accessibilityGroup(true).accessibilityText((line.kind === 'task' ? (line.done ? '已完成任务 ' : '未完成任务 ') :
      '收集 ') + line.text + (line.gone ? ' 已删除' : '')).onClick(() => this.reference(line))
  }

  build() {
    Column({ space: VSpace.xs }) {
      ForEach(this.lines, (line: ReportLine) => {
        if (line.kind === 'image') {
          ReportImage({ imageId: line.id, label: line.text })
        } else if (line.id) {
          this.token(line)
        } else {
          ReadingBlock({ block: reportBlock(line), fontPx: this.fontPx, copyEnabled: this.copyEnabled, follow: this.follow, reference: this.reference })
        }
      }, (line: ReportLine, index: number) => index.toString() + JSON.stringify(line))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
