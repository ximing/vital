import { api } from '../../core/Api'
import { Obj, str, num, flag, obj, rows, ymd } from '../../core/Json'
import { DayDraft, HabitDraft, monthStart, monthEnd, monthCells, lunarDate } from './Models'
import { guard } from '../../core/Guard'
import { allowLeave, Action, Caption, Heading, InputLine, TimeChoice, Feedback, RequestState, today, stamp, confirmChange } from './Controls'

import { COVERS, MODES } from './Copy'

function dayDistance(day: Obj): string {
  const headline = obj(day, 'headline')
  const kind = str(headline, 'kind')
  const years = num(headline, 'years')
  const distance = kind === 'today' ? '今天' : (kind === 'countdown' ? '还有 ' : '已经 ') + num(headline, 'days') + ' 天'
  return distance + (years > 0 ? ' · ' + years + ' 周年' : '')
}

function titleForHabit(row: Obj): string {
  const start = str(row, 'windowStart')
  const end = str(row, 'windowEnd')
  const goal = num(row, 'targetCount') || num(row, 'todayTotal') || 1
  return (flag(row, 'active') ? '今日 ' + num(row, 'todayDone') + ' / ' + goal : '已暂停') +
    (start || end ? '   ' + (start || '00:00') + ' – ' + (end || '24:00') : '')
}

@Component
struct Cover {
  @Prop url: string
  @State failed: boolean = false

  build() {
    Stack() {
      Text('日').fontSize(26).fontColor($r('app.color.deep'))
      if (!this.failed && this.url.length) {
        Image(this.url).width('100%').height('100%').objectFit(ImageFit.Cover)
          .onError(() => { this.failed = true })
      }
    }.width(60).height(72).borderRadius(12).clip(true).backgroundColor($r('app.color.accentSoft'))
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
  @State items: Obj[] = []
  @State checks: Obj[] = []
  @State outcomes: Obj[] = []
  @State month: string = ''
  @State expanded: string = ''
  @State editing: boolean = false
  @State habit: HabitDraft = new HabitDraft()
  @State day: DayDraft = new DayDraft()
  @State catalog: Obj[] = []
  @State showCatalog: boolean = false
  @State logs: Obj[] = []
  @State mood: string = ''
  @State note: string = ''
  @State energy: number = 3
  private scroll: Scroller = new Scroller()

  private original: string = ''

  aboutToAppear(): void {
    guard.set(this.route, this.entityId, () => {
      const changed = this.editing && this.original !== JSON.stringify(this.route === 'habits' ? this.habit : this.day)
      return allowLeave(this.getUIContext(), changed || !!this.note.trim() || !!this.mood.trim(), this.phase.saving)
    })
    this.expanded = this.entityId
    this.load()
  }

  aboutToDisappear(): void {
    guard.clear(this.route, this.entityId)
  }

  private currentMonth(): string {
    return this.month || today().slice(0, 7) + '-01'
  }

  private load(): void {
    const month = this.currentMonth()
    this.phase.load((): Promise<Obj[]> => {
      if (this.route === 'habits') {
        return Promise.all([api.get('/habits'), api.get('/outcomes?status=open'),
          api.get('/habits/checkins?from=' + month + '&to=' + monthEnd(month))])
      }
      const log = api.get('/energy-logs?date=' + today())
      if (this.route === 'energy') return Promise.all([log])
      return Promise.all([log, api.get('/days')])
    }, (data: Obj[]) => {
      if (this.route === 'habits') {
        this.items = rows(data[0])
        this.outcomes = rows(data[1])
        this.checks = rows(data[2])
      } else {
        this.logs = rows(data[0]).sort((a: Obj, b: Obj) => str(b, 'loggedAt').localeCompare(str(a, 'loggedAt')))
        if (this.route === 'days') {
          const days = rows(data[1])
          // A notification targets a single day. Put it first, retaining the order of other rows.
          this.items = days.filter((d: Obj) => str(d, 'id') === this.entityId)
            .concat(days.filter((d: Obj) => str(d, 'id') !== this.entityId))
        }
      }
    })
  }

  private shiftMonth(amount: number): void {
    this.month = amount === 0 ? '' : monthStart(this.currentMonth(), amount)
    this.checks = []
    this.load()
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
    this.phase.save(async () => {
      this.catalog = rows(await api.get('/days/catalog'))
      this.showCatalog = true
      this.scroll.scrollEdge(Edge.Top)
    }, '')
  }

  private addCatalog(key: string): void {
    this.phase.save(async () => {
      await api.post('/days', { catalogKey: key })
      this.showCatalog = false
    }, '已添加')
  }

  private saveEnergy(): void {
    this.phase.save(async () => {
      await api.post('/energy-logs', { energy: this.energy, mood: this.mood.trim() || null, note: this.note.trim() || null })
      this.note = ''
      this.mood = ''
    }, '精力已记录')
  }

  private checked(row: Obj, day: number): number {
    const entry = this.checks.find((item: Obj) => str(item, 'habitId') === str(row, 'id'))
    if (!entry || day === 0) return 0
    const key = this.currentMonth().slice(0, 8) + String(day).padStart(2, '0')
    const check = rows(entry, 'days').find((item: Obj) => str(item, 'date') === key)
    return check ? num(check, 'done') : 0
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
        limit: 2
      })
    }
    Caption({ label: '打卡时段，留空表示不限' })
    TimeChoice({ label: '开始', value: this.habit.start, write: (s: string) => { this.habit.start = s } })
    TimeChoice({ label: '结束', value: this.habit.end, write: (s: string) => { this.habit.end = s } })
    Caption({ label: '关联线程' })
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
      Flex({ wrap: FlexWrap.Wrap }) {
        Action({ label: '公历', tap: () => { this.day.lunar = false }, active: !this.day.lunar })
        Action({ label: '农历', tap: () => { this.day.lunar = true }, active: this.day.lunar })
        if (this.day.lunar) {
          Action({ label: '闰月', tap: () => { this.day.leap = !this.day.leap }, active: this.day.leap })
        }
        Action({ label: '每年重复', tap: () => { this.day.yearly = !this.day.yearly }, active: this.day.yearly })
      }
      if (this.day.lunar) {
        Caption({ label: '农历年月日，例 2026-08-15' })
        InputLine({ label: 'YYYY-MM-DD', value: this.day.date, write: (s: string) => { this.day.date = s }, limit: 10 })
      } else {
        Action({ label: '公历  ' + this.day.date, tap: () => this.selectDay() })
      }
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
    Caption({ label: '封面' })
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
          this.phase.save(async () => { this.day.uploadId = str(await api.pickImage(), 'id') }, '照片已选，保存后生效')
        },
        active: !!this.day.uploadId
      })
    }
    this.SaveButtons()
  }

  @Builder
  CheckCalendar(row: Obj) {
    Flex({ wrap: FlexWrap.Wrap }) {
      Action({ label: '上月', tap: () => this.shiftMonth(-1) })
      Action({ label: this.currentMonth().slice(0, 7), tap: () => this.shiftMonth(0), active: true })
      Action({ label: '下月', tap: () => this.shiftMonth(1) })
    }
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(num(api.user, 'weekStartsOn', 1) === 0 ? '日一二三四五六'.split('') : '一二三四五六日'.split(''),
        (weekday: string) => {
          Text(weekday).width('14.28%').height(30).fontColor($r('app.color.muted')).fontSize(13)
            .textAlign(TextAlign.Center)
        })
      ForEach(monthCells(this.currentMonth(), num(api.user, 'weekStartsOn', 1)), (day: number) => {
        Column() {
          Text(day ? String(day) : '').fontSize(14)
            .fontColor(this.checked(row, day) ? $r('app.color.deep') : $r('app.color.muted'))
          if (this.checked(row, day)) {
            Text('✓ ' + this.checked(row, day)).fontColor($r('app.color.deep')).fontSize(11)
          }
        }.width('14.28%').height(41).justifyContent(FlexAlign.Center).borderRadius(10)
          .backgroundColor(this.checked(row, day) ? $r('app.color.accentSoft') : $r('app.color.surface'))
      })
    }
  }

  @Builder
  HabitCard(row: Obj) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 6 }) {
          Heading({ label: str(row, 'name') })
          Caption({ label: titleForHabit(row) })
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
      Flex({ wrap: FlexWrap.Wrap }) {
        Action({
          label: '打卡记录',
          tap: () => { this.expanded = this.expanded === str(row, 'id') ? '' : str(row, 'id') },
          active: this.expanded === str(row, 'id')
        })
        Action({ label: '编辑', tap: () => this.startEdit(row) })
        Action({
          label: flag(row, 'active') ? '暂停' : '恢复',
          tap: () => {
            this.phase.save(async () => { await api.patch('/habits/' + str(row, 'id'), { active: !flag(row, 'active') }) })
          }
        })
        Action({ label: '删除', tap: () => this.remove(row), active: false, danger: true })
      }
      if (this.expanded === str(row, 'id')) {
        this.CheckCalendar(row)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
      .backgroundColor($r('app.color.surface'))
  }

  @Builder
  DayCard(row: Obj) {
    Column({ space: 10 }) {
      Row({ space: 14 }) {
        Cover({ url: str(row, 'coverUrl') })
        Column({ space: 4 }) {
          Heading({ label: (flag(row, 'pinned') ? '置顶 · ' : '') + str(row, 'name') })
          Text(dayDistance(row)).fontColor($r('app.color.deep')).fontSize(18).fontWeight(FontWeight.Medium)
          Caption({ label: str(row, 'lunarLabel') || str(row, 'solarLabel', str(row, 'anchorYmd')) })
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
      .backgroundColor(this.entityId === str(row, 'id') ? $r('app.color.accentSoft') : $r('app.color.surface'))
  }

  @Builder
  Catalog() {
    Action({ label: '返回日子', tap: () => { this.showCatalog = false; this.phase.clear() } })
    ForEach(this.catalog, (entry: Obj) => {
      Row() {
        Text(str(entry, 'name')).fontColor($r('app.color.ink')).layoutWeight(1)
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
      Caption({ label: '从 1 到 5，分数越高表示精力越充沛。' })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach([1, 2, 3, 4, 5], (level: number) => {
          Action({ label: String(level), tap: () => { this.energy = level }, active: this.energy === level })
        })
      }
      InputLine({ label: '现在的心情', value: this.mood, write: (s: string) => { this.mood = s }, limit: 40 })
      InputLine({ label: '补充一些细节', value: this.note, write: (s: string) => { this.note = s }, limit: 200 })
      Action({ label: '记录精力', tap: () => this.saveEnergy(), active: true })
    } else {
      Action({ label: '记录精力', tap: () => this.go('energy', '') })
    }
    Heading({ label: '今日精力' })
    if (!this.logs.length) {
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
                }
              }
              if (!this.phase.loading && !this.phase.loadError && !this.items.length) {
                Caption({ label: this.route === 'days' ? '从一个值得记住的日子开始。' : '从一件每天想做的小事开始。' })
              }
              ForEach(this.items, (row: Obj) => {
                if (this.route === 'habits') {
                  this.HabitCard(row)
                } else {
                  this.DayCard(row)
                }
              })
            }
            if (this.route !== 'habits') {
              this.EnergyPane()
            }
          }
        }.padding(this.paneWidth >= 620 ? 24 : 14).alignItems(HorizontalAlign.Start)
          .width('100%').constraintSize({ maxWidth: 720 }).enabled(!this.phase.saving)
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%')
  }
}
