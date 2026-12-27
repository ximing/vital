import { VType, VSpace, VRadius, VSize, VShadow } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, str, num, flag } from '../../core/Json'
import { SMART_IDS, SMART_NAMES } from './Model'

const SMART_ICONS: Resource[] = [$r('sys.symbol.sun_max'), $r('sys.symbol.rectangle_stack'),
  $r('sys.symbol.calendar'), $r('sys.symbol.circle'), $r('sys.symbol.checkmark_circle')]

@Component
struct ListIcon {
  @Prop list: Obj
  @State failed: boolean = false

  build() {
    if (str(this.list, 'iconUrl') && !this.failed) {
      Image(str(this.list, 'iconUrl')).height(26).width(26).borderRadius(VRadius.small)
        .onError(() => this.failed = true)
    } else {
      Text(str(this.list, 'icon') || str(this.list, 'name').slice(0, 1)).fontSize(VType.label).textAlign(TextAlign.Center)
        .fontColor($r('app.color.accent')).backgroundColor($r('app.color.accentSoft')).height(26).width(26).borderRadius(VRadius.small)
    }
  }
}

@Component
export struct Lists {
  @Prop lists: Obj[]
  @Prop counts: Obj
  @Prop selected: string
  select: (id: string) => void = () => {}
  @State private target: string = ''
  @State private creating: boolean = false
  @State private parent: string = ''
  @State private name: string = ''
  @State private error: string = ''
  @State private busy: boolean = false

  private visible(): Obj[] {
    const users = this.lists.filter((item: Obj) => str(item, 'kind') === 'user' && !flag(item, 'isArchived'))
      .sort((a: Obj, b: Obj) => Number(flag(b, 'pinned')) - Number(flag(a, 'pinned')) ||
        num(a, 'sortOrder') - num(b, 'sortOrder'))
    const ids = users.map((item: Obj) => str(item, 'id'))
    const out: Obj[] = []
    for (const row of users) {
      if (ids.includes(str(row, 'parentId'))) continue
      out.push(row)
      for (const child of users) if (str(child, 'parentId') === str(row, 'id')) out.push(child)
    }
    return out
  }

  private async run(work: () => Promise<void>): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      await work()
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private add(parent: string = ''): void {
    this.parent = parent
    this.creating = true
    this.target = ''
    this.name = ''
  }

  private async submit(): Promise<void> {
    if (!this.name.trim()) throw new Error('请输入清单名称')
    const body: Obj = { name: this.name.trim() }
    if (this.creating) {
      if (this.parent) body.parentId = this.parent
      const result = await api.post('/lists', body)
      this.select(str(result, 'id'))
    } else {
      await this.update(body)
    }
  }

  private async update(body: Obj): Promise<void> {
    await api.patch('/lists/' + this.target, body)
    this.target = ''
  }

  private async icon(): Promise<void> {
    const image = await api.pickImage()
    if (!image) return
    const id = str(image, 'id')
    if (!id) return
    await api.post('/uploads/' + id + '/bind', { ownerType: 'list', ownerId: this.target })
    await this.update({ iconAttachmentId: id, icon: null })
  }

  private confirm(row: Obj, archive: boolean): void {
    const id = str(row, 'id')
    this.getUIContext().showAlertDialog({
      title: archive ? '归档清单？' : '删除清单？',
      message: str(row, 'name') + (archive ? ' 将从清单列表中隐藏。' : ' 中的任务会移入收集箱，子清单会保留。'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: archive ? '归档' : '删除', action: () => this.run(async () => {
        if (archive) await api.patch('/lists/' + id, { isArchived: true })
        else await api.del('/lists/' + id)
        this.target = ''
        this.select('smart:today')
      }) }
    })
  }

  @Builder
  edit() {
    Row({ space: VSpace.xs }) {
      TextInput({ text: this.name, placeholder: this.parent ? '子清单名称' : '清单名称' }).height(VSize.field).maxLength(80)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface')).layoutWeight(1)
        .borderRadius(VRadius.field).fontSize(VType.body)
        .onChange((s: string) => this.name = s).onSubmit(() => this.run(() => this.submit()))
      VAction({ mode: 'primary', label: this.creating ? '创建' : '改名', tap: () => this.run(() => this.submit()) })
      VAction({ mode: 'plain', label: '取消', tap: () => {
        this.creating = false
        this.target = ''
      } })
    }
  }

  @Builder
  manage(row: Obj) {
    this.edit()
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
      if (!str(row, 'parentId')) {
        VAction({ label: '建子清单', tap: () => this.add(str(row, 'id')) })
      }
      VAction({ label: flag(row, 'pinned') ? '取消置顶' : '置顶',
        tap: () => this.run(() => this.update({ pinned: !flag(row, 'pinned') })) })
      VAction({ label: '图片图标', tap: () => this.run(() => this.icon()) })
      ForEach(['📌', '📚', '🏃', '💡', '🏠', '💼', '🎯', '🌿', '✨', '📝', '🧪', '🧳', '⭐', '🌱', '✈️'], (icon: string) => {
        VAction({ label: icon, tap: () => this.run(() => this.update({ icon: icon, iconAttachmentId: null })) })
      }, (icon: string) => icon)
      VAction({ label: '清除图标', tap: () => this.run(() => this.update({ icon: null, iconAttachmentId: null })) })
      VAction({ label: '归档', tap: () => this.confirm(row, true) })
      VAction({ label: '删除', danger: true, tap: () => this.confirm(row, false) })
    }
  }

  build() {
    Column({ space: VSpace.xs }) {
      Column() {
        ForEach(SMART_IDS, (id: string, index: number) => {
          Row({ space: VSpace.md }) {
            SymbolGlyph(SMART_ICONS[index]).fontSize(VSize.icon)
              .fontColor([id === this.selected ? $r('app.color.accent') : $r('app.color.subtle')])
            Text(SMART_NAMES[index]).fontSize(VType.body).layoutWeight(1)
              .fontColor(id === this.selected ? $r('app.color.deep') : $r('app.color.ink'))
            if (num(this.counts, id)) {
              Text(String(num(this.counts, id))).fontSize(VType.control).fontColor($r('app.color.subtle'))
            }
            if (id === this.selected) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(VSize.icon).fontColor([$r('app.color.accent')])
            }
          }.width('100%').padding({ left: VSpace.md, right: VSpace.md }).constraintSize({ minHeight: VSize.hit })
            .backgroundColor(id === this.selected ? $r('app.color.selected') : $r('app.color.surface'))
            .accessibilitySelected(id === this.selected).onClick(() => this.select(id))
        }, (id: string) => id)
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
        .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle).clip(true)
      Row() {
        Text('我的清单').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        VAction({ mode: 'plain', label: '新建清单', tap: () => this.add() })
      }.width('100%').margin({ top: VSpace.sm })
      if (this.creating) {
        this.edit()
      }
      if (this.error) {
        Text(this.error).fontSize(VType.label).fontColor($r('app.color.danger'))
      }
      ForEach(this.visible(), (row: Obj) => {
        Row({ space: VSpace.xs }) {
          Row({ space: VSpace.sm }) {
            ListIcon({ list: row })
            Text((flag(row, 'pinned') ? '· ' : '') + str(row, 'name')).fontSize(VType.body)
              .fontColor(this.selected === str(row, 'id') ? $r('app.color.accent') : $r('app.color.ink'))
              .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(String(num(this.counts, str(row, 'id')))).fontSize(VType.label).fontColor($r('app.color.muted'))
          }.layoutWeight(1).constraintSize({ minHeight: VSize.hit }).onClick(() => this.select(str(row, 'id')))
          VAction({ mode: 'plain', label: '管理', tap: () => {
            this.target = this.target === str(row, 'id') ? '' : str(row, 'id')
            this.creating = false
            this.name = str(row, 'name')
          } })
        }.width('100%').padding({ left: str(row, 'parentId') ? VSpace.xxl : VSpace.xs })
          .border({ width: { bottom: 0.5 }, color: $r('app.color.line') })
        if (this.target === str(row, 'id')) {
          this.manage(row)
        }
      }, (row: Obj) => str(row, 'id') + ':' + str(row, 'name') + ':' + String(flag(row, 'pinned')) + ':' +
        str(row, 'icon') + ':' + str(row, 'iconUrl') + ':' + str(row, 'parentId') + ':' + str(row, 'updatedAt'))
    }.alignItems(HorizontalAlign.Start).width('100%').enabled(!this.busy)
  }
}
