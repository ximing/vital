import { api } from '../../core/Api'
import { Obj, obj, rows, str } from '../../core/Json'
import { Chip, Issue } from './Controls'

@Component
export struct SearchPanel {
  @Prop selectedId: string = ''
  @Prop kind: string = ''
  choose: (kind: string, id: string) => void = () => {}
  @State private query: string = ''
  @State private found: Obj[] = []
  @State private busy: boolean = false
  @State private error: string = ''
  @State private cursor: string = ''
  private generation: number = 0
  private timer: number = -1

  aboutToDisappear(): void {
    clearTimeout(this.timer)
    this.generation++
  }

  private edit(value: string, immediate: boolean): void {
    clearTimeout(this.timer)
    this.generation++
    this.query = value
    this.error = ''
    this.cursor = ''
    this.found = []
    this.busy = value.trim().length > 0
    if (this.busy) this.timer = setTimeout(() => { this.load(false) }, immediate ? 0 : 180)
  }

  private async load(more: boolean): Promise<void> {
    const serial = ++this.generation
    this.busy = true
    this.error = ''
    const input: Obj = { q: this.query.trim(), limit: 20 }
    if (this.kind) input['types'] = [this.kind]
    if (more) input['cursor'] = this.cursor
    try {
      const response = await api.post('/search', input)
      if (serial !== this.generation) return
      this.found = (more ? this.found : []).concat(rows(response))
      this.cursor = str(response, 'nextCursor')
    } catch (err) {
      if (serial === this.generation) this.error = (err as Error).message
    } finally {
      if (serial === this.generation) this.busy = false
    }
  }

  private label(kind: string): string {
    if (kind === 'task') return '待办'
    return kind === 'inbox' ? '收集箱' : '回顾'
  }

  private item(hit: Obj): Obj {
    return obj(hit, str(hit, 'type'))
  }

  build() {
    Column({ space: 10 }) {
      TextInput({ text: this.query, placeholder: this.kind ? '搜索要插入的' + this.label(this.kind) : '搜索待办、收集箱和回顾' })
        .fontSize(16).fontColor($r('app.color.ink')).backgroundColor($r('app.color.elevated'))
        .maxLength(200).height(46).enterKeyType(EnterKeyType.Search)
        .onChange((value: string) => this.edit(value, false)).onSubmit(() => this.edit(this.query, true))
      if (this.error) {
        Issue({ message: this.error, retry: () => this.load(this.cursor !== '') })
      }
      if (!this.busy && !this.error && this.found.length === 0 && this.query.trim()) {
        Text('没有找到相关内容').fontSize(15).fontColor($r('app.color.muted')).margin({ top: 16 })
      }
      List({ space: 5 }) {
        ForEach(this.found, (hit: Obj) => {
          ListItem() {
            Column({ space: 4 }) {
              Text(this.label(str(hit, 'type'))).fontSize(12).fontColor($r('app.color.accent'))
              Text(str(this.item(hit), 'title')).fontSize(16).fontColor($r('app.color.ink')).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').padding(14).alignItems(HorizontalAlign.Start)
            .backgroundColor(this.selectedId === str(this.item(hit), 'id') ? $r('app.color.accentSoft') : $r('app.color.surface'))
            .borderRadius(14)
          }.onClick(() => this.choose(str(hit, 'type'), str(this.item(hit), 'id')))
        }, (hit: Obj) => str(hit, 'type') + str(this.item(hit), 'id') + str(this.item(hit), 'title'))
        ListItem() {
          if (this.busy) {
            LoadingProgress().width(32).height(32).color($r('app.color.accent'))
          } else if (this.cursor) {
            Chip({ label: '更多结果', action: () => this.load(true) })
          }
        }
      }.layoutWeight(1).width('100%')
    }.width('100%').height(this.kind ? 260 : '100%').padding(this.kind ? 0 : 16)
  }
}
