import { api } from '../../core/Api'
import { Obj, obj, rows, str } from '../../core/Json'
import { Chip, ChoiceStrip, Issue } from './Controls'
import { captureSource, periodNames, periods, searchPage } from './Model'

const filters: string[] = ['', 'task', 'inbox', 'report']

@Component
export struct SearchPanel {
  @Prop selectedId: string = ''
  @Prop kind: string = ''
  @Prop @Watch('refresh') revision: number = 0
  @State private filter: number = 0
  choose: (kind: string, id: string, row: Obj) => void = () => {}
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
    const kind = this.kind || filters[this.filter]
    if (kind) input['types'] = [kind]
    if (more) input['cursor'] = this.cursor
    try {
      const response = await api.post('/search', input)
      if (serial !== this.generation) return
      this.found = searchPage(more ? this.found : [], rows(response), kind)
      this.cursor = str(response, 'nextCursor')
    } catch (err) {
      if (serial === this.generation) this.error = (err as Error).message
    } finally {
      if (serial === this.generation) this.busy = false
    }
  }

  private describe(hit: Obj): string {
    const kind = str(hit, 'type')
    const row = this.item(hit)
    if (kind === 'report') {
      const index = periods.indexOf(str(row, 'type'))
      return (index >= 0 ? periodNames[index] : '复盘') + ' · ' + str(row, 'periodStart')
    }
    if (kind === 'inbox') return '收集箱 · ' + (str(row, 'siteName') || captureSource(str(row, 'source')))
    const status = str(row, 'status')
    return '待办 · ' + (status === 'done' ? '已完成' : status === 'doing' ? '进行中' : '待处理')
  }

  private select(index: number): void {
    if (this.filter === index) return
    this.filter = index
    this.edit(this.query, true)
  }

  private refresh(): void {
    if (!this.query.trim() || this.kind || this.busy) return
    this.load(false)
  }

  private label(kind: string): string {
    if (kind === 'task') return '待办'
    return kind === 'inbox' ? '收集箱' : '复盘'
  }

  private item(hit: Obj): Obj {
    return obj(hit, str(hit, 'type'))
  }

  build() {
    Column({ space: 10 }) {
      Search({ value: this.query, placeholder: this.kind ? '搜索要插入的' + this.label(this.kind) : '搜索待办、收集箱和复盘' })
        .textFont({ size: 16 }).fontColor($r('app.color.ink')).backgroundColor($r('app.color.elevated'))
        .maxLength(200).height(48).searchButton('搜索', { fontColor: $r('app.color.accent'), fontSize: 15 })
        .onChange((value: string) => this.edit(value, false)).onSubmit((value: string) => this.edit(value, true))
      if (!this.kind) {
        ChoiceStrip({ labels: ['全部', '待办', '收集', '复盘'], selected: this.filter,
          select: (index: number) => this.select(index) })
      }
      if (!this.query.trim() && !this.kind) {
        Text('输入关键词查找' + (this.filter ? this.label(filters[this.filter]) : '待办、收集箱和复盘'))
          .fontColor($r('app.color.muted')).fontSize(14).margin({ top: 16 })
      } else if (!this.query.trim() && this.kind) {
        Text('输入关键词，点按结果插入当前位置').fontColor($r('app.color.muted')).fontSize(14)
      }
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
              Text(this.describe(hit)).fontSize(13).fontColor($r('app.color.deep'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(str(this.item(hit), 'title')).fontSize(16).fontColor($r('app.color.ink')).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').padding(14).alignItems(HorizontalAlign.Start)
            .backgroundColor(this.selectedId === str(this.item(hit), 'id') ? $r('app.color.accentSoft') : $r('app.color.surface'))
            .borderRadius(14)
          }.accessibilityGroup(true).onClick(() => this.choose(str(hit, 'type'), str(this.item(hit), 'id'), this.item(hit)))
        }, (hit: Obj) => str(hit, 'type') + str(this.item(hit), 'id') + str(this.item(hit), 'title') + this.describe(hit))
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
