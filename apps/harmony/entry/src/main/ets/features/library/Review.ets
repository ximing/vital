import { api } from '../../core/Api'
import { Obj, rows, str, flag, num } from '../../core/Json'
import { notice, Chip, Issue } from './Controls'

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

  @Builder
  private section(key: string, index: number) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(headings[index]).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        Text(rows(this.review, key).length.toString()).fontSize(16).fontColor($r('app.color.deep'))
        SymbolGlyph(this.open.includes(key) ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(15).fontColor([$r('app.color.muted')])
      }.width('100%').constraintSize({ minHeight: 48 }).accessibilityGroup(true)
      .accessibilityText(headings[index] + ' ' + rows(this.review, key).length.toString() +
        (this.open.includes(key) ? '，已展开' : '，已折叠')).onClick(() => this.toggle(key))
      if (this.open.includes(key)) {
        if (!rows(this.review, key).length) {
          Text('本期没有记录').fontSize(14).fontColor($r('app.color.muted')).margin({ bottom: 6 })
        }
        ForEach(rows(this.review, key), (item: Obj) => {
          Row({ space: 8 }) {
            if (key === 'completed') {
              SymbolGlyph($r('sys.symbol.checkmark_circle')).fontColor([$r('app.color.deep')]).fontSize(18)
            } else if (key === 'carried' && !flag(item, 'deleted')) {
              Chip({ label: str(item, 'completionId') ? '撤销' : str(item, 'status') === 'done' ? '已完成' : '完成',
                disabled: this.sending, action: () => this.change(item) })
            }
            Text(str(item, 'title')).fontSize(15).fontColor($r('app.color.ink')).lineHeight(22).layoutWeight(1)
              .constraintSize({ minHeight: 44 }).enabled(!flag(item, 'deleted'))
              .decoration({ type: flag(item, 'deleted') || (key === 'carried' && str(item, 'status') === 'done') ?
                TextDecorationType.LineThrough : TextDecorationType.None })
              .onClick(() => this.openItem(item))
            if (key === 'habitProgress') {
              Text(num(item, 'done').toString() + (num(item, 'target') ? ' / ' + num(item, 'target').toString() : ' 次'))
                .fontSize(13).fontColor($r('app.color.deep'))
            } else if (flag(item, 'deleted')) {
              Text('已删除').fontSize(13).fontColor($r('app.color.muted'))
            } else if (key === 'completed' && str(item, 'completedAt')) {
              Text(this.clock(str(item, 'completedAt'))).fontSize(13).fontColor($r('app.color.muted'))
            } else if (key === 'carried' && str(item, 'status') === 'done' && str(item, 'completedAt')) {
              Text('后续完成').fontSize(13).fontColor($r('app.color.muted'))
            } else if (key === 'captured') {
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([$r('app.color.muted')])
            }
          }.width('100%')
        }, (item: Obj, i: number) => i.toString() + str(item, 'taskId') + str(item, 'inboxId') + str(item, 'title') +
          str(item, 'status') + str(item, 'completedAt') + str(item, 'completionId') + String(flag(item, 'deleted')) + num(item, 'done').toString())
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  build() {
    Column() {
      if (this.error) {
        Issue({ message: this.error, retry: () => this.refresh() })
      }
      ForEach(sections, (key: string, index: number) => {
        this.section(key, index)
      }, (key: string) => key)
    }.width('100%').padding({ left: 15, right: 15, top: 6, bottom: 6 })
    .borderRadius(16).backgroundColor($r('app.color.surface'))
  }
}
