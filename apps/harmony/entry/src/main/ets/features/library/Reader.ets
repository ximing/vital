import { Obj, str, num, obj, rows } from '../../core/Json'
import { mediaUrl, webUrl, plainText, markedText, MarkedText, ReportLine } from './Model'

export class Block {
  kind: string
  parts: MarkedText[] = []
  url: string = ''
  label: string = ''
  indent: number = 0
  quote: boolean = false

  constructor(kind: string) {
    this.kind = kind
  }
}

export function reportBlock(line: ReportLine): Block {
  const block = new Block(line.level ? 'heading' : line.kind)
  block.quote = line.kind === 'quote'
  block.indent = block.quote ? 1 : 0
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
      for (const row of content) {
        const rowBlock = new Block('tableRow')
        for (const cell of rows(row, 'content')) {
          const cells: Block[] = []
          flatten(rows(cell, 'content'), assets, cells, depth + 1, quote, '')
          if (rowBlock.parts.length > 0) rowBlock.parts.push(plainText('    │    '))
          for (const c of cells) {
            if (c.url) {
              const file = plainText(c.label || '附件')
              file.link = c.url
              rowBlock.parts.push(file)
            }
            for (const part of c.parts) {
              if (str(cell, 'type') === 'tableHeader') part.bold = true
              rowBlock.parts.push(part)
            }
          }
        }
        target.push(rowBlock)
      }
    } else {
      const block = new Block(kind)
      block.indent = Math.min(4, depth)
      block.quote = quote
      if (kind === 'image' || kind === 'video') {
        block.url = mediaUrl(str(attrs, 'src'), assets)
        block.label = str(attrs, 'alt', kind === 'video' ? '播放视频' : '图片')
      } else {
        if (prefix) block.parts.push(plainText(prefix))
        for (const inline of content) {
          const run = plainText(str(inline, 'type') === 'hardBreak' ? '\n' : str(inline, 'text'))
          for (const mark of rows(inline, 'marks')) {
            const type = str(mark, 'type')
            if (type === 'link') run.link = webUrl(str(obj(mark, 'attrs'), 'href'))
            if (type === 'bold') run.bold = true
            if (type === 'italic') run.italic = true
            if (type === 'strike') run.strike = true
            if (type === 'code') run.code = true
            if (type === 'underline') run.underline = true
          }
          block.parts.push(run)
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
      file.label = str(asset, 'originalSrc').split('/').pop() || mime
      blocks.push(file)
    }
    flatten(rows(obj(item, 'contentJson'), 'content'), assets, blocks, 0, false, '')
    if (blocks.length === 0) {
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
  follow: (url: string) => void = () => {}
  @State private failed: boolean = false

  @Builder
  private words() {
    Text() {
      ForEach(this.block.parts, (run: MarkedText) => {
        if (run.link) {
          Span(run.text).fontColor($r('app.color.accent')).decoration({ type: TextDecorationType.Underline })
            .onClick(() => this.follow(run.link))
        } else {
          Span(run.text)
            .fontWeight(run.bold || this.block.kind === 'heading' ? FontWeight.Bold : FontWeight.Normal)
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
            .fontFamily(run.code || this.block.kind === 'codeBlock' ? 'monospace' : 'sans-serif')
            .decoration({ type: run.strike ? TextDecorationType.LineThrough :
              run.underline ? TextDecorationType.Underline : TextDecorationType.None })
        }
      }, (_run: MarkedText, index: number) => index.toString())
    }.fontSize(this.block.kind === 'heading' ? this.fontPx + 5 : this.fontPx)
    .lineHeight(this.fontPx * 1.7).fontColor(this.block.quote ? $r('app.color.muted') : $r('app.color.ink'))
    .fontFamily(this.block.kind === 'codeBlock' ? 'monospace' : 'sans-serif')
    .copyOption(CopyOptions.InApp)
  }

  build() {
    Column() {
      if (this.block.kind === 'horizontalRule') {
        Divider().color($r('app.color.line'))
      } else if (this.block.kind === 'image') {
        if (!this.block.url || this.failed) {
          Text('图片不可用 · ' + this.block.label).fontSize(14).fontColor($r('app.color.muted'))
        } else {
          Image(this.block.url).width('100%').autoResize(true).objectFit(ImageFit.Contain).borderRadius(10)
            .accessibilityText(this.block.label).onError(() => { this.failed = true })
        }
      } else if (this.block.kind === 'video' || this.block.kind === 'file') {
        Text(this.block.label + (this.block.url ? '  ↗' : '（附件不可用）')).fontSize(16).fontColor($r('app.color.accent'))
          .padding(10).onClick(() => this.follow(this.block.url))
      } else if (this.block.kind === 'codeBlock' || this.block.kind === 'tableRow') {
        Scroll() {
          this.words()
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .padding(10).backgroundColor($r('app.color.mutedSurface')).borderRadius(10)
      } else {
        this.words()
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: this.block.indent * 10, top: this.block.kind === 'heading' ? 14 : 2, bottom: 8 })
  }
}
