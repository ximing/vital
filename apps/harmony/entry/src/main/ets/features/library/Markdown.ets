import { LengthMetrics } from '@kit.ArkUI'
import { VRadius, VSpace, VSize } from '../../design/Tokens'
import { Obj } from '../../core/Json'
import { MarkedText, previewLines, ReportLine } from './Model'
import { Block, ReadingBlock, reportBlocks } from './Reader'
import { ReportImage } from './ReportImage'

// Shared by reports, captured notes and task notes. Scope to the surrounding
// pane, so folding the device never replaces an editor with a different page.
@Component
export struct Markdown {
  @Prop @Watch('parse') body: string
  @Prop @Watch('parse') embeds: Obj = {}
  @Prop fontPx: number = 16
  @Prop copyEnabled: boolean = true
  @State private blocks: Block[] = []
  follow: (url: string) => void = () => {}
  reference: (line: ReportLine) => void = () => {}

  aboutToAppear(): void {
    this.parse()
  }

  private parse(): void {
    this.blocks = reportBlocks(previewLines(this.body, this.embeds))
  }

  private blockKey(block: Block, index: number): string {
    const base = index.toString() + ':' + block.kind + ':' + block.id
    if (block.kind === 'image' || block.kind === 'inlineFlow') return base + ':' + block.fingerprint
    if (block.id) {
      return base + ':' + (block.line?.done ? '1' : '0') + (block.line?.gone ? '1' : '0') + ':' + block.fingerprint
    }
    return base + ':' + block.fingerprint
  }

  private chipDotColor(line: ReportLine): Resource {
    if (line.gone) return $r('app.color.subtle')
    return line.kind === 'task' ? $r('app.color.accent') : $r('app.color.blue')
  }

  private chipSurface(line: ReportLine): Resource {
    if (line.done || line.gone) return $r('app.color.mutedSurface')
    return line.kind === 'task' ? $r('app.color.accentSoft') : $r('app.color.blueSoft')
  }

  private chipTextColor(line: ReportLine): Resource {
    if (line.done || line.gone) return $r('app.color.muted')
    return line.kind === 'task' ? $r('app.color.deep') : $r('app.color.blue')
  }

  private chipAccessibility(line: ReportLine): string {
    return (line.kind === 'task' ? (line.done ? '已完成任务 ' : '未完成任务 ') : '收集 ') +
      line.text + (line.gone ? ' 已删除' : '')
  }

  private flowFontSize(level: number): number {
    return level > 0 ? this.fontPx + Math.max(1, 9 - level * 2) : this.fontPx
  }

  private markerWidth(marker: string): number {
    if (marker.length >= 4) return 38
    if (marker.length === 3) return 30
    return 22
  }

  @Builder
  private token(line: ReportLine) {
    Row() {
      Row({ space: VSpace.xs + 2 }) {
        Circle().width(8).height(8).fill(this.chipDotColor(line))
        Text(line.text + (line.gone ? '（已删除）' : ''))
          .fontSize(this.fontPx - 2).lineHeight((this.fontPx + 4).toString() + 'fp')
          .fontWeight(FontWeight.Medium).fontColor(this.chipTextColor(line))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
          .decoration({ type: line.done || line.gone ? TextDecorationType.LineThrough : TextDecorationType.None })
      }.padding({ top: 6, bottom: 6, left: VSpace.sm + 2, right: VSpace.md })
        .backgroundColor(this.chipSurface(line)).borderRadius(VRadius.pill)
        .alignItems(VerticalAlign.Center).constraintSize({ maxWidth: '100%' })
    }.width('100%').constraintSize({ minHeight: VSize.denseHit })
      .padding({ left: (line.indent || 0) * VSpace.md, top: 2, bottom: VSpace.xs })
      .alignItems(VerticalAlign.Center).enabled(!line.gone)
      .accessibilityGroup(true).accessibilityText(this.chipAccessibility(line))
      .onClick(() => this.reference(line))
  }

  @Builder
  private inlineChip(line: ReportLine) {
    Row({ space: VSpace.xs }) {
      Circle().width(7).height(7).fill(this.chipDotColor(line))
      Text(line.text + (line.gone ? '（已删除）' : ''))
        .fontSize(this.fontPx - 2).lineHeight((this.fontPx + 2).toString() + 'fp')
        .fontWeight(FontWeight.Medium).fontColor(this.chipTextColor(line))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        .decoration({ type: line.done || line.gone ? TextDecorationType.LineThrough : TextDecorationType.None })
    }.padding({ top: 3, bottom: 3, left: VSpace.sm, right: VSpace.sm + 2 })
      .backgroundColor(this.chipSurface(line)).borderRadius(VRadius.pill)
      .alignItems(VerticalAlign.Center).constraintSize({ maxWidth: '100%' })
      .enabled(!line.gone)
      .accessibilityGroup(true).accessibilityText(this.chipAccessibility(line))
      .onClick(() => this.reference(line))
  }

  @Builder
  private inlineText(seg: Block, level: number, quote: boolean) {
    Text() {
      ForEach(seg.parts, (run: MarkedText) => {
        if (run.link) {
          Span(run.text)
            .fontColor($r('app.color.accent'))
            .fontWeight(run.bold ? FontWeight.Bold : level > 0 ? FontWeight.Medium : FontWeight.Normal)
            .textBackgroundStyle({
              color: run.highlight ? $r('app.color.accentSoft') : run.code ? $r('app.color.mutedSurface') : Color.Transparent,
              radius: run.code && !run.highlight ? 4 : 3
            })
            .fontFamily(run.code ? 'monospace' : 'sans-serif')
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
            .decoration({ type: run.strike ? TextDecorationType.LineThrough : TextDecorationType.Underline })
            .onClick(() => this.follow(run.link))
        } else {
          Span(run.text)
            .textBackgroundStyle({
              color: run.highlight ? $r('app.color.accentSoft') : run.code ? $r('app.color.mutedSurface') : Color.Transparent,
              radius: run.code && !run.highlight ? 4 : 3
            })
            .fontWeight(run.bold ? FontWeight.Bold : level > 0 ? FontWeight.Medium : FontWeight.Normal)
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
            .fontFamily(run.code ? 'monospace' : 'sans-serif')
            .decoration({ type: run.strike ? TextDecorationType.LineThrough :
              run.underline ? TextDecorationType.Underline : TextDecorationType.None })
        }
      }, (_run: MarkedText, idx: number) => idx.toString())
    }.fontSize(this.flowFontSize(level))
      .lineHeight(Math.round(this.fontPx * (level > 0 ? 1.9 : 1.8)).toString() + 'fp')
      .fontColor(quote ? $r('app.color.muted') : $r('app.color.ink'))
      .copyOption(this.copyEnabled ? CopyOptions.LocalDevice : CopyOptions.None)
  }

  @Builder
  private inlineFlowContent(block: Block) {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
      space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } }) {
      ForEach(block.inlineItems, (seg: Block) => {
        if (seg.id && seg.line) {
          this.inlineChip(seg.line)
        } else {
          this.inlineText(seg, block.level, block.quote)
        }
      }, (seg: Block, idx: number) => idx.toString() + ':' + seg.kind + ':' + seg.id + ':' +
        (seg.line?.done ? '1' : '0') + (seg.line?.gone ? '1' : '0') + ':' + seg.fingerprint)
    }.width('100%')
  }

  @Builder
  private inlineFlowBody(block: Block) {
    if (block.marker) {
      Row({ space: VSpace.xs }) {
        Text(block.marker)
          .width(this.markerWidth(block.marker))
          .fontSize(this.fontPx)
          .lineHeight(Math.round(this.fontPx * 1.8).toString() + 'fp')
          .fontColor(block.quote ? $r('app.color.muted') : $r('app.color.subtle'))
          .textAlign(TextAlign.End)
        Column() {
          this.inlineFlowContent(block)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').alignItems(VerticalAlign.Top)
    } else {
      this.inlineFlowContent(block)
    }
  }

  @Builder
  private inlineFlow(block: Block) {
    Column() {
      if (block.quote) {
        Column() {
          this.inlineFlowBody(block)
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ top: VSpace.xs, bottom: block.quoteContinue ? VSpace.sm : VSpace.xs, left: VSpace.md })
          .border({ width: { left: 2 }, color: $r('app.color.accent') })
      } else {
        this.inlineFlowBody(block)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({
        left: block.indent * VSpace.md,
        top: block.level > 0 ? VSpace.md : block.quote && block.quoteFollow ? 0 : 2,
        bottom: block.quote && block.quoteContinue ? 0 : VSpace.sm
      })
  }

  build() {
    Column() {
      ForEach(this.blocks, (block: Block) => {
        if (block.kind === 'image') {
          Column() {
            ReportImage({ imageId: block.id, label: block.label })
          }.width('100%').padding({ top: 2, bottom: VSpace.sm })
        } else if (block.kind === 'inlineFlow') {
          this.inlineFlow(block)
        } else if (block.id && block.line) {
          this.token(block.line)
        } else {
          ReadingBlock({ block: block, fontPx: this.fontPx, copyEnabled: this.copyEnabled, follow: this.follow, reference: this.reference })
        }
      }, (block: Block, index: number) => this.blockKey(block, index))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
