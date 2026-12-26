import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VIconButton, VSegment } from '../../design/Controls'
import { api, origin } from '../../core/Api'
import { Obj, str, num, flag, obj, rows, ymd } from '../../core/Json'
import { DayDraft, HabitDraft, monthStart, monthEnd, habitActivity, habitCalendar, HabitCell, lunarDate } from './Models'
import { guard } from '../../core/Guard'
import { allowLeave, Segment, Caption, Heading, SectionTitle, InputLine, TimeChoice, Feedback, RequestState, today, stamp, confirmChange } from './Controls'

import { COVERS, MODES, CATALOG_NAMES } from './Copy'

function dayDates(row: Obj): string {
  const dates = [str(row, 'lunarLabel'), str(row, 'solarLabel', str(row, 'anchorYmd'))]
  return dates.filter((date: string) => !!date).join(' · ')
}

function reminders(row: Obj): string {
  if (!Array.isArray(row['reminderOffsets'])) return ''
  const values = row['reminderOffsets'] as number[]
  if (!values.length) return ''
  return values.map((n: number) => n === 0 ? '当天' : '提前 ' + n + ' 天').join('、') +
    (str(row, 'timeHm') ? ' ' + str(row, 'timeHm') : '') + '提醒'
}

function pickerRange(start: number, end: number, unit: string): string[] {
  const values: string[] = []
  for (let i = start; i <= end; i++) values.push(String(i) + unit)
  return values
}

function dayDistance(day: Obj): string {
  const headline = obj(day, 'headline')
  const kind = str(headline, 'kind')
  const years = num(headline, 'years')
  const distance = kind === 'today' ? '今天' : (kind === 'countdown' ? '还有 ' : '已经 ') + num(headline, 'days') + ' 天'
  return distance + (years > 0 ? ' · ' + years + ' 周年' : '')
}

function habitGoal(row: Obj): number {
  return Math.max(1, num(row, 'targetCount') || num(row, 'todayTotal'))
}

function titleForHabit(row: Obj, outcomes: Obj[]): string {
  const start = str(row, 'windowStart')
  const end = str(row, 'windowEnd')
  const goal = habitGoal(row)
  const thread = outcomes.find((item: Obj) => str(item, 'id') === str(row, 'outcomeId'))
  const daily = str(row, 'kind') === 'count' ? '每天 ' + goal + ' 次' : '每天一次'
  const details = [daily]
  if (start || end) details.push((start || '00:00') + '–' + (end || '24:00'))
  if (thread) details.push(str(thread, 'name'))
  return details.join(' · ')
}

@Component
struct Cover {
  @Prop @Watch('resetImage') url: string
  @Prop hero: boolean = false
  @State failed: boolean = false

  private resetImage(): void {
    this.failed = false
  }

  build() {
    Stack() {
      SymbolGlyph($r('sys.symbol.calendar')).fontSize(VType.hero).fontColor([$r('app.color.deep')])
      if (!this.failed && this.url.length) {
        Image(this.url).width('100%').height('100%').objectFit(ImageFit.Cover)
          .onError(() => { this.failed = true })
      }
    }.width(this.hero ? '100%' : 52).height(this.hero ? 144 : 62).borderRadius(VRadius.field).clip(true).backgroundColor($r('app.color.accentSoft'))
  }
}

@Component
export struct Routines {
  @Prop @Watch('load') revision: number
  @Prop @Watch('load') route: string
  @Prop entityId: string
  @Prop paneWidth: number
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State calendarPhase: RequestState = new RequestState()
  @State threadPhase: RequestState = new RequestState()
  @State energyPhase: RequestState = new RequestState()
  @State catalogPhase: RequestState = new RequestState()
  @State items: Obj[] = []
  @State private pendingSwitch: Obj = {}
  @State checks: Obj[] = []
  @State outcomes: Obj[] = []
  @State month: string = ''
  @State calendarMonth: string = ''
  private logDate: string = ''
  private requestId: number = 0
  @State showRecords: boolean = true
  @State filter: string = ''
  @State coverPreview: string = ''
  @State editing: boolean = false
  @State habit: HabitDraft = new HabitDraft()
  @State day: DayDraft = new DayDraft()
  @State catalog: Obj[] = []
  @State showCatalog: boolean = false
  @State logs: Obj[] = []
  @State mood: string = ''
  @State note: string = ''
  @State refreshing: boolean = false
  private scroll: Scroller = new Scroller()

  private original: string = ''

  aboutToAppear(): void {
    guard.set(this.route, this.entityId, () => {
      const changed = this.editing && this.original !== JSON.stringify(this.route === 'habits' ? this.habit : this.day)
      return allowLeave(this.getUIContext(), changed || !!this.note.trim() || !!this.mood.trim(), this.phase.saving)
    })
    this.load()
  }

  aboutToDisappear(): void {
    guard.clear(this.route, this.entityId)
  }

  private currentMonth(): string {
    return this.month || today().slice(0, 7) + '-01'
  }

  private loadCalendar(): Promise<void> {
    const month = this.currentMonth()
    if (month !== this.calendarMonth) this.calendarPhase.resetLoading()
    return this.calendarPhase.load(() => Promise.all([
      api.get('/habits/checkins?from=' + month + '&to=' + monthEnd(month))
    ]), (data: Obj[]) => {
      this.checks = rows(data[0])
      this.calendarMonth = month
    })
  }

  private loadThreads(): Promise<void> {
    return this.threadPhase.load(() => Promise.all([api.get('/outcomes?status=open')]), (data: Obj[]) => {
      this.outcomes = rows(data[0])
    })
  }

  private loadEnergy(): Promise<void> {
    const date = today()
    if (date !== this.logDate) {
      this.energyPhase.resetLoading()
      this.logDate = date
      this.logs = []
    }
    return this.energyPhase.load(() => Promise.all([api.get('/energy-logs?date=' + date)]), (data: Obj[]) => {
      const order = this.route === 'days' ? 1 : -1
      this.logs = rows(data[0]).sort((a: Obj, b: Obj) => order * str(a, 'loggedAt').localeCompare(str(b, 'loggedAt')))
    })
  }

  private loadCatalog(): Promise<void> {
    return this.catalogPhase.load(() => Promise.all([api.get('/days/catalog')]), (data: Obj[]) => {
      this.catalog = rows(data[0])
    })
  }

  private load(): void {
    // Failed secondary reads must not hide days, prevent a tick, or paint unsynced days as missed.
    const requests: Promise<void>[] = []
    const request = ++this.requestId
    if (this.route !== 'energy') {
      const path = this.route === 'habits' ? '/habits' : '/days'
      requests.push(this.phase.load(() => Promise.all([api.get(path)]), (data: Obj[]) => {
        this.items = rows(data[0]).sort((a: Obj, b: Obj) =>
          Number(str(b, 'id') === this.entityId) - Number(str(a, 'id') === this.entityId))
      }))
    }
    if (this.route === 'habits') {
      requests.push(this.loadThreads())
      if (this.showRecords) requests.push(this.loadCalendar())
    } else {
      requests.push(this.loadEnergy())
      if (this.showCatalog) requests.push(this.loadCatalog())
    }
    Promise.all(requests).finally(() => {
      if (request === this.requestId) this.refreshing = false
    })
  }

  private shiftMonth(amount: number): void {
    const current = monthStart(today(), 0)
    const next = monthStart(this.currentMonth(), amount)
    if (amount > 0 && next > current) return
    this.month = amount === 0 || next === current ? '' : next
    this.loadCalendar()
  }

  private startEdit(row: Obj): void {
    if (this.route === 'habits') {
      const h = new HabitDraft()
      h.id = str(row, 'id')
      h.name = str(row, 'name')
      h.kind = str(row, 'kind', 'daily')
      h.count = String(num(row, 'targetCount', 8))
      h.start = str(row, 'windowStart')
      h.end = str(row, 'windowEnd')
      h.outcome = str(row, 'outcomeId')
      this.habit = h
    } else {
      const d = new DayDraft()
      d.id = str(row, 'id')
      d.name = str(row, 'name')
      d.source = str(row, 'source', 'custom')
      d.note = str(row, 'note')
      d.lunar = str(row, 'calendar') === 'lunar'
      d.date = str(row, 'anchorYmd', today())
      d.time = str(row, 'timeHm')
      d.solarDraft = d.date
      this.coverPreview = str(row, 'coverUrl')
      if (d.lunar) {
        d.date = lunarDate(d.date, num(row, 'lunarMonth'), num(row, 'lunarDay'))
      }
      d.leap = flag(row, 'lunarLeap')
      d.yearly = str(row, 'repeat') === 'yearly'
      d.mode = str(row, 'displayMode', 'auto')
      d.cover = str(row, 'coverPreset', 'mist')
      d.uploadId = str(row, 'coverAttachmentId')
      d.pinned = flag(row, 'pinned')
      d.reminders = Array.isArray(row['reminderOffsets']) ? row['reminderOffsets'] as number[] : []
      this.day = d
    }
    this.phase.clear()
    this.original = JSON.stringify(this.route === 'habits' ? this.habit : this.day)
    this.editing = true
    this.scroll.scrollEdge(Edge.Top)
  }

  private selectLunar(): void {
    const parts = this.day.date.split('-')
    this.getUIContext().showTextPickerDialog({
      range: [pickerRange(1900, 2100, '年'), pickerRange(1, 12, '月'), pickerRange(1, 30, '日')],
      selected: [Number(parts[0]) - 1900, Number(parts[1]) - 1, Number(parts[2]) - 1],
      onAccept: (result: TextPickerResult) => {
        if (Array.isArray(result.index) && result.index.length === 3) {
          this.day.date = String(result.index[0] + 1900) + '-' + String(result.index[1] + 1).padStart(2, '0') +
            '-' + String(result.index[2] + 1).padStart(2, '0')
        }
      }
    })
  }

  private selectDay(): void {
    const selected = new Date(this.day.date + 'T12:00:00')
    this.getUIContext().showDatePickerDialog({
      selected: Number.isFinite(selected.getTime()) ? selected : new Date(),
      start: new Date(1900, 0, 1), end: new Date(2100, 11, 31),
      onDateAccept: (date: Date) => { this.day.date = ymd(date) }
    })
  }

  private saveDraft(): void {
    this.phase.save(async () => {
      const path = '/' + this.route
      const draft = this.route === 'habits' ? this.habit : this.day
      const data = draft.payload()
      if (draft.id) await api.patch(path + '/' + draft.id, data)
      else await api.post(path, data)
      this.editing = false
    })
  }

  private remove(row: Obj): void {
    const hide = this.route === 'days' && !flag(row, 'canDelete')
    const action = hide ? '隐藏' : '删除'
    const path = '/' + this.route + '/' + str(row, 'id')
    confirmChange(this.getUIContext(), '确定' + action + '「' + str(row, 'name') + '」？', action, () => {
      this.phase.save(async () => {
        if (hide) await api.patch(path, { hidden: true })
        else await api.del(path)
      }, '已' + action)
    })
  }

  private openCatalog(): void {
    this.phase.clear()
    this.filter = ''
    this.showCatalog = true
    this.scroll.scrollEdge(Edge.Top)
    this.loadCatalog()
  }

  private addCatalog(key: string): void {
    this.phase.save(async () => {
      await api.post('/days', { catalogKey: key })
      this.catalog = this.catalog.map((item: Obj) => {
        if (str(item, 'key') !== key) return item
        const selected: Obj = {}
        for (const field of Object.keys(item)) selected[field] = item[field]
        selected['added'] = true
        selected['hidden'] = false
        return selected
      })
    }, '已添加')
  }

  private matches(): Obj[] {
    return this.catalog.filter((item: Obj) => str(item, 'name').includes(this.filter.trim()))
  }

  private saveEnergy(level: number): void {
    this.phase.save(async () => {
      await api.post('/energy-logs', { energy: level, mood: this.mood.trim() || null, note: this.note.trim() || null })
      this.note = ''
      this.mood = ''
    }, '精力已记录')
  }

  private changeHabit(row: Obj, enabled: boolean): void {
    if (flag(row, 'active') === enabled) return
    const id = str(row, 'id')
    this.phase.save(async () => {
      // Bind the native switch to the pending value, then restore the authoritative
      // row on failure so a second tap immediately retries the failed action.
      this.pendingSwitch = { id: id, active: enabled }
      try {
        await api.patch('/habits/' + id, { active: enabled })
        this.items = habitActivity(this.items, id, enabled)
      } finally {
        this.pendingSwitch = {}
      }
    }, enabled ? '已恢复' : '已暂停')
  }

  private calendar(row: Obj): HabitCell[] {
    const entry = this.checks.find((item: Obj) => str(item, 'habitId') === str(row, 'id'))
    return habitCalendar(this.currentMonth(), num(api.user, 'weekStartsOn', 1), row, entry ? rows(entry, 'days') : [],
      today(), str(api.user, 'timezone', 'Asia/Shanghai'))
  }

  private habitMenu(row: Obj): MenuElement[] {
    return [
      { value: '编辑', action: () => this.startEdit(row) },
      { value: '删除', action: () => this.remove(row) }
    ]
  }

  private toggleReminder(n: number): void {
    this.day.reminders = this.day.reminders.includes(n)
      ? this.day.reminders.filter((v: number) => n !== v) : this.day.reminders.concat(n)
  }

  @Builder
  SaveButtons() {
    Row() {
      Blank()
      VAction({ mode: 'plain', label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
      VAction({ label: '保存', tap: () => this.saveDraft(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  HabitEditor() {
    Heading({ label: this.habit.id ? '编辑习惯' : '新习惯' })
    InputLine({ label: '习惯名称', value: this.habit.name, write: (s: string) => { this.habit.name = s } })
    if (!this.habit.id) {
      VSegment({ labels: ['每天一次', '每天多次'], selected: this.habit.kind === 'daily' ? 0 : 1,
        select: (index: number) => { this.habit.kind = index === 0 ? 'daily' : 'count' } })
    }
    if (this.habit.kind === 'count') {
      Caption({ label: '每日目标次数' })
      InputLine({
        label: '1 至 99',
        value: this.habit.count,
        write: (s: string) => { this.habit.count = s },
        limit: 2,
        numeric: true
      })
    }
    Caption({ label: '打卡时段，留空表示不限' })
    TimeChoice({ label: '开始', value: this.habit.start, write: (s: string) => { this.habit.start = s } })
    TimeChoice({ label: '结束', value: this.habit.end, write: (s: string) => { this.habit.end = s } })
    Caption({ label: '关联线程' })
    Feedback({ phase: this.threadPhase, retry: () => this.loadThreads() })
    Flex({ wrap: FlexWrap.Wrap }) {
      VAction({ label: '不关联', tap: () => { this.habit.outcome = '' }, mode: 'choice', active: !this.habit.outcome })
      ForEach(this.outcomes, (item: Obj) => {
        VAction({
          label: str(item, 'name'),
          tap: () => { this.habit.outcome = str(item, 'id') },
          mode: 'choice', active: this.habit.outcome === str(item, 'id')
        })
      })
    }
    this.SaveButtons()
  }

  @Builder
  DayEditor() {
    Heading({ label: this.day.id ? '编辑日子' : '新日子' })
    InputLine({ label: '日子名称', value: this.day.name, write: (s: string) => { this.day.name = s }, limit: 80 })
    InputLine({ label: '备注', value: this.day.note, write: (s: string) => { this.day.note = s }, limit: 200 })
    if (this.day.source === 'custom') {
      Segment({ labels: ['公历', '农历'], selected: this.day.lunar ? '农历' : '公历',
        choose: (calendar: string) => { this.day.switchCalendar(calendar === '农历') } })
      if (this.day.lunar) {
        Flex({ wrap: FlexWrap.Wrap }) {
          VAction({ label: '农历  ' + this.day.date, tap: () => this.selectLunar() })
          VAction({ label: '闰月', tap: () => { this.day.leap = !this.day.leap }, mode: 'choice', active: this.day.leap })
        }
      } else {
        VAction({ label: '公历  ' + this.day.date, tap: () => this.selectDay() })
      }
      Row() {
        Text('每年重复').fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.day.yearly }).selectedColor($r('app.color.accent'))
          .accessibilityText('每年重复').onChange((value: boolean) => { this.day.yearly = value })
      }.width('100%').height(VSize.field)
    }
    Caption({ label: '显示方式' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(MODES), (mode: string) => {
        VAction({ label: MODES[mode], tap: () => { this.day.mode = mode }, mode: 'choice', active: this.day.mode === mode })
      })
      VAction({ label: '置顶', tap: () => { this.day.pinned = !this.day.pinned }, mode: 'choice', active: this.day.pinned })
    }
    Caption({ label: '提醒' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach([0, 1, 3, 7, 30], (n: number) => {
        VAction({
          label: n === 0 ? '当天' : '提前 ' + n + ' 天',
          tap: () => this.toggleReminder(n),
          mode: 'choice', active: this.day.reminders.includes(n)
        })
      })
    }
    if (this.day.reminders.length) {
      TimeChoice({ label: '提醒时间', value: this.day.time, write: (time: string) => { this.day.time = time } })
    }
    Caption({ label: '封面' })
    if (!this.day.uploadId || this.coverPreview) {
      Cover({ url: this.day.uploadId ? this.coverPreview : origin + '/days/' + this.day.cover + '.jpg', hero: true })
    }
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(COVERS), (key: string) => {
        VAction({
          label: COVERS[key],
          tap: () => { this.day.cover = key; this.day.uploadId = '' },
          mode: 'choice', active: this.day.cover === key && !this.day.uploadId
        })
      })
      VAction({
        label: this.day.uploadId ? '更换照片' : '从相册上传',
        tap: () => {
          this.phase.save(async () => {
            const photo = await api.pickImage()
            this.day.uploadId = str(photo, 'id')
            this.coverPreview = str(photo, 'url')
          }, '照片已选，保存后生效')
        },
        mode: 'choice', active: !!this.day.uploadId
      })
    }
    this.SaveButtons()
  }

  private habitProgress(): string {
    const enabled = this.items.filter((item: Obj) => flag(item, 'active'))
    const done = enabled.filter((item: Obj) => num(item, 'todayDone') >= habitGoal(item))
    return enabled.length ? '今日达标  ' + done.length + ' / ' + enabled.length : '今日习惯'
  }

  @Builder
  RoutinesBar() {
    Row({ space: VSpace.xs }) {
      Column() {
        if (this.route === 'habits') {
          SectionTitle({ label: this.habitProgress(), icon: $r('sys.symbol.checkmark_circle') })
        } else {
          SectionTitle({ label: '我的日子', icon: $r('sys.symbol.calendar') })
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.route === 'days') {
        VAction({ label: '节日库', mode: 'plain', tap: () => this.openCatalog() })
      }
      if (this.paneWidth < 340) {
        VIconButton({ glyph: $r('sys.symbol.plus'), label: this.route === 'days' ? '新增日子' : '新增习惯',
          tap: () => this.startEdit({}) })
      } else {
        VAction({ label: this.route === 'days' ? '新增日子' : '新增习惯', tap: () => this.startEdit({}) })
      }
    }.width('100%')
    if (this.route === 'habits' && this.items.length) {
      Row() {
        if (this.showRecords) {
          VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '上个月', tap: () => this.shiftMonth(-1) })
          Button(this.currentMonth().slice(0, 7).replace('-', ' / '), { type: ButtonType.Normal })
            .constraintSize({ minHeight: VSize.hit, maxWidth: '34%' }).fontSize(VType.label).padding(0)
            .backgroundColor(Color.Transparent).fontColor($r('app.color.ink')).fontWeight(FontWeight.Medium)
            .accessibilityText(this.currentMonth().slice(0, 7) + '，点击回到本月').onClick(() => this.shiftMonth(0))
          VIconButton({ glyph: $r('sys.symbol.chevron_right'), label: '下个月',
            disabled: this.currentMonth() >= monthStart(today(), 0), tap: () => this.shiftMonth(1) })
        } else {
          Caption({ label: '仅显示今天' })
        }
        Blank()
        VAction({ label: this.showRecords ? '收起月历' : '显示月历', mode: 'plain',
          tap: () => {
            this.showRecords = !this.showRecords
            if (this.showRecords) this.loadCalendar()
          } })
      }.width('100%')
      if (this.showRecords) {
        Feedback({ phase: this.calendarPhase, retry: () => this.loadCalendar() })
      }
    }
  }

  @Builder
  CheckCalendar(row: Obj) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(num(api.user, 'weekStartsOn', 1) === 0 ? '日一二三四五六'.split('') : '一二三四五六日'.split(''),
        (weekday: string) => {
          Text(weekday).width('14.28%').height(26).fontColor($r('app.color.subtle')).fontSize(VType.caption)
            .textAlign(TextAlign.Center)
        })
      ForEach(this.calendar(row), (cell: HabitCell) => {
        Column() {
          Column({ space: 1 }) {
            Text(cell.day ? String(cell.day) : '').fontSize(VType.control).fontWeight(cell.current ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(cell.state === 'complete' || cell.current ? $r('app.color.deep') :
                cell.state === 'empty' ? $r('app.color.subtle') : $r('app.color.ink'))
            if (cell.state === 'partial') {
              Text(String(cell.done) + '次').fontSize(VType.micro).fontColor($r('app.color.deep'))
            } else if (cell.state === 'complete') {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(10).fontColor([$r('app.color.accent')])
            } else if (cell.state === 'missed') {
              Text('–').fontColor($r('app.color.subtle')).fontSize(VType.micro)
            } else {
              Blank().height(VType.micro)
            }
          }.width('100%').constraintSize({ minHeight: 34 }).justifyContent(FlexAlign.Center)
            .border({ width: 1, radius: VRadius.small, color: cell.current ? $r('app.color.accent') : Color.Transparent })
            .backgroundColor(cell.state === 'complete' ? $r('app.color.selected') : Color.Transparent)
        }.width('14.28%').padding(1).accessibilityGroup(true).accessibilityText(cell.description)
      })
    }.width('100%')
  }

  @Builder
  HabitCard(row: Obj) {
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.sm }) {
        Column({ space: VSpace.xs }) {
          Heading({ label: str(row, 'name') })
          if (str(row, 'createdBy') === 'agent') {
            Caption({ label: '由 AI 创建的习惯' })
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (flag(row, 'active')) {
          if (num(row, 'todayDone') >= habitGoal(row)) {
            Row({ space: VSpace.xs }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(VSize.icon).fontColor([$r('app.color.accent')])
              Text('已达标').fontSize(VType.control).fontColor($r('app.color.deep'))
            }.accessibilityGroup(true).accessibilityText('今日已达标')
          } else {
            VAction({
              label: '打卡', mode: 'plain',
              tap: () => {
                this.phase.save(async () => { await api.post('/habits/' + str(row, 'id') + '/tick') }, '已打卡')
              }
            })
          }
        }
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.gearshape')).fontSize(VSize.icon).fontColor([$r('app.color.muted')])
        }.accessibilityText('管理' + str(row, 'name')).bindMenu(this.habitMenu(row))
          .width(VSize.denseHit).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
      }.width('100%')
      Caption({ label: titleForHabit(row, this.outcomes) })
      if (flag(row, 'active') && (habitGoal(row) > 1 || this.paneWidth >= 560)) {
        Row({ space: VSpace.sm }) {
          Stack({ alignContent: Alignment.Start }) {
            Row().height(4).width('100%').borderRadius(2).backgroundColor($r('app.color.mutedSurface'))
            Row().height(4).width(Math.min(100, 100 * num(row, 'todayDone') / habitGoal(row)) + '%')
              .borderRadius(2).backgroundColor($r('app.color.accent'))
          }.layoutWeight(1)
          Text('今日 ' + num(row, 'todayDone') + ' / ' + habitGoal(row)).fontSize(VType.caption).fontColor($r('app.color.deep'))
        }.width('100%').constraintSize({ minHeight: VSpace.xxl })
      }
      if (this.showRecords && this.calendarMonth === this.currentMonth()) {
        this.CheckCalendar(row)
      }
      Row({ space: VSpace.sm }) {
        Text(flag(row, 'active') ? '已启用' : '已暂停').fontSize(VType.control).fontColor($r('app.color.muted'))
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: str(this.pendingSwitch, 'id') === str(row, 'id') ?
          flag(this.pendingSwitch, 'active') : flag(row, 'active') }).selectedColor($r('app.color.accent'))
          .accessibilityText('启用' + str(row, 'name')).onChange((active: boolean) => this.changeHabit(row, active))
      }.width('100%').constraintSize({ minHeight: VSize.denseHit })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  DayCard(row: Obj) {
    Column({ space: 10 }) {
      if (flag(row, 'pinned')) {
        Cover({ url: str(row, 'coverUrl'), hero: true })
      }
      Row({ space: VSpace.md }) {
        if (!flag(row, 'pinned')) {
          Cover({ url: str(row, 'coverUrl') })
        }
        Column({ space: VSpace.xs }) {
          Heading({ label: (flag(row, 'pinned') ? '置顶 · ' : '') + str(row, 'name') })
          Text(dayDistance(row)).fontColor($r('app.color.deep')).fontSize(VType.body).fontWeight(FontWeight.Medium)
          Caption({ label: dayDates(row) })
          if (str(obj(row, 'holidayRange'), 'from')) {
            Caption({ label: '假期  ' + str(obj(row, 'holidayRange'), 'from') + ' 至 ' + str(obj(row, 'holidayRange'), 'to') })
          }
          if (reminders(row)) {
            Caption({ label: reminders(row) })
          }
          if (str(row, 'note')) {
            Caption({ label: str(row, 'note') })
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End }) {
        VAction({ mode: 'plain', label: '编辑', tap: () => this.startEdit(row) })
        VAction({
          label: flag(row, 'pinned') ? '取消置顶' : '置顶', mode: 'plain',
          tap: () => {
            this.phase.save(async () => { await api.patch('/days/' + str(row, 'id'), { pinned: !flag(row, 'pinned') }) })
          }
        })
        VAction({
          label: flag(row, 'canDelete') ? '删除' : '隐藏',
          tap: () => this.remove(row),
          mode: 'plain',
          danger: true
        })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).borderRadius(VRadius.control)
      .padding(this.entityId === str(row, 'id') ? VSpace.sm : 0)
      .backgroundColor(this.entityId === str(row, 'id') ? $r('app.color.selected') : $r('app.color.surface'))
  }

  @Builder
  Catalog() {
    VAction({ mode: 'plain', label: '返回日子', tap: () => { this.showCatalog = false; this.phase.clear() } })
    Feedback({ phase: this.catalogPhase, retry: () => this.loadCatalog() })
    Search({ value: this.filter, placeholder: '搜索节日' }).height(VSize.field)
      .onChange((value: string) => { this.filter = value })
    if (!this.catalogPhase.loading && !this.catalogPhase.loadError && !this.matches().length) {
      Caption({ label: '没有找到相关节日' })
    }
    ForEach(this.matches(), (entry: Obj) => {
      Row() {
        Column({ space: 5 }) {
          Text(str(entry, 'name')).fontSize(VType.body).fontColor($r('app.color.ink'))
          Caption({ label: (CATALOG_NAMES[str(entry, 'kind')] || '节日') +
            (str(entry, 'calendar') === 'lunar' ? ' · 农历' : ' · 公历') })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (flag(entry, 'added') && !flag(entry, 'hidden')) {
          Caption({ label: '已添加' })
        } else {
          VAction({ label: flag(entry, 'hidden') ? '恢复显示' : '添加', tap: () => this.addCatalog(str(entry, 'key')) })
        }
      }.width('100%').constraintSize({ minHeight: VSize.hit })
      Divider().color($r('app.color.line'))
    })
  }

  @Builder
  EnergyScale() {
    Column({ space: VSpace.xs }) {
      Caption({ label: '轻点分数即可记录' })
      Row({ space: VSpace.xs }) {
        ForEach([1, 2, 3, 4, 5], (level: number) => {
          Column() {
            VAction({ label: String(level), mode: 'choice', fill: true,
              active: this.logs.length > 0 && num(this.logs[0], 'energy') === level, tap: () => this.saveEnergy(level) })
          }.layoutWeight(1).accessibilityGroup(true).accessibilityText('记录精力 ' + level + ' 分')
        })
      }.width('100%').padding({ left: VSpace.xs, right: VSpace.xs })
        .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
      Row() {
        Caption({ label: '疲惫' })
        Blank()
        Caption({ label: '充沛' })
      }.width('100%')
    }.alignItems(HorizontalAlign.Start)
  }

  @Builder
  EnergyLog(log: Obj) {
    Column({ space: VSpace.sm }) {
      Row({ space: VSpace.sm }) {
        Text(stamp(str(log, 'loggedAt')).slice(-5)).fontSize(VType.control).fontColor($r('app.color.muted'))
        Text(str(log, 'mood') || '精力').fontSize(VType.body).fontColor($r('app.color.ink'))
          .wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
        Row({ space: 3 }) {
          ForEach([1, 2, 3, 4, 5], (step: number) => {
            Row().width(6).height(12).borderRadius(2)
              .backgroundColor(step <= num(log, 'energy') ? $r('app.color.accent') : $r('app.color.mutedSurface'))
          })
        }.accessibilityLevel('no')
        Text(num(log, 'energy') + ' / 5').fontSize(VType.control).fontColor($r('app.color.deep'))
      }.width('100%').constraintSize({ minHeight: 28 })
      if (str(log, 'note')) {
        Caption({ label: str(log, 'note') })
      }
      Divider().color($r('app.color.line'))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  EnergyPane() {
    if (this.route === 'energy') {
      SectionTitle({ label: '此刻的精力', icon: $r('sys.symbol.bolt') })
      if (this.logs.length) {
        Caption({ label: '最近一次  ' + num(this.logs[0], 'energy') + ' / 5  ·  ' + stamp(str(this.logs[0], 'loggedAt')) })
      }
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(['平静', '疲惫', '专注', '焦虑', '开心'], (word: string) => {
          VAction({ label: word, tap: () => { this.mood = this.mood === word ? '' : word },
            mode: 'choice', active: this.mood === word })
        })
      }
      InputLine({ label: '现在的心情', value: this.mood, write: (s: string) => { this.mood = s }, limit: 40 })
      InputLine({ label: '补充一些细节', value: this.note, write: (s: string) => { this.note = s }, limit: 200 })
      this.EnergyScale()
    }
    Divider().color($r('app.color.line')).margin({ top: VSpace.sm })
    Row() {
      SectionTitle({ label: '今日精力', icon: $r('sys.symbol.waveform') })
      Blank()
      if (this.route === 'days') {
        VAction({ label: '记录精力', mode: 'plain', tap: () => this.go('energy', '') })
      } else if (this.logs.length) {
        Caption({ label: this.logs.length + ' 次记录' })
      }
    }.width('100%').constraintSize({ minHeight: VSize.denseHit })
    Feedback({ phase: this.energyPhase, retry: () => this.loadEnergy() })
    if (!this.energyPhase.loading && !this.energyPhase.loadError && !this.logs.length) {
      Caption({ label: '今天还没有记录' })
    }
    ForEach(this.logs, (log: Obj) => {
      this.EnergyLog(log)
    })
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: this.editing || this.showCatalog ? VSpace.md : VSpace.sm }) {
            if (this.editing) {
              if (this.route === 'habits') {
                this.HabitEditor()
              } else {
                this.DayEditor()
              }
            } else if (this.showCatalog) {
              this.Catalog()
            } else {
              if (this.route !== 'energy') {
                this.RoutinesBar()
                if (!this.phase.loading && !this.phase.loadError && !this.items.length) {
                  Caption({ label: this.route === 'days' ? '从一个值得记住的日子开始。' : '从一件每天想做的小事开始。' })
                }
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.items, (row: Obj) => {
                    Column({ space: VSpace.md }) {
                      Divider().color($r('app.color.line'))
                      if (this.route === 'habits') {
                        this.HabitCard(row)
                      } else {
                        this.DayCard(row)
                      }
                    }.width(this.paneWidth >= 560 ? '50%' : '100%')
                      .padding({ left: this.paneWidth >= 560 ? VSpace.sm : 0, right: this.paneWidth >= 560 ? VSpace.sm : 0,
                        bottom: VSpace.sm })
                  })
                }.width('100%')
              }
              if (this.route !== 'habits') {
                this.EnergyPane()
              }
            }
          }.padding({ left: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg, right: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
              top: VSpace.sm, bottom: VSpace.xxl }).alignItems(HorizontalAlign.Start)
            .width('100%').constraintSize({ maxWidth: this.editing || this.showCatalog || this.route === 'energy' ? 680 : 1040 }).enabled(!this.phase.saving)
        }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.editing && !this.phase.saving && !this.showCatalog)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
  }
}
