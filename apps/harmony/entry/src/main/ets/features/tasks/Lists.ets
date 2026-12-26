import { LengthMetrics } from '@kit.ArkUI'
import { api } from '../../core/Api'
import { Obj, str, num, flag } from '../../core/Json'
import { Chip } from './Controls'
import { SMART_IDS, SMART_NAMES } from './Model'

@Component
struct ListIcon {
  @Prop list: Obj
  @State failed: boolean = false

  build() {
    if (str(this.list, 'iconUrl') && !this.failed) {
      Image(str(this.list, 'iconUrl')).height(26).width(26).borderRadius(6)
        .onError(() => this.failed = true)
    } else {
      Text(str(this.list, 'icon') || str(this.list, 'name').slice(0, 1)).fontSize(14).textAlign(TextAlign.Center)
        .fontColor($r('app.color.accent')).backgroundColor($r('app.color.accentSoft')).height(26).width(26).borderRadius(6)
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
    const id = str(image, 'id')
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
    Row({ space: 6 }) {
      TextInput({ text: this.name, placeholder: this.parent ? '子清单名称' : '清单名称' }).height(48).maxLength(80)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface')).layoutWeight(1)
        .onChange((s: string) => this.name = s).onSubmit(() => this.run(() => this.submit()))
      Chip({ label: this.creating ? '创建' : '改名', active: true, tap: () => this.run(() => this.submit()) })
      Chip({ label: '取消', tap: () => {
        this.creating = false
        this.target = ''
      } })
    }
  }

  @Builder
  manage(row: Obj) {
    this.edit()
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      if (!str(row, 'parentId')) {
        Chip({ label: '建子清单', tap: () => this.add(str(row, 'id')) })
      }
      Chip({ label: flag(row, 'pinned') ? '取消置顶' : '置顶',
        tap: () => this.run(() => this.update({ pinned: !flag(row, 'pinned') })) })
      Chip({ label: '图片图标', tap: () => this.run(() => this.icon()) })
      ForEach(['📌', '📚', '🏃', '💡', '🏠', '💼', '🎯', '🌿', '✨', '📝', '🧪', '🧳', '⭐', '🌱', '✈️'], (icon: string) => {
        Chip({ label: icon, tap: () => this.run(() => this.update({ icon: icon, iconAttachmentId: null })) })
      })
      Chip({ label: '清除图标', tap: () => this.run(() => this.update({ icon: null, iconAttachmentId: null })) })
      Chip({ label: '归档', tap: () => this.confirm(row, true) })
      Chip({ label: '删除', danger: true, tap: () => this.confirm(row, false) })
    }
  }

  build() {
    Column({ space: 8 }) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(SMART_IDS, (id: string, index: number) => {
          Chip({ label: SMART_NAMES[index] + (num(this.counts, id) ? ' ' + num(this.counts, id) : ''),
            active: id === this.selected, tap: () => this.select(id) })
        })
      }
      Row() {
        Text('我的清单').fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        Chip({ label: '＋ 新建', tap: () => this.add() })
      }
      if (this.creating) {
        this.edit()
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.danger'))
      }
      ForEach(this.visible(), (row: Obj) => {
        Row({ space: 6 }) {
          Row({ space: 8 }) {
            ListIcon({ list: row })
            Text((flag(row, 'pinned') ? '· ' : '') + str(row, 'name')).fontSize(15)
              .fontColor(this.selected === str(row, 'id') ? $r('app.color.accent') : $r('app.color.ink'))
              .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(String(num(this.counts, str(row, 'id')))).fontSize(14).fontColor($r('app.color.muted'))
          }.layoutWeight(1).constraintSize({ minHeight: 44 }).onClick(() => this.select(str(row, 'id')))
          Chip({ label: '⋯', tap: () => {
            this.target = this.target === str(row, 'id') ? '' : str(row, 'id')
            this.creating = false
            this.name = str(row, 'name')
          } })
        }.width('100%').padding({ left: str(row, 'parentId') ? 24 : 0 })
        if (this.target === str(row, 'id')) {
          this.manage(row)
        }
      })
    }.alignItems(HorizontalAlign.Start).width('100%').enabled(!this.busy)
  }
}
