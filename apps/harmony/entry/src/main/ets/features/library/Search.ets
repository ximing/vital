import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius } from '../../design/Tokens'
import { VAction, VSegment } from '../../design/Controls'
import { api } from '../../core/Api'
import { Obj, obj, rows, str } from '../../core/Json'
import { Issue } from './Controls'
import { captureSource, periodNames, periods, searchPage } from './Model'

const filters: string[] = ['', 'task', 'inbox', 'report']

@Component
export struct SearchPanel {
  @Prop paneWidth: number = 360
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

  private icon(kind: string): Resource {
    if (kind === 'task') return $r('sys.symbol.checkmark_square')
    return kind === 'inbox' ? $r('sys.symbol.bookmark') : $r('sys.symbol.book')
  }

  @Builder
  private result(hit: Obj) {
    Column() {
      Row({ space: VSpace.md }) {
        SymbolGlyph(this.icon(str(hit, 'type'))).fontSize(VSize.icon).fontColor([$r('app.color.deep')])
        Column({ space: VSpace.xs }) {
          Text(str(this.item(hit), 'title')).fontSize(VType.body).lineHeight('22fp')
            .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.describe(hit)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph(this.kind ? $r('sys.symbol.plus') : $r('sys.symbol.chevron_right'))
          .fontSize(this.kind ? VSize.icon : VType.caption).fontColor([$r('app.color.subtle')])
      }.width('100%').constraintSize({ minHeight: VSize.hit })
      .padding({ left: VSpace.sm, right: VSpace.sm, top: VSpace.md, bottom: VSpace.md })
      .backgroundColor(this.selectedId === str(this.item(hit), 'id') ? $r('app.color.selected') : Color.Transparent)
      .borderRadius(VRadius.control)
      Divider().color($r('app.color.line'))
    }.width('100%')
  }

  build() {
    Column({ space: VSpace.sm }) {
      Search({ value: this.query, placeholder: this.kind ? '搜索要插入的' + this.label(this.kind) :
        this.filter ? '搜索' + this.label(filters[this.filter]) : '搜索待办、收集和复盘' })
        .textFont({ size: VType.body }).fontColor($r('app.color.ink')).backgroundColor($r('app.color.field'))
        .placeholderColor($r('app.color.subtle')).borderRadius(VRadius.field)
        .maxLength(200).height(VSize.field).searchButton('搜索', { fontColor: $r('app.color.deep'), fontSize: VType.label })
        .onChange((value: string) => this.edit(value, false)).onSubmit((value: string) => this.edit(value, true))
      if (!this.kind) {
        VSegment({ labels: ['全部', '待办', '收集', '复盘'], selected: this.filter,
          select: (index: number) => this.select(index) })
      }
      if (!this.query.trim()) {
        Text(this.kind ? '输入关键词，点按结果插入当前位置' : '输入关键词后会自动搜索')
          .fontColor($r('app.color.subtle')).fontSize(VType.control).margin({ top: VSpace.md })
      }
      if (this.error) {
        Issue({ message: this.error, retry: () => this.load(this.cursor !== '') })
      }
      if (!this.busy && !this.error && this.found.length === 0 && this.query.trim()) {
        Text('没有找到相关内容').fontSize(VType.label).fontColor($r('app.color.muted')).margin({ top: VSpace.lg })
      }
      List() {
        ForEach(this.found, (hit: Obj) => {
          ListItem() {
            this.result(hit)
          }.accessibilityGroup(true).accessibilitySelected(this.selectedId === str(this.item(hit), 'id'))
          .onClick(() => this.choose(str(hit, 'type'), str(this.item(hit), 'id'), this.item(hit)))
        }, (hit: Obj) => str(hit, 'type') + str(this.item(hit), 'id') + str(this.item(hit), 'title') + this.describe(hit))
        ListItem() {
          Row() {
            if (this.busy) {
              LoadingProgress().width(26).height(26).color($r('app.color.accent'))
            } else if (this.cursor) {
              VAction({ label: '更多结果', mode: 'plain', tap: () => this.load(true) })
            }
          }.width('100%').justifyContent(FlexAlign.Center).padding({ top: VSpace.sm, bottom: VSpace.md })
        }
      }.layoutWeight(1).width('100%').edgeEffect(VScroll.edge, VScroll.page)
    }.width('100%').height(this.kind ? 260 : '100%')
    .padding(this.kind ? 0 : this.paneWidth < 320 ? VSpace.sm : VSpace.lg)
  }
}
