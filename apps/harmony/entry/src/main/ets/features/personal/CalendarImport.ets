import { common } from '@kit.AbilityKit'
import { fileIo as fs, picker } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { api } from '../../core/Api'
import { num, str } from '../../core/Json'
import { atZone, localStamp, todayIn } from '../tasks/Model'
import { CALENDAR_BYTES, CalendarSelection, FileEvent, importPayload, parseCalendar, unfoldCalendar } from './CalendarFile'

function fingerprint(text: string): string {
  try {
    const md = cryptoFramework.createMd('SHA256')
    md.updateSync({ data: new util.TextEncoder().encodeInto(text) })
    let hex = ''
    for (const byte of md.digestSync().data) hex += byte.toString(16).padStart(2, '0')
    return hex
  } catch {
    throw new Error('无法生成日程标识，请稍后重试')
  }
}

async function chooseCalendar(context: common.UIAbilityContext): Promise<string> {
  const options = new picker.DocumentSelectOptions()
  options.maxSelectNumber = 1
  options.fileSuffixFilters = ['日历文件 (.ics)|.ics,.ICS']
  let selected: string[] = []
  try {
    selected = await new picker.DocumentViewPicker(context).select(options)
  } catch {
    throw new Error('未选择文件或无法打开文件选择器')
  }
  if (!selected.length) return ''
  let bytes: Uint8Array
  let invalidSize = false
  try {
    const file = await fs.open(selected[0], fs.OpenMode.READ_ONLY)
    try {
      const length = (await fs.stat(file.fd)).size
      invalidSize = length <= 0 || length > CALENDAR_BYTES
      if (invalidSize) throw new Error()
      const data = new ArrayBuffer(length)
      const read = await fs.read(file.fd, data, { offset: 0 })
      if (read !== length || (await fs.stat(file.fd)).size !== length) throw new Error()
      bytes = new Uint8Array(data)
    } finally {
      await fs.close(file)
    }
  } catch {
    throw new Error(invalidSize ? '请选择 1 MB 以内的非空日历文件' : '文件无法完整读取，请重新选择')
  }
  try {
    return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(unfoldCalendar(bytes))
  } catch {
    throw new Error('请使用 UTF-8 编码的日历文件')
  }
}

const PAGE = 6

@Component
export struct CalendarImport {
  @State preview: CalendarSelection = new CalendarSelection()
  @State busy: boolean = false
  @State page: number = 0
  @State error: string = ''
  @State notice: string = ''
  private active: boolean = true

  aboutToDisappear(): void {
    this.active = false
  }

  private reset(): void {
    this.preview = new CalendarSelection()
    this.page = 0
    this.error = ''
    this.notice = ''
  }

  private async pick(): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.reset()
    const owner = str(api.user, 'id')
    try {
      const text = await chooseCalendar(this.getUIContext().getHostContext() as common.UIAbilityContext)
      if (!this.active || owner !== str(api.user, 'id') || !text) return
      const zone = str(api.user, 'timezone', 'UTC')
      this.preview = parseCalendar(text, owner, todayIn(zone), zone, atZone, fingerprint)
    } catch (e) {
      if (this.active) this.error = (e as Error).message
    } finally {
      if (this.active) this.busy = false
    }
  }

  private async save(): Promise<void> {
    if (this.busy || !this.active) return
    this.busy = true
    this.error = ''
    const selection = this.preview
    try {
      const zone = str(api.user, 'timezone', 'UTC')
      const input = importPayload(selection, str(api.user, 'id'), todayIn(zone), zone)
      const result = await api.post('/tasks/device-calendar', input)
      const created = num(result, 'created')
      const updated = num(result, 'updated')
      const retained = selection.events.length - created - updated
      if (this.active) {
        const skipped = this.skips()
        this.reset()
        this.notice = '已处理 ' + selection.events.length + ' 项。新增 ' + created + ' 项，更新 ' + updated +
          ' 项，去重或保留原状 ' + retained + ' 项。' + skipped
      }
      if (created + updated + num(result, 'removed') > 0) api.onChange()
    } catch (e) {
      if (this.active) this.error = (e as Error).message
    } finally {
      if (this.active) this.busy = false
    }
  }

  private skips(): string {
    const counts: string[] = []
    if (this.preview.recurring) counts.push('重复日程及例外 ' + this.preview.recurring + ' 项')
    if (this.preview.cancelled) counts.push('已取消 ' + this.preview.cancelled + ' 项')
    if (this.preview.outside) counts.push('开始日期在范围外 ' + this.preview.outside + ' 项')
    if (this.preview.duplicate) counts.push('文件内重复 ' + this.preview.duplicate + ' 项')
    if (this.preview.unsupported) counts.push('缺少编号或标题、时区或格式不支持 ' + this.preview.unsupported + ' 项')
    return counts.length ? '已跳过' + counts.join('，') + '。' : ''
  }

  private time(row: FileEvent): string {
    const start = localStamp(row.start, this.preview.zone)
    if (row.allDay) {
      const last = row.end ? localStamp(new Date(Date.parse(row.end) - 1).toISOString(), this.preview.zone) : start
      return start.slice(0, 10) + (last.slice(0, 10) === start.slice(0, 10) ? '' : ' 至 ' + last.slice(0, 10)) + ' · 全天'
    }
    const display = start.replace('T', ' ')
    if (!row.end) return display
    const end = localStamp(row.end, this.preview.zone)
    return display + ' 至 ' + (end.slice(0, 10) === start.slice(0, 10) ? end.slice(11) : end.replace('T', ' '))
  }

  @Builder
  private hint(label: string) {
    Text(label).width('100%').fontSize(14).fontColor($r('app.color.muted'))
  }

  @Builder
  private action(label: string, primary: boolean, tap: () => void) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(15).fontWeight(FontWeight.Medium)
        .fontColor(primary ? $r('app.color.onAccent') : $r('app.color.deep'))
    }.padding({ top: 10, bottom: 10, left: 15, right: 15 })
    .constraintSize({ minHeight: 48, maxWidth: '100%' }).borderRadius(24)
    .backgroundColor(primary ? $r('app.color.accent') : $r('app.color.mutedSurface'))
    .accessibilityText(label).enabled(!this.busy).onClick(tap)
  }

  @Builder
  private entries() {
    ForEach(this.preview.events.slice(this.page * PAGE, (this.page + 1) * PAGE), (item: FileEvent) => {
      Column({ space: 4 }) {
        Text(item.title).fontSize(16).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
        this.hint(this.time(item))
      }.width('100%').alignItems(HorizontalAlign.Start)
      Divider().color($r('app.color.line'))
    }, (item: FileEvent) => item.key)
    if (this.preview.events.length > PAGE) {
      this.hint('第 ' + (this.page + 1) + ' 页，共 ' + Math.ceil(this.preview.events.length / PAGE) + ' 页')
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
        if (this.page > 0) {
          this.action('上一页', false, () => { this.page-- })
        }
        if ((this.page + 1) * PAGE < this.preview.events.length) {
          this.action('下一页', false, () => { this.page++ })
        }
      }.width('100%')
    }
    this.hint('确认后会将标题、时间和去重标识写入 Vital。相同批次的日程会更新，其他批次保留。')
    this.action('确认导入 ' + this.preview.events.length + ' 项', true, () => { this.save() })
  }

  build() {
    Column({ space: 10 }) {
      Text('导入日历文件').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      this.hint('手动选择 .ics 文件（最多 1 MB），预览后确认导入。文件变动不会自动同步。')
      this.hint('仅导入今天起八天内开始的单次日程，最多 200 项。')
      if (this.preview.day) {
        this.hint(this.preview.day + ' 至 ' + this.preview.lastDay + ' · ' + this.preview.zone)
        if (this.skips()) {
          this.hint(this.skips())
        }
        if (this.preview.events.length) {
          this.entries()
        } else {
          this.hint('没有可导入的日程，现有任务保持不变。')
        }
        this.action('取消预览', false, () => { this.reset() })
      } else {
        this.action('选择 .ics 文件', false, () => { this.pick() })
      }
      if (this.busy) {
        this.hint(this.preview.day ? '正在导入…' : '正在读取…')
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.danger'))
      }
      if (this.notice) {
        this.hint(this.notice)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
