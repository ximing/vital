import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius } from '../../design/Tokens'
import { LengthMetrics } from '@kit.ArkUI'
import { ReportImage } from './ReportImage'
import { Obj, str, num, obj, rows } from '../../core/Json'
import { articleAssetId, articleSpan, mediaUrl, webUrl, plainText, markedText, MarkedText, ReportLine } from './Model'

export class Block {
  kind: string
  parts: MarkedText[] = []
  url: string = ''
  label: string = ''
  attachmentId: string = ''
  imageRatio: number = 0
  indent: number = 0
  quote: boolean = false
  level: number = 0
  header: boolean = false
  cells: MarkedText[][][] = []
  widths: number[] = []
  align: string[] = []

  addRow(values: MarkedText[][]): void {
    const columns = Math.max(this.widths.length, values.length)
    for (let i = 0; i < columns; i++) {
      if (!values[i]) values.push([])
      const length = values[i].reduce((count: number, word: MarkedText) => count + word.text.length, 0)
      this.widths[i] = Math.max(this.widths[i] || 72, Math.min(260, 30 + length * 15))
    }
    this.cells.push(values)
  }

  constructor(kind: string) {
    this.kind = kind
  }
}

export function reportBlock(line: ReportLine): Block {
  const block = new Block(line.level ? 'heading' : line.kind)
  block.quote = line.kind === 'quote'
  block.indent = line.indent || 0
  block.level = line.level
  if (line.kind === 'table' && line.cells) {
    block.header = true
    block.align = line.align || []
    if (line.cellRuns) {
      for (const row of line.cellRuns) block.addRow(row)
    } else {
      for (const row of line.cells) block.addRow(row.map((cell: string) => markedText(cell)))
    }
  }
  block.parts = line.kind === 'codeBlock' ? [plainText(line.text)] : markedText(line.text)
  return block
}

function flatten(blocks: Obj[], assets: Obj[], target: Block[], depth: number, quote: boolean, prefix: string): void {
  if (depth > 32) return
  for (const node of blocks) {
    const kind = str(node, 'type')
    const content = rows(node, 'content')
    const attrs = obj(node, 'attrs')
    if (kind === 'blockquote') {
      flatten(content, assets, target, depth + 1, true, prefix)
    } else if (kind === 'bulletList' || kind === 'orderedList') {
      content.forEach((li: Obj, index: number) => {
        const marker = kind === 'orderedList' ? (num(attrs, 'start', 1) + index).toString() + '.  ' : '•  '
        flatten(rows(li, 'content'), assets, target, depth + 1, quote, marker)
      })
    } else if (kind === 'table') {
      const table = new Block('table')
      table.indent = Math.min(4, depth)
      for (const row of content) {
        const values: MarkedText[][] = []
        for (const cell of rows(row, 'content')) {
          const cells: Block[] = []
          flatten(rows(cell, 'content'), assets, cells, depth + 1, quote, '')
          const parts: MarkedText[] = []
          if (str(cell, 'type') === 'tableHeader' && !table.cells.length) table.header = true
          for (const c of cells) {
            if (parts.length) parts.push(plainText('\n'))
            if (c.url) {
              const file = plainText(c.label || '附件')
              file.link = c.url
              parts.push(file)
            }
            for (const part of c.parts) parts.push(part)
          }
          if (!table.cells.length) table.align.push(str(obj(cell, 'attrs'), 'textAlign', 'left'))
          values.push(parts)
        }
        table.addRow(values)
      }
      target.push(table)
    } else {
      const block = new Block(kind)
      block.indent = Math.min(4, depth)
      block.quote = quote
      block.level = num(attrs, 'level', 1)
      if (kind === 'image' || kind === 'video') {
        block.url = mediaUrl(str(attrs, 'src'), assets)
        block.attachmentId = articleAssetId(str(attrs, 'src'), assets)
        if (num(attrs, 'width') > 0 && num(attrs, 'height') > 0) {
          block.imageRatio = num(attrs, 'width') / num(attrs, 'height')
        }
        block.label = str(attrs, 'alt', kind === 'video' ? '播放视频' : '图片')
      } else {
        if (prefix) block.parts.push(plainText(prefix))
        for (const inline of content) {
          const text = str(inline, 'type') === 'hardBreak' ? '\n' : str(inline, 'text')
          block.parts.push(articleSpan(text, rows(inline, 'marks')))
        }
      }
      target.push(block)
    }
    prefix = ''
  }
}

// Construct only visible native rows, including on very long articles.
export class ReaderSource implements IDataSource {
  private listeners: DataChangeListener[] = []
  private blocks: Block[] = []
  private version: number = 0

  update(item: Obj): void {
    const blocks: Block[] = []
    const assets = rows(item, 'assets')
    for (const asset of assets) {
      const mime = str(asset, 'mime')
      if (!mime.startsWith('video/') && !mime.startsWith('audio/') && mime !== 'application/pdf') continue
      const file = new Block('file')
      file.url = webUrl(str(asset, 'url'))
      file.attachmentId = str(asset, 'attachmentId')
      file.label = str(asset, 'originalSrc').split('/').pop() || mime
      blocks.push(file)
    }
    const fileCount = blocks.length
    flatten(rows(obj(item, 'contentJson'), 'content'), assets, blocks, 0, false, '')
    if (blocks.length === fileCount && (!fileCount || str(item, 'extractedText') || str(item, 'excerpt'))) {
      const text = new Block('paragraph')
      text.parts.push(plainText(str(item, 'extractedText') || str(item, 'excerpt') || '这篇内容没有正文。'))
      blocks.push(text)
    }
    this.blocks = blocks
    this.version++
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }

  key(index: number): string {
    return this.version.toString() + '-' + index.toString()
  }

  totalCount(): number {
    return this.blocks.length
  }

  getData(index: number): Block {
    return this.blocks[index]
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((current: DataChangeListener) => current !== listener)
  }
}

@Component
export struct ReadingBlock {
  block: Block = new Block('paragraph')
  @Prop fontPx: number
  @Prop copyEnabled: boolean = true
  follow: (url: string) => void = () => {}
  reference: (line: ReportLine) => void = () => {}
  openFile: (url: string, id: string) => void = () => {}
  @State private tableWidth: number = 0

  // Keep columns aligned while the pane is resized, with horizontal scroll
  // only when the content is wider than the available viewport.
  private columnWidth(index: number): number {
    const widths = this.block.widths
    const ideal = widths.reduce((sum: number, n: number) => sum + n, 0)
    if (this.tableWidth >= ideal) return widths[index] + (this.tableWidth - ideal) / widths.length
    const floor = widths.length * 72
    if (this.tableWidth < floor || ideal === floor) return widths[index]
    return 72 + (widths[index] - 72) * (this.tableWidth - floor) / (ideal - floor)
  }

  private textSize(run: MarkedText): number {
    const base = this.block.kind === 'heading' ? this.fontPx + Math.max(1, 9 - this.block.level * 2) :
      this.block.kind === 'table' || this.block.kind === 'codeBlock' ? this.fontPx - 1 : this.fontPx
    return run.script ? Math.max(10, Math.round(base * 0.7)) : base
  }

  private shift(run: MarkedText): LengthMetrics {
    return LengthMetrics.fp(run.script === 'superscript' ? this.fontPx * 0.34 :
      run.script === 'subscript' ? -this.fontPx * 0.15 : 0)
  }

  @Builder
  private words(parts: MarkedText[], header: boolean, alignment: string) {
    Text() {
      ForEach(parts, (run: MarkedText) => {
        if (run.reference) {
          Span(run.text).fontColor($r('app.color.deep')).fontWeight(FontWeight.Medium)
            .decoration({ type: run.strike ? TextDecorationType.LineThrough : TextDecorationType.Underline })
            .onClick(() => { if (run.reference) this.reference(run.reference) })
        } else if (run.link) {
          Span(run.text).fontColor($r('app.color.accent'))
            .fontWeight(run.bold ? FontWeight.Bold :
              header || this.block.kind === 'heading' ? FontWeight.Medium : FontWeight.Normal)
            .fontSize(this.textSize(run)).baselineOffset(this.shift(run))
            .textBackgroundStyle({ color: run.highlight ? $r('app.color.accentSoft') : Color.Transparent, radius: 3 })
            .fontFamily(run.code || this.block.kind === 'codeBlock' ? 'monospace' : 'sans-serif')
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal).decoration({ type: run.strike ? TextDecorationType.LineThrough : TextDecorationType.Underline })
            .onClick(() => this.follow(run.link))
        } else {
          Span(run.text).fontSize(this.textSize(run)).baselineOffset(this.shift(run))
            .textBackgroundStyle({ color: run.highlight ? $r('app.color.accentSoft') : Color.Transparent, radius: 3 })
            .fontWeight(run.bold ? FontWeight.Bold :
              header || this.block.kind === 'heading' ? FontWeight.Medium : FontWeight.Normal)
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
            .fontFamily(run.code || this.block.kind === 'codeBlock' ? 'monospace' : 'sans-serif')
            .decoration({ type: run.strike ? TextDecorationType.LineThrough :
              run.underline ? TextDecorationType.Underline : TextDecorationType.None })
        }
      }, (_run: MarkedText, index: number) => index.toString())
    }.fontSize(this.block.kind === 'heading' ? this.fontPx + Math.max(1, 9 - this.block.level * 2) :
      this.block.kind === 'table' || this.block.kind === 'codeBlock' ? this.fontPx - 1 : this.fontPx)
    .textAlign(alignment === 'right' ? TextAlign.End : alignment === 'center' ? TextAlign.Center : TextAlign.Start)
    .lineHeight(Math.round(this.fontPx * (this.block.kind === 'heading' ? 1.9 : 1.8)).toString() + 'fp').fontColor(this.block.quote ? $r('app.color.muted') : $r('app.color.ink'))
    .fontFamily(this.block.kind === 'codeBlock' ? 'monospace' : 'sans-serif')
    .copyOption(this.copyEnabled ? CopyOptions.LocalDevice : CopyOptions.None)
  }

  @Builder
  private table() {
    Scroll() {
      Column() {
        ForEach(this.block.cells, (values: MarkedText[][], rowIndex: number) => {
          Row() {
            ForEach(values, (cell: MarkedText[], columnIndex: number) => {
              Column() {
                this.words(cell, rowIndex === 0 && this.block.header, this.block.align[columnIndex] || 'left')
              }.width(this.columnWidth(columnIndex))
              .padding({ top: VSpace.sm, bottom: VSpace.sm, left: VSpace.md, right: VSpace.md })
              .alignItems(this.block.align[columnIndex] === 'right' ? HorizontalAlign.End :
                this.block.align[columnIndex] === 'center' ? HorizontalAlign.Center : HorizontalAlign.Start)
            }, (_column: MarkedText[], columnIndex: number) => columnIndex.toString())
          }.alignItems(VerticalAlign.Top).backgroundColor(rowIndex === 0 && this.block.header ? $r('app.color.accentSoft') :
            (rowIndex % 2 === 0 ? $r('app.color.mutedSurface') : $r('app.color.elevated')))
        }, (_row: MarkedText[][], rowIndex: number) => rowIndex.toString())
      }.alignItems(HorizontalAlign.Start)
    }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      .edgeEffect(VScroll.edge, VScroll.nested)
      .borderRadius(VRadius.control).clip(true).scrollBar(BarState.Auto)
      .onAreaChange((_: Area, area: Area) => {
        const width = parseFloat(String(area.width))
        if (width > 0 && width !== this.tableWidth) this.tableWidth = width
      })
  }

  build() {
    Column() {
      if (this.block.kind === 'horizontalRule') {
        Divider().color($r('app.color.line'))
      } else if (this.block.kind === 'image') {
        if (this.block.attachmentId || this.block.url) {
          ReportImage({ imageId: this.block.attachmentId || this.block.url, initialUrl: this.block.url,
            initialRatio: this.block.imageRatio, label: this.block.label })
        } else {
          Text('图片不可用 · ' + this.block.label).fontSize(VType.label).fontColor($r('app.color.muted'))
        }
      } else if (this.block.kind === 'video' || this.block.kind === 'file') {
        Text(this.block.label + (this.block.url || this.block.attachmentId ? '  ↗' : '（附件不可用）')).fontSize(this.fontPx).fontColor($r('app.color.accent'))
          .constraintSize({ minHeight: VSize.hit }).padding(VSpace.sm).onClick(() => this.openFile(this.block.url, this.block.attachmentId))
      } else if (this.block.kind === 'table') {
        this.table()
      } else if (this.block.kind === 'codeBlock') {
        Scroll() {
          this.words(this.block.parts, false, 'left')
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
        .padding(VSpace.md).backgroundColor($r('app.color.field')).borderRadius(VRadius.control)
      } else if (this.block.quote) {
        Column() {
          this.words(this.block.parts, false, 'left')
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: VSpace.xs, bottom: VSpace.xs, left: VSpace.md })
        .border({ width: { left: 2 }, color: $r('app.color.accent') })
      } else {
        this.words(this.block.parts, false, 'left')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: this.block.indent * VSpace.md, top: this.block.kind === 'heading' ? VSpace.md : 2, bottom: VSpace.sm })
  }
}
