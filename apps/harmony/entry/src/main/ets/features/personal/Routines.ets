import { api, origin } from '../../core/Api'
import { Obj, str, num, flag, obj, rows, ymd } from '../../core/Json'
import { DayDraft, HabitDraft, monthStart, monthEnd, habitActivity, habitCalendar, HabitCell, lunarDate } from './Models'
import { guard } from '../../core/Guard'
import { allowLeave, Segment, Action, Caption, Heading, InputLine, TimeChoice, Feedback, RequestState, today, stamp, confirmChange } from './Controls'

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

function titleForHabit(row: Obj, outcomes: Obj[]): string {
  const start = str(row, 'windowStart')
  const end = str(row, 'windowEnd')
  const goal = num(row, 'targetCount') || num(row, 'todayTotal') || 1
  const thread = outcomes.find((item: Obj) => str(item, 'id') === str(row, 'outcomeId'))
  const daily = str(row, 'kind') === 'count' ? '每天 ' + goal + ' 次' : '每天一次'
  const details = [daily]
  if (start || end) details.push((start || '00:00') + '–' + (end || '24:00'))
  if (thread) details.push(str(thread, 'name'))
  if (flag(row, 'active')) details.push('今日 ' + Math.min(num(row, 'todayDone'), goal) + ' / ' + goal)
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
      Text('日').fontSize(26).fontColor($r('app.color.deep'))
      if (!this.failed && this.url.length) {
        Image(this.url).width('100%').height('100%').objectFit(ImageFit.Cover)
          .onError(() => { this.failed = true })
      }
    }.width(this.hero ? '100%' : 60).height(this.hero ? 144 : 72).borderRadius(12).clip(true).backgroundColor($r('app.color.accentSoft'))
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
      Action({ label: '保存', tap: () => this.saveDraft(), active: true })
      Action({ label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
    }
  }

  @Builder
  HabitEditor() {
    Heading({ label: this.habit.id ? '编辑习惯' : '新习惯' })
    InputLine({ label: '习惯名称', value: this.habit.name, write: (s: string) => { this.habit.name = s } })
    if (!this.habit.id) {
      Row() {
        Action({ label: '每天一次', tap: () => { this.habit.kind = 'daily' }, active: this.habit.kind === 'daily' })
        Action({ label: '每天多次', tap: () => { this.habit.kind = 'count' }, active: this.habit.kind === 'count' })
      }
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
      Action({ label: '不关联', tap: () => { this.habit.outcome = '' }, active: !this.habit.outcome })
      ForEach(this.outcomes, (item: Obj) => {
        Action({
          label: str(item, 'name'),
          tap: () => { this.habit.outcome = str(item, 'id') },
          active: this.habit.outcome === str(item, 'id')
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
          Action({ label: '农历  ' + this.day.date, tap: () => this.selectLunar() })
          Action({ label: '闰月', tap: () => { this.day.leap = !this.day.leap }, active: this.day.leap })
        }
      } else {
        Action({ label: '公历  ' + this.day.date, tap: () => this.selectDay() })
      }
      Row() {
        Text('每年重复').fontColor($r('app.color.ink')).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.day.yearly }).selectedColor($r('app.color.accent'))
          .accessibilityText('每年重复').onChange((value: boolean) => { this.day.yearly = value })
      }.width('100%').height(48)
    }
    Caption({ label: '显示方式' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(MODES), (mode: string) => {
        Action({ label: MODES[mode], tap: () => { this.day.mode = mode }, active: this.day.mode === mode })
      })
      Action({ label: '置顶', tap: () => { this.day.pinned = !this.day.pinned }, active: this.day.pinned })
    }
    Caption({ label: '提醒' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach([0, 1, 3, 7, 30], (n: number) => {
        Action({
          label: n === 0 ? '当天' : '提前 ' + n + ' 天',
          tap: () => this.toggleReminder(n),
          active: this.day.reminders.includes(n)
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
        Action({
          label: COVERS[key],
          tap: () => { this.day.cover = key; this.day.uploadId = '' },
          active: this.day.cover === key && !this.day.uploadId
        })
      })
      Action({
        label: this.day.uploadId ? '更换照片' : '从相册上传',
        tap: () => {
          this.phase.save(async () => {
            const photo = await api.pickImage()
            this.day.uploadId = str(photo, 'id')
            this.coverPreview = str(photo, 'url')
          }, '照片已选，保存后生效')
        },
        active: !!this.day.uploadId
      })
    }
    this.SaveButtons()
  }

  @Builder
  MonthBar() {
    Row() {
      Button('‹').height(44).width(44).padding(0).fontSize(26)
        .backgroundColor($r('app.color.surface')).fontColor($r('app.color.deep'))
        .accessibilityText('上个月').onClick(() => this.shiftMonth(-1))
      Button(this.currentMonth().slice(0, 7)).layoutWeight(1).height(44).padding(0)
        .backgroundColor(Color.Transparent).fontColor($r('app.color.ink')).fontWeight(FontWeight.Medium)
        .accessibilityText(this.currentMonth().slice(0, 7) + '，点击回到本月').onClick(() => this.shiftMonth(0))
      Button('›').height(44).width(44).padding(0).fontSize(26)
        .backgroundColor($r('app.color.surface')).fontColor($r('app.color.deep'))
        .enabled(this.currentMonth() < monthStart(today(), 0)).accessibilityText('下个月')
        .onClick(() => this.shiftMonth(1))
    }.width('100%')
  }

  @Builder
  CheckCalendar(row: Obj) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(num(api.user, 'weekStartsOn', 1) === 0 ? '日一二三四五六'.split('') : '一二三四五六日'.split(''),
        (weekday: string) => {
          Text(weekday).width('14.28%').height(30).fontColor($r('app.color.muted')).fontSize(13)
            .textAlign(TextAlign.Center)
        })
      ForEach(this.calendar(row), (cell: HabitCell) => {
        Column({ space: 1 }) {
          Text(cell.day ? String(cell.day) : '').fontSize(14)
            .fontColor(cell.state === 'complete' ? $r('app.color.onAccent') : $r('app.color.ink'))
          if (cell.done) {
            Text(cell.state === 'partial' ? String(cell.done) + ' 次' : '✓')
              .fontColor(cell.state === 'partial' ? $r('app.color.deep') : $r('app.color.onAccent')).fontSize(11)
          } else if (cell.state === 'missed') {
            Text('–').fontColor($r('app.color.muted')).fontSize(11)
          }
        }.width('14.28%').height(42).justifyContent(FlexAlign.Center)
          .accessibilityGroup(true).accessibilityText(cell.description)
          .border({ width: cell.current ? 2 : 1, radius: 11,
            color: cell.current ? $r('app.color.deep') : $r('app.color.surface') })
          .backgroundColor(cell.state === 'complete' ? $r('app.color.accent') :
            cell.state === 'partial' ? $r('app.color.accentSoft') :
              cell.state === 'missed' ? $r('app.color.mutedSurface') : $r('app.color.surface'))
      })
    }
  }

  @Builder
  HabitCard(row: Obj) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 6 }) {
          Heading({ label: str(row, 'name') })
          if (str(row, 'createdBy') === 'agent') {
            Caption({ label: '由 AI 创建的习惯' })
          }
          Caption({ label: titleForHabit(row, this.outcomes) })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (flag(row, 'active')) {
          if (num(row, 'todayDone') >= (num(row, 'targetCount') || 1)) {
            Caption({ label: '今日已完成' })
          } else {
            Action({
              label: '打卡',
              tap: () => {
                this.phase.save(async () => { await api.post('/habits/' + str(row, 'id') + '/tick') }, '已打卡')
              },
              active: true
            })
          }
        }
      }.width('100%')
      if (this.showRecords && this.calendarMonth === this.currentMonth()) {
        this.CheckCalendar(row)
      }
      Row({ space: 8 }) {
        Text(flag(row, 'active') ? '已启用' : '已暂停').fontSize(14).fontColor($r('app.color.muted'))
        Toggle({ type: ToggleType.Switch, isOn: str(this.pendingSwitch, 'id') === str(row, 'id') ?
          flag(this.pendingSwitch, 'active') : flag(row, 'active') }).selectedColor($r('app.color.accent'))
          .accessibilityText('启用' + str(row, 'name')).onChange((active: boolean) => this.changeHabit(row, active))
        Blank()
        Button('···').accessibilityText('管理' + str(row, 'name')).bindMenu(this.habitMenu(row))
          .width(44).height(44).padding(0).fontSize(21)
          .backgroundColor($r('app.color.mutedSurface')).fontColor($r('app.color.deep'))
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
      .backgroundColor($r('app.color.elevated'))
  }

  @Builder
  DayCard(row: Obj) {
    Column({ space: 10 }) {
      if (flag(row, 'pinned')) {
        Cover({ url: str(row, 'coverUrl'), hero: true })
      }
      Row({ space: 14 }) {
        if (!flag(row, 'pinned')) {
          Cover({ url: str(row, 'coverUrl') })
        }
        Column({ space: 4 }) {
          Heading({ label: (flag(row, 'pinned') ? '置顶 · ' : '') + str(row, 'name') })
          Text(dayDistance(row)).fontColor($r('app.color.deep')).fontSize(18).fontWeight(FontWeight.Medium)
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
      Flex({ wrap: FlexWrap.Wrap }) {
        Action({ label: '编辑', tap: () => this.startEdit(row) })
        Action({
          label: flag(row, 'pinned') ? '取消置顶' : '置顶',
          tap: () => {
            this.phase.save(async () => { await api.patch('/days/' + str(row, 'id'), { pinned: !flag(row, 'pinned') }) })
          }
        })
        Action({
          label: flag(row, 'canDelete') ? '删除' : '隐藏',
          tap: () => this.remove(row),
          active: false,
          danger: true
        })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
      .backgroundColor(this.entityId === str(row, 'id') ? $r('app.color.accentSoft') : $r('app.color.elevated'))
  }

  @Builder
  Catalog() {
    Action({ label: '返回日子', tap: () => { this.showCatalog = false; this.phase.clear() } })
    Feedback({ phase: this.catalogPhase, retry: () => this.loadCatalog() })
    Search({ value: this.filter, placeholder: '搜索节日' }).height(48)
      .onChange((value: string) => { this.filter = value })
    if (!this.catalogPhase.loading && !this.catalogPhase.loadError && !this.matches().length) {
      Caption({ label: '没有找到相关节日' })
    }
    ForEach(this.matches(), (entry: Obj) => {
      Row() {
        Column({ space: 5 }) {
          Text(str(entry, 'name')).fontColor($r('app.color.ink'))
          Caption({ label: (CATALOG_NAMES[str(entry, 'kind')] || '节日') +
            (str(entry, 'calendar') === 'lunar' ? ' · 农历' : ' · 公历') })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (flag(entry, 'added') && !flag(entry, 'hidden')) {
          Caption({ label: '已添加' })
        } else {
          Action({ label: flag(entry, 'hidden') ? '恢复显示' : '添加', tap: () => this.addCatalog(str(entry, 'key')) })
        }
      }.width('100%').padding(12).backgroundColor($r('app.color.surface')).borderRadius(14)
    })
  }

  @Builder
  EnergyPane() {
    if (this.route === 'energy') {
      Heading({ label: '此刻的精力' })
      if (this.logs.length) {
        Caption({ label: '最近一次  ' + num(this.logs[0], 'energy') + ' / 5  ·  ' + stamp(str(this.logs[0], 'loggedAt')) })
      }
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(['平静', '疲惫', '专注', '焦虑', '开心'], (word: string) => {
          Action({ label: word, tap: () => { this.mood = this.mood === word ? '' : word }, active: this.mood === word })
        })
      }
      InputLine({ label: '现在的心情', value: this.mood, write: (s: string) => { this.mood = s }, limit: 40 })
      InputLine({ label: '补充一些细节', value: this.note, write: (s: string) => { this.note = s }, limit: 200 })
      Caption({ label: '轻点分数即可记录，1 表示疲惫，5 表示充沛。' })
      Row({ space: 6 }) {
        ForEach([1, 2, 3, 4, 5], (level: number) => {
          Button(String(level)).height(48).layoutWeight(1).padding(0).fontSize(17)
            .backgroundColor(this.logs.length && num(this.logs[0], 'energy') === level ?
              $r('app.color.accent') : $r('app.color.mutedSurface'))
            .fontColor(this.logs.length && num(this.logs[0], 'energy') === level ?
              $r('app.color.onAccent') : $r('app.color.deep'))
            .accessibilityText('记录精力 ' + level + ' 分').onClick(() => this.saveEnergy(level))
        })
      }.width('100%')
    } else {
      Action({ label: '记录精力', tap: () => this.go('energy', '') })
    }
    Heading({ label: '今日精力' })
    Feedback({ phase: this.energyPhase, retry: () => this.loadEnergy() })
    if (!this.energyPhase.loading && !this.energyPhase.loadError && !this.logs.length) {
      Caption({ label: '今天还没有记录' })
    }
    ForEach(this.logs, (log: Obj) => {
      Column({ space: 4 }) {
        Text(num(log, 'energy') + ' / 5  ' + str(log, 'mood')).fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.deep'))
        Caption({ label: stamp(str(log, 'loggedAt')) + '  ' + str(log, 'note') })
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
        .backgroundColor($r('app.color.surface')).borderRadius(14)
    })
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: 13 }) {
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
                Row() {
                  Action({
                    label: this.route === 'days' ? '新增日子' : '新增习惯',
                    tap: () => this.startEdit({}),
                    active: true
                  })
                  if (this.route === 'days') {
                    Action({ label: '节日库', tap: () => this.openCatalog() })
                  } else if (this.items.length) {
                    Action({ label: this.showRecords ? '收起月历' : '显示月历',
                      tap: () => {
                        this.showRecords = !this.showRecords
                        if (this.showRecords) this.loadCalendar()
                      } })
                  }
                }
                if (!this.phase.loading && !this.phase.loadError && !this.items.length) {
                  Caption({ label: this.route === 'days' ? '从一个值得记住的日子开始。' : '从一件每天想做的小事开始。' })
                }
                if (this.route === 'habits' && this.items.length && this.showRecords) {
                  this.MonthBar()
                  Feedback({ phase: this.calendarPhase, retry: () => this.loadCalendar() })
                }
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.items, (row: Obj) => {
                    Column() {
                      if (this.route === 'habits') {
                        this.HabitCard(row)
                      } else {
                        this.DayCard(row)
                      }
                    }.width(this.paneWidth >= 600 ? '50%' : '100%').padding(this.paneWidth >= 600 ? 6 : { bottom: 12 })
                  })
                }.width('100%')
              }
              if (this.route !== 'habits') {
                this.EnergyPane()
              }
            }
          }.padding(this.paneWidth >= 620 ? 24 : 14).alignItems(HorizontalAlign.Start)
            .width('100%').constraintSize({ maxWidth: this.editing || this.showCatalog || this.route === 'energy' ? 680 : 1040 }).enabled(!this.phase.saving)
        }.height('100%').width('100%').align(Alignment.Top)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.editing && !this.phase.saving && !this.showCatalog)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
  }
}
