import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { api } from '../../core/Api'
import { Obj, rows, str, flag, num } from '../../core/Json'
import { notice, Issue } from './Controls'

const sections: string[] = ['completed', 'carried', 'captured', 'habitProgress']
const headings: string[] = ['已完成', '结转', '收集', '习惯']

@Component
export struct Review {
  @Prop reportId: string
  @Prop @Watch('refresh') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private review: Obj = {}
  @State private sending: boolean = false
  @State private open: string[] = []
  @State private error: string = ''
  private generation: number = 0

  aboutToAppear(): void {
    this.refresh()
  }

  aboutToDisappear(): void {
    this.generation++
  }

  private async refresh(): Promise<void> {
    const serial = ++this.generation
    try {
      const next = await api.get('/reports/' + encodeURIComponent(this.reportId) + '/review')
      if (serial !== this.generation) return
      this.review = next
      this.error = ''
    } catch (err) {
      if (serial === this.generation) this.error = (err as Error).message
    }
  }

  private async change(row: Obj): Promise<void> {
    if (this.sending || flag(row, 'deleted')) return
    const id = str(row, 'taskId')
    const path = '/tasks/' + encodeURIComponent(id)
    const completion = str(row, 'completionId')
    this.sending = true
    try {
      if (completion) await api.post(path + '/uncomplete', { completionId: completion })
      else if (str(row, 'status') !== 'done') await api.post(path + '/complete', {})
      else this.go('task', id)
    } catch (err) {
      notice(this.getUIContext(), (err as Error).message)
    } finally {
      this.sending = false
    }
  }

  private toggle(key: string): void {
    this.open = this.open.includes(key) ? this.open.filter((name: string) => name !== key) : this.open.concat([key])
  }

  private clock(iso: string): string {
    const date = new Date(iso)
    if (!Number.isFinite(date.getTime())) return ''
    return new Intl.DateTimeFormat('en-GB', {
      timeZone: str(api.user, 'timezone', 'UTC'), hour: '2-digit', minute: '2-digit', hour12: false
    }).format(date)
  }

  private openItem(item: Obj): void {
    if (flag(item, 'deleted')) return
    if (str(item, 'inboxId')) this.go('article', str(item, 'inboxId'))
    else if (str(item, 'taskId')) this.go('task', str(item, 'taskId'))
    else this.go('habits', '')
  }

  private dotColor(key: string): Resource {
    if (key === 'completed') return $r('app.color.accent')
    if (key === 'carried') return $r('app.color.blue')
    if (key === 'captured') return $r('app.color.amber')
    return $r('app.color.deep')
  }

  @Builder
  private section(key: string, index: number) {
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.sm }) {
        Circle().width(7).height(7).fill(this.dotColor(key))
        Text(headings[index]).fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        Text(rows(this.review, key).length.toString()).fontSize(VType.control).fontColor($r('app.color.subtle'))
        SymbolGlyph(this.open.includes(key) ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(VType.caption).fontColor([$r('app.color.subtle')])
      }.width('100%').constraintSize({ minHeight: VSize.hit }).padding({ left: VSpace.md, right: VSpace.md })
        .accessibilityGroup(true)
        .accessibilityText(headings[index] + ' ' + rows(this.review, key).length.toString() +
          (this.open.includes(key) ? '，已展开' : '，已折叠')).onClick(() => this.toggle(key))
      if (this.open.includes(key)) {
        Column({ space: 2 }) {
          if (!rows(this.review, key).length) {
            Text('本期没有记录').fontSize(VType.control).fontColor($r('app.color.subtle')).margin({ bottom: 6 })
          }
          ForEach(rows(this.review, key), (item: Obj) => {
            Row({ space: VSpace.sm }) {
              if (key === 'completed') {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontColor([$r('app.color.accent')]).fontSize(16)
              } else if (key === 'carried' && !flag(item, 'deleted')) {
                VAction({ label: str(item, 'completionId') ? '撤销' : str(item, 'status') === 'done' ? '已完成' : '完成',
                  mode: 'plain', disabled: this.sending, tap: () => this.change(item) })
              }
              Text(str(item, 'title')).fontSize(VType.label).fontColor($r('app.color.ink')).lineHeight('21fp').layoutWeight(1)
                .constraintSize({ minHeight: VSize.denseHit }).enabled(!flag(item, 'deleted'))
                .decoration({ type: flag(item, 'deleted') || (key === 'carried' && str(item, 'status') === 'done') ?
                  TextDecorationType.LineThrough : TextDecorationType.None })
                .onClick(() => this.openItem(item))
              if (key === 'habitProgress') {
                Text(num(item, 'done').toString() + (num(item, 'target') ? ' / ' + num(item, 'target').toString() : ' 次'))
                  .fontSize(VType.control).fontColor($r('app.color.deep'))
              } else if (flag(item, 'deleted')) {
                Text('已删除').fontSize(VType.control).fontColor($r('app.color.muted'))
              } else if (key === 'completed' && str(item, 'completedAt')) {
                Text(this.clock(str(item, 'completedAt'))).fontSize(VType.caption).fontColor($r('app.color.subtle'))
              } else if (key === 'carried' && str(item, 'status') === 'done' && str(item, 'completedAt')) {
                Text('后续完成').fontSize(VType.caption).fontColor($r('app.color.subtle'))
              } else if (key === 'captured') {
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
              }
            }.width('100%')
          }, (item: Obj, i: number) => i.toString() + str(item, 'taskId') + str(item, 'inboxId') + str(item, 'title') +
            str(item, 'status') + str(item, 'completedAt') + str(item, 'completionId') + String(flag(item, 'deleted')) + num(item, 'done').toString())
        }.width('100%').padding({ left: VSpace.md, right: VSpace.md, bottom: VSpace.sm })
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  build() {
    Column({ space: VSpace.sm }) {
      if (this.error) {
        Issue({ message: this.error, retry: () => this.refresh() })
      }
      Column() {
        ForEach(sections, (key: string, index: number) => {
          if (index > 0) {
            Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ left: VSpace.md })
          }
          this.section(key, index)
        }, (key: string) => key)
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle).clip(true)
    }.width('100%').padding({ bottom: VSpace.sm })
  }
}
