import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction, VIconButton, VSegment } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { api, origin } from '../../core/Api'
import { Obj, str, num, flag, obj, rows, ymd } from '../../core/Json'
import { DayDraft, HabitDraft, monthStart, monthEnd, habitActivity, habitTickDelta, habitCalendar, HabitCell, lunarDate, CatalogGroup, catalogGroups, heroDayIds } from './Models'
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

@Observed
class HabitCardState {
  id: string = ''
  row: Obj = {}
  name: string = ''
  createdBy: string = ''
  active: boolean = true
  todayDone: number = 0
  goal: number = 1
  subtitle: string = ''
  pendingTick: boolean = false
  switching: boolean = false
  switchOn: boolean = true
  showCalendar: boolean = false
  weekStartsOn: number = 1
  paneWidth: number = 0
  cells: HabitCell[] = []
}

class HabitCardSource implements IDataSource {
  private listeners: DataChangeListener[] = []
  private items: HabitCardState[] = []

  update(next: HabitCardState[]): void {
    const sameOrder = next.length === this.items.length &&
      next.every((card: HabitCardState, idx: number) => card.id === this.items[idx].id && card === this.items[idx])
    this.items = next
    if (sameOrder) return
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }

  reload(): void {
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }

  totalCount(): number {
    return this.items.length
  }

  getData(index: number): HabitCardState {
    return this.items[index]
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((current: DataChangeListener) => current !== listener)
  }
}

@Observed
class CatalogGroupView {
  kind: string = ''
  title: string = ''
  items: Obj[] = []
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
struct HabitCard {
  @ObjectLink card: HabitCardState
  onTick: (row: Obj) => void = () => {}
  onToggle: (row: Obj, active: boolean) => void = () => {}
  onEdit: (row: Obj) => void = () => {}
  onRemove: (row: Obj) => void = () => {}

  private habitMenu(): MenuElement[] {
    return [
      { value: '编辑', action: () => this.onEdit(this.card.row) },
      { value: '删除', action: () => this.onRemove(this.card.row) }
    ]
  }

  @Builder
  CheckCalendar() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.card.weekStartsOn === 0 ? '日一二三四五六'.split('') : '一二三四五六日'.split(''),
        (weekday: string) => {
          Text(weekday).width('14.28%').height(26).fontColor($r('app.color.subtle')).fontSize(VType.caption)
            .textAlign(TextAlign.Center)
        }, (weekday: string) => weekday)
      ForEach(this.card.cells, (cell: HabitCell) => {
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
      }, (cell: HabitCell, index: number) => cell.date ? (cell.date + ':' + cell.state + ':' + cell.done) : ('blank-' + index))
    }.width('100%')
  }

  build() {
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.sm }) {
        Column({ space: VSpace.xs }) {
          Heading({ label: this.card.name })
          if (this.card.createdBy === 'agent') {
            Caption({ label: '由 AI 创建的习惯' })
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.card.active) {
          if (this.card.todayDone >= this.card.goal) {
            Row({ space: VSpace.xs }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(VSize.icon).fontColor([$r('app.color.accent')])
              Text('已达标').fontSize(VType.control).fontColor($r('app.color.deep'))
            }.accessibilityGroup(true).accessibilityText('今日已达标')
          } else {
            VAction({
              label: this.card.pendingTick ? '打卡中…' : '打卡',
              mode: 'plain',
              disabled: this.card.pendingTick,
              tap: () => { this.onTick(this.card.row) }
            })
          }
        }
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.gearshape')).fontSize(VSize.icon).fontColor([$r('app.color.muted')])
        }.accessibilityText('管理' + this.card.name).bindMenu(this.habitMenu())
          .width(VSize.denseHit).height(VSize.denseHit).padding(0).backgroundColor(Color.Transparent)
      }.width('100%')
      Caption({ label: this.card.subtitle })
      if (this.card.active && (this.card.goal > 1 || this.card.paneWidth >= 560)) {
        Row({ space: VSpace.sm }) {
          Stack({ alignContent: Alignment.Start }) {
            Row().height(4).width('100%').borderRadius(2).backgroundColor($r('app.color.mutedSurface'))
            Row().height(4).width(Math.min(100, 100 * this.card.todayDone / this.card.goal) + '%')
              .borderRadius(2).backgroundColor($r('app.color.accent'))
          }.layoutWeight(1)
          Text('今日 ' + this.card.todayDone + ' / ' + this.card.goal).fontSize(VType.caption).fontColor($r('app.color.deep'))
        }.width('100%').constraintSize({ minHeight: VSpace.xxl })
      }
      if (this.card.showCalendar) {
        this.CheckCalendar()
      }
      Row({ space: VSpace.sm }) {
        Text(this.card.active ? '已启用' : '已暂停').fontSize(VType.control).fontColor($r('app.color.muted'))
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.card.switchOn }).selectedColor($r('app.color.accent'))
          .enabled(!this.card.switching)
          .accessibilityText('启用' + this.card.name)
          .onChange((active: boolean) => {
            if (active !== this.card.switchOn) this.onToggle(this.card.row, active)
          })
      }.width('100%').constraintSize({ minHeight: VSize.denseHit })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
struct CatalogGroupSection {
  @ObjectLink group: CatalogGroupView
  @Link pendingKeys: string[]
  onAdd: (key: string) => void = () => {}

  build() {
    Column({ space: VSpace.xs }) {
      SectionTitle({ label: this.group.title + '  ' + this.group.items.length, icon: $r('sys.symbol.calendar') })
      ForEach(this.group.items, (entry: Obj) => {
        Row() {
          Column({ space: 5 }) {
            Text(str(entry, 'name')).fontSize(VType.body).fontColor($r('app.color.ink'))
            Caption({ label: str(entry, 'calendar') === 'lunar' ? '农历' : '公历' })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (flag(entry, 'added') && !flag(entry, 'hidden')) {
            Caption({ label: '已添加' })
          } else {
            VAction({
              label: this.pendingKeys.includes(str(entry, 'key')) ? '添加中…' :
                (flag(entry, 'hidden') ? '恢复显示' : '添加'),
              disabled: this.pendingKeys.includes(str(entry, 'key')),
              tap: () => { this.onAdd(str(entry, 'key')) }
            })
          }
        }.width('100%').constraintSize({ minHeight: VSize.hit })
        Divider().color($r('app.color.line'))
      }, (entry: Obj) => str(entry, 'key') + ':' + String(flag(entry, 'added')) + ':' + String(flag(entry, 'hidden')) +
        ':' + String(this.pendingKeys.includes(str(entry, 'key'))))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct Routines {
  @Prop pageKey: number = 0
  @Prop @Watch('load') revision: number
  @Prop @Watch('onRouteChange') route: string
  @Prop @Watch('onRouteChange') entityId: string
  @Prop @Watch('onPaneChange') paneWidth: number
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State calendarPhase: RequestState = new RequestState()
  @State threadPhase: RequestState = new RequestState()
  @State energyPhase: RequestState = new RequestState()
  @State catalogPhase: RequestState = new RequestState()
  @State items: Obj[] = []
  @State private habitCards: HabitCardState[] = []
  @State private habitProgressLabel: string = '今日习惯'
  @State private heroIds: string[] = []
  @State private pendingSwitch: Obj = {}
  @State private pendingHabitIds: string[] = []
  @State private uploadingCover: boolean = false
  @State private savingEnergy: boolean = false
  @State private pendingCatalogKeys: string[] = []
  @State checks: Obj[] = []
  @State outcomes: Obj[] = []
  @State month: string = ''
  @State calendarMonth: string = ''
  @State private calendarVersion: number = 0
  private logDate: string = ''
  private requestId: number = 0
  private pendingReload: boolean = false
  private guardedRoute: string = ''
  private guardedId: string = ''
  private calendarCache: Map<string, HabitCell[]> = new Map()
  private habitCardMap: Map<string, HabitCardState> = new Map()
  private habitSource: HabitCardSource = new HabitCardSource()
  private catalogGroupMap: Map<string, CatalogGroupView> = new Map()
  @State showRecords: boolean = true
  @State filter: string = ''
  @State coverPreview: string = ''
  @State editing: boolean = false
  @State sheetOpen: boolean = false
  @State habit: HabitDraft = new HabitDraft()
  @State day: DayDraft = new DayDraft()
  @State catalog: Obj[] = []
  @State private cachedCatalogGroups: CatalogGroupView[] = []
  @State showCatalog: boolean = false
  @State logs: Obj[] = []
  @State mood: string = ''
  @State note: string = ''
  @State refreshing: boolean = false
  private scroll: Scroller = new Scroller()
  private habitScroller: Scroller = new Scroller()

  private original: string = ''

  private isEditorDirty(): boolean {
    return this.editing && this.original !== JSON.stringify(this.route === 'habits' ? this.habit : this.day)
  }

  private installGuard(): void {
    this.guardedRoute = this.route
    this.guardedId = this.entityId
    guard.set(this.guardedRoute, this.guardedId, () => {
      return allowLeave(this.getUIContext(), this.isEditorDirty() || !!this.note.trim() || !!this.mood.trim(),
        this.phase.saving || this.uploadingCover || this.savingEnergy)
    }, undefined, this.pageKey)
  }

  aboutToAppear(): void {
    this.installGuard()
    this.load()
  }

  aboutToDisappear(): void {
    this.requestId++
    this.phase.dispose()
    this.calendarPhase.dispose()
    this.threadPhase.dispose()
    this.energyPhase.dispose()
    this.catalogPhase.dispose()
    guard.clear(this.guardedRoute, this.guardedId, this.pageKey)
  }

  private onPaneChange(): void {
    if (this.route === 'habits') this.syncHabitCards()
  }

  private onRouteChange(): void {
    const routeChanged = this.route !== this.guardedRoute
    guard.clear(this.guardedRoute, this.guardedId, this.pageKey)
    this.installGuard()
    if (routeChanged) {
      this.sheetOpen = false
      this.editing = false
      this.showCatalog = false
      this.habit = new HabitDraft()
      this.day = new DayDraft()
      this.original = ''
      this.filter = ''
      this.coverPreview = ''
      this.mood = ''
      this.note = ''
      this.pendingSwitch = {}
      this.pendingHabitIds = []
      this.pendingReload = false
      this.uploadingCover = false
      this.savingEnergy = false
      this.pendingCatalogKeys = []
      this.items = []
      this.habitCards = []
      this.habitSource.update([])
      this.habitProgressLabel = '今日习惯'
      this.habitCardMap.clear()
      this.heroIds = []
      this.checks = []
      this.logs = []
      this.catalog = []
      this.cachedCatalogGroups = []
      this.catalogGroupMap.clear()
      this.calendarCache.clear()
      this.calendarVersion = 0
      this.phase.clear()
      this.phase.loadError = ''
      this.phase.resetLoading()
      this.calendarPhase.clear()
      this.calendarPhase.loadError = ''
      this.calendarPhase.resetLoading()
      this.threadPhase.clear()
      this.threadPhase.loadError = ''
      this.threadPhase.resetLoading()
      this.energyPhase.clear()
      this.energyPhase.loadError = ''
      this.energyPhase.resetLoading()
      this.catalogPhase.clear()
      this.catalogPhase.loadError = ''
      this.catalogPhase.resetLoading()
      try { this.scroll.scrollEdge(Edge.Top) } catch {}
      try { this.habitScroller.scrollEdge(Edge.Top) } catch {}
    }
    this.load()
  }

  private closeSheet(clearFeedback: boolean = false): void {
    this.sheetOpen = false
    this.editing = false
    this.showCatalog = false
    if (clearFeedback) this.phase.clear()
  }

  private currentMonth(): string {
    return this.month || today().slice(0, 7) + '-01'
  }

  private rebuildCalendarCache(): void {
    const next = new Map<string, HabitCell[]>()
    if (this.route !== 'habits' || !this.showRecords || this.calendarMonth !== this.currentMonth()) {
      this.calendarCache = next
      return
    }
    const month = this.currentMonth()
    const weekStart = num(api.user, 'weekStartsOn', 1)
    const now = today()
    const zone = str(api.user, 'timezone', 'Asia/Shanghai')
    const checksByHabit = new Map<string, Obj[]>()
    for (const entry of this.checks) {
      checksByHabit.set(str(entry, 'habitId'), rows(entry, 'days'))
    }
    for (const row of this.items) {
      const id = str(row, 'id')
      next.set(id, habitCalendar(month, weekStart, row, checksByHabit.get(id) || [], now, zone))
    }
    this.calendarCache = next
  }

  private updateHabitCalendar(row: Obj): void {
    if (this.route !== 'habits' || !this.showRecords || this.calendarMonth !== this.currentMonth()) return
    const id = str(row, 'id')
    const entry = this.checks.find((item: Obj) => str(item, 'habitId') === id)
    this.calendarCache.set(id, habitCalendar(this.currentMonth(), num(api.user, 'weekStartsOn', 1), row,
      entry ? rows(entry, 'days') : [], today(), str(api.user, 'timezone', 'Asia/Shanghai')))
  }

  private syncHabitCards(): void {
    if (this.route !== 'habits') return
    const showCal = this.showRecords && this.calendarMonth === this.currentMonth()
    const weekStart = num(api.user, 'weekStartsOn', 1)
    const switchId = str(this.pendingSwitch, 'id')
    const switchActive = flag(this.pendingSwitch, 'active')
    const seen = new Set<string>()
    const nextCards: HabitCardState[] = []
    let enabledCount = 0
    let doneCount = 0
    for (const row of this.items) {
      const id = str(row, 'id')
      if (!id) continue
      seen.add(id)
      const active = flag(row, 'active')
      const done = num(row, 'todayDone')
      const goal = habitGoal(row)
      if (active) {
        enabledCount++
        if (done >= goal) doneCount++
      }
      let card = this.habitCardMap.get(id)
      if (!card) {
        card = new HabitCardState()
        card.id = id
        this.habitCardMap.set(id, card)
      }
      const name = str(row, 'name')
      const createdBy = str(row, 'createdBy')
      const subtitle = titleForHabit(row, this.outcomes)
      const pendingTick = this.pendingHabitIds.includes(id)
      const switching = switchId === id
      const switchOn = switching ? switchActive : active
      const cells = showCal ? this.calendar(row) : []
      if (card.row !== row) card.row = row
      if (card.name !== name) card.name = name
      if (card.createdBy !== createdBy) card.createdBy = createdBy
      if (card.active !== active) card.active = active
      if (card.todayDone !== done) card.todayDone = done
      if (card.goal !== goal) card.goal = goal
      if (card.subtitle !== subtitle) card.subtitle = subtitle
      if (card.pendingTick !== pendingTick) card.pendingTick = pendingTick
      if (card.switching !== switching) card.switching = switching
      if (card.switchOn !== switchOn) card.switchOn = switchOn
      if (card.showCalendar !== showCal) card.showCalendar = showCal
      if (card.weekStartsOn !== weekStart) card.weekStartsOn = weekStart
      if (card.paneWidth !== this.paneWidth) card.paneWidth = this.paneWidth
      if (card.cells !== cells) card.cells = cells
      nextCards.push(card)
    }
    this.habitCardMap.forEach((_value: HabitCardState, key: string) => {
      if (!seen.has(key)) this.habitCardMap.delete(key)
    })
    this.habitProgressLabel = enabledCount ? '今日达标  ' + doneCount + ' / ' + enabledCount : '今日习惯'
    this.habitCards = nextCards
    this.habitSource.update(nextCards)
  }

  private rebuildCatalogGroups(): void {
    const groups: CatalogGroup[] = catalogGroups(this.catalog, this.filter, CATALOG_NAMES)
    const seen = new Set<string>()
    const next: CatalogGroupView[] = []
    for (const group of groups) {
      seen.add(group.kind)
      let view = this.catalogGroupMap.get(group.kind)
      if (!view) {
        view = new CatalogGroupView()
        view.kind = group.kind
        this.catalogGroupMap.set(group.kind, view)
      }
      if (view.title !== group.title) view.title = group.title
      view.items = group.items
      next.push(view)
    }
    this.catalogGroupMap.forEach((_value: CatalogGroupView, key: string) => {
      if (!seen.has(key)) this.catalogGroupMap.delete(key)
    })
    this.cachedCatalogGroups = next
  }

  private loadCalendar(): Promise<void> {
    const month = this.currentMonth()
    if (month !== this.calendarMonth) this.calendarPhase.resetLoading()
    return this.calendarPhase.load(() => Promise.all([
      api.get('/habits/checkins?from=' + month + '&to=' + monthEnd(month))
    ]), (data: Obj[]) => {
      this.checks = rows(data[0])
      const monthChanged = this.calendarMonth !== month
      this.calendarMonth = month
      this.rebuildCalendarCache()
      if (monthChanged) this.calendarVersion++
      this.syncHabitCards()
      if (monthChanged) this.habitSource.reload()
    })
  }

  private loadThreads(): Promise<void> {
    return this.threadPhase.load(() => Promise.all([api.get('/outcomes?status=open')]), (data: Obj[]) => {
      this.outcomes = rows(data[0])
      this.syncHabitCards()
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
      this.rebuildCatalogGroups()
    })
  }

  private load(): void {
    if (this.route === 'habits' && this.pendingHabitIds.length > 0) {
      this.pendingReload = true
      this.refreshing = false
      return
    }
    // Failed secondary reads must not hide days, prevent a tick, or paint unsynced days as missed.
    const requests: Promise<void>[] = []
    const request = ++this.requestId
    if (this.route !== 'energy') {
      const path = this.route === 'habits' ? '/habits' : '/days'
      requests.push(this.phase.load(() => Promise.all([api.get(path)]), (data: Obj[]) => {
        if (this.route === 'habits' && this.pendingHabitIds.length > 0) {
          this.pendingReload = true
          return
        }
        this.items = rows(data[0]).sort((a: Obj, b: Obj) =>
          Number(str(b, 'id') === this.entityId) - Number(str(a, 'id') === this.entityId))
        if (this.route === 'days') {
          this.heroIds = heroDayIds(this.items, 2)
        } else {
          this.rebuildCalendarCache()
          this.syncHabitCards()
        }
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
      if (request === this.requestId && !this.phase.isDisposed()) this.refreshing = false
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
    this.showCatalog = false
    this.editing = true
    this.sheetOpen = true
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
    const isHabit = this.route === 'habits'
    const isEdit = !!(isHabit ? this.habit.id : this.day.id)
    const okMsg = isHabit ? (isEdit ? '习惯已保存' : '已添加习惯') : (isEdit ? '日子已保存' : '已添加日子')
    this.phase.save(async () => {
      const path = '/' + this.route
      const draft = isHabit ? this.habit : this.day
      const data = draft.payload()
      if (draft.id) await api.patch(path + '/' + draft.id, data)
      else await api.post(path, data)
      this.closeSheet(false)
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) vToast.error(this.phase.error)
      else vToast.success(okMsg)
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
      }, '').then(() => {
        if (this.phase.isDisposed()) return
        if (this.phase.error) {
          vToast.error(this.phase.error)
          this.phase.clear()
        } else {
          vToast.success('已' + action)
        }
      })
    })
  }

  private openCatalog(): void {
    this.phase.clear()
    this.filter = ''
    this.editing = false
    this.showCatalog = true
    this.sheetOpen = true
    this.rebuildCatalogGroups()
    this.loadCatalog()
  }

  private async addCatalog(key: string): Promise<void> {
    if (this.pendingCatalogKeys.includes(key)) return
    this.pendingCatalogKeys = this.pendingCatalogKeys.concat(key)
    this.phase.clear()
    try {
      await api.post('/days', { catalogKey: key })
      if (this.phase.isDisposed()) return
      this.catalog = this.catalog.map((item: Obj) => {
        if (str(item, 'key') !== key) return item
        const selected: Obj = {}
        for (const field of Object.keys(item)) selected[field] = item[field]
        selected['added'] = true
        selected['hidden'] = false
        return selected
      })
      this.rebuildCatalogGroups()
      vToast.success('已添加到我的日子')
    } catch (err) {
      if (!this.phase.isDisposed()) {
        const msg = (err as Error).message || '添加失败，请重试'
        this.phase.error = msg
        vToast.error(msg)
      }
    } finally {
      if (!this.phase.isDisposed()) {
        this.pendingCatalogKeys = this.pendingCatalogKeys.filter((item: string) => item !== key)
      }
    }
  }

  private async uploadCover(): Promise<void> {
    if (this.uploadingCover) return
    this.uploadingCover = true
    this.phase.clear()
    try {
      const photo: Obj | null = await api.pickImage()
      if (!photo || this.phase.isDisposed()) return
      this.day.uploadId = str(photo, 'id')
      this.coverPreview = str(photo, 'url')
      vToast.success('封面照片已选，保存后生效')
    } catch (err) {
      if (!this.phase.isDisposed()) {
        const msg = (err as Error).message || '图片上传失败，请重试'
        this.phase.error = msg
        vToast.error(msg)
      }
    } finally {
      if (!this.phase.isDisposed()) this.uploadingCover = false
    }
  }

  private async saveEnergy(level: number): Promise<void> {
    if (this.savingEnergy) return
    this.savingEnergy = true
    this.phase.clear()
    try {
      await api.post('/energy-logs', { energy: level, mood: this.mood.trim() || null, note: this.note.trim() || null })
      if (!this.phase.isDisposed()) {
        this.note = ''
        this.mood = ''
        vToast.success('精力已记录（' + level + ' / 5）')
      }
    } catch (err) {
      if (!this.phase.isDisposed()) vToast.error((err as Error).message || '记录失败，请重试')
    } finally {
      if (!this.phase.isDisposed()) this.savingEnergy = false
    }
  }

  private async tickHabit(row: Obj): Promise<void> {
    const id = str(row, 'id')
    if (!id || this.pendingHabitIds.includes(id) || num(row, 'todayDone') >= habitGoal(row)) return
    this.pendingHabitIds = this.pendingHabitIds.concat(id)
    this.phase.clear()
    this.items = habitTickDelta(this.items, id, 1)
    const optimistic = this.items.find((item: Obj) => str(item, 'id') === id)
    if (optimistic) this.updateHabitCalendar(optimistic)
    this.syncHabitCards()
    try {
      await api.post('/habits/' + id + '/tick')
      if (!this.phase.isDisposed()) vToast.success('已打卡')
    } catch (err) {
      if (!this.phase.isDisposed()) {
        this.items = habitTickDelta(this.items, id, -1)
        const reverted = this.items.find((item: Obj) => str(item, 'id') === id)
        if (reverted) this.updateHabitCalendar(reverted)
        vToast.error((err as Error).message || '打卡失败，已恢复原状态')
      }
    } finally {
      if (!this.phase.isDisposed()) {
        this.pendingHabitIds = this.pendingHabitIds.filter((item: string) => item !== id)
        this.syncHabitCards()
        if (this.pendingHabitIds.length === 0 && this.pendingReload) {
          this.pendingReload = false
          this.load()
        }
      }
    }
  }

  private changeHabit(row: Obj, enabled: boolean): void {
    if (flag(row, 'active') === enabled) return
    const id = str(row, 'id')
    this.phase.save(async () => {
      // Bind the native switch to the pending value, then restore the authoritative
      // row on failure so a second tap immediately retries the failed action.
      this.pendingSwitch = { id: id, active: enabled }
      this.syncHabitCards()
      try {
        await api.patch('/habits/' + id, { active: enabled })
        this.items = habitActivity(this.items, id, enabled)
        this.rebuildCalendarCache()
      } finally {
        if (!this.phase.isDisposed()) {
          this.pendingSwitch = {}
          this.syncHabitCards()
        }
      }
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success(enabled ? '已恢复习惯' : '已暂停习惯')
      }
    })
  }

  private calendar(row: Obj): HabitCell[] {
    const id = str(row, 'id')
    const cached = this.calendarCache.get(id)
    if (cached) return cached
    const entry = this.checks.find((item: Obj) => str(item, 'habitId') === id)
    const built = habitCalendar(this.currentMonth(), num(api.user, 'weekStartsOn', 1), row,
      entry ? rows(entry, 'days') : [], today(), str(api.user, 'timezone', 'Asia/Shanghai'))
    this.calendarCache.set(id, built)
    return built
  }

  private toggleReminder(n: number): void {
    this.day.reminders = this.day.reminders.includes(n)
      ? this.day.reminders.filter((v: number) => n !== v) : this.day.reminders.concat(n)
  }

  @Builder
  SaveButtons() {
    Row() {
      Blank()
      VAction({ mode: 'plain', label: '取消', disabled: this.phase.saving || this.uploadingCover,
        tap: () => this.closeSheet(true) })
      VAction({ label: '保存', disabled: this.phase.saving || this.uploadingCover,
        tap: () => this.saveDraft(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  HabitEditor() {
    Heading({ label: this.habit.id ? '编辑习惯' : '新习惯' })
    InputLine({ label: '习惯名称', value: this.habit.name, write: (s: string) => { this.habit.name = s } })
    if (!this.habit.id) {
      VSegment({ labels: ['每天一次', '每天多次'], selected: this.habit.kind === 'daily' ? 0 : 1,
        select: (index: number) => { this.habit.kind = index === 0 ? 'daily' : 'count' } })
    } else {
      Row({ space: VSpace.sm }) {
        Text('习惯类型').fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
        Caption({ label: (this.habit.kind === 'count' ? '每天多次' : '每天一次') + '（创建后不可更改）' })
      }.width('100%').constraintSize({ minHeight: VSize.denseHit })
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
      }, (item: Obj) => str(item, 'id'))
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
      }, (mode: string) => mode)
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
      }, (n: number) => String(n))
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
      }, (key: string) => key)
      VAction({
        label: this.uploadingCover ? '上传中…' : (this.day.uploadId ? '更换照片' : '从相册上传'),
        disabled: this.uploadingCover,
        tap: () => { this.uploadCover() },
        mode: 'choice', active: !!this.day.uploadId
      })
    }
    this.SaveButtons()
  }

  @Builder
  RoutinesBar() {
    Row({ space: VSpace.xs }) {
      Column() {
        if (this.route === 'habits') {
          SectionTitle({ label: this.habitProgressLabel, icon: $r('sys.symbol.checkmark_circle') })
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
            this.rebuildCalendarCache()
            this.syncHabitCards()
            if (this.showRecords) this.loadCalendar()
          } })
      }.width('100%')
      if (this.showRecords) {
        Feedback({ phase: this.calendarPhase, retry: () => this.loadCalendar() })
      }
    }
  }

  @Builder
  DayCard(row: Obj, hero: boolean) {
    Column({ space: 10 }) {
      if (hero) {
        Cover({ url: str(row, 'coverUrl'), hero: true })
      }
      Row({ space: VSpace.md }) {
        if (!hero) {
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
          label: flag(row, 'pinned') ? '取消置顶' : '置顶', mode: 'plain', disabled: this.phase.saving,
          tap: () => {
            const wasPinned = flag(row, 'pinned')
            this.phase.save(async () => { await api.patch('/days/' + str(row, 'id'), { pinned: !wasPinned }) }, '')
              .then(() => {
                if (this.phase.isDisposed()) return
                if (this.phase.error) {
                  vToast.error(this.phase.error)
                  this.phase.clear()
                } else {
                  vToast.success(wasPinned ? '已取消置顶' : '已置顶')
                }
              })
          }
        })
        VAction({
          label: flag(row, 'canDelete') ? '删除' : '隐藏',
          disabled: this.phase.saving,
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
    Row() {
      Heading({ label: '节日库' })
      Blank()
      VAction({ mode: 'plain', label: '关闭', tap: () => this.closeSheet(true) })
    }.width('100%')
    Feedback({ phase: this.catalogPhase, retry: () => this.loadCatalog() })
    Search({ value: this.filter, placeholder: '搜索节日' }).height(VSize.field)
      .onChange((value: string) => {
        this.filter = value
        this.rebuildCatalogGroups()
      })
    if (!this.catalogPhase.loading && !this.catalogPhase.loadError && !this.cachedCatalogGroups.length) {
      Caption({ label: '没有找到相关节日' })
    }
    ForEach(this.cachedCatalogGroups, (group: CatalogGroupView) => {
      CatalogGroupSection({
        group: group,
        pendingKeys: this.pendingCatalogKeys,
        onAdd: (key: string) => { this.addCatalog(key) }
      })
    }, (group: CatalogGroupView) => group.kind)
  }

  @Builder
  SheetContent() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll() {
        Column({ space: VSpace.md }) {
          if (this.editing) {
            if (this.route === 'habits') {
              this.HabitEditor()
            } else {
              this.DayEditor()
            }
          } else if (this.showCatalog) {
            this.Catalog()
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.sm, bottom: VSpace.xxl })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
        .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
        .edgeEffect(VScroll.edge, VScroll.nested)
    }.width('100%').height('100%')
  }

  @Builder
  EnergyScale() {
    Column({ space: VSpace.xs }) {
      Caption({ label: '轻点分数即可记录' })
      Row({ space: VSpace.xs }) {
        ForEach([1, 2, 3, 4, 5], (level: number) => {
          Column() {
            VAction({ label: String(level), mode: 'choice', fill: true, disabled: this.savingEnergy,
              active: this.logs.length > 0 && num(this.logs[0], 'energy') === level, tap: () => { this.saveEnergy(level) } })
          }.layoutWeight(1).accessibilityGroup(true).accessibilityText('记录精力 ' + level + ' 分')
        }, (level: number) => String(level))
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
          }, (step: number) => String(step))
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
        }, (word: string) => word)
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
    if (this.energyPhase.loading && !this.logs.length) {
      VSkeletonRows({ count: 4 })
    } else if (!this.energyPhase.loading && !this.energyPhase.loadError && !this.logs.length) {
      Caption({ label: '今天还没有记录' })
    }
    ForEach(this.logs, (log: Obj) => {
      this.EnergyLog(log)
    }, (log: Obj, index: number) => str(log, 'id') || (str(log, 'loggedAt') + '-' + index))
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Refresh({ refreshing: $$this.refreshing }) {
        if (this.route === 'habits') {
          List({ scroller: this.habitScroller }) {
            ListItem() {
              Column({ space: VSpace.sm }) {
                this.RoutinesBar()
                if (this.phase.loading && !this.habitCards.length) {
                  VSkeletonRows({ count: 4 })
                } else if (!this.phase.loading && !this.phase.loadError && !this.items.length) {
                  Caption({ label: '从一件每天想做的小事开始。' })
                }
              }.width('100%').constraintSize({ maxWidth: 1040 }).alignItems(HorizontalAlign.Start)
                .padding({
                  left: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
                  right: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
                  top: VSpace.sm,
                  bottom: VSpace.sm
                })
            }.width('100%')
            LazyForEach(this.habitSource, (card: HabitCardState) => {
              ListItem() {
                Column({ space: VSpace.md }) {
                  Divider().color($r('app.color.line'))
                  HabitCard({
                    card: card,
                    onTick: (row: Obj) => { this.tickHabit(row) },
                    onToggle: (row: Obj, active: boolean) => { this.changeHabit(row, active) },
                    onEdit: (row: Obj) => { this.startEdit(row) },
                    onRemove: (row: Obj) => { this.remove(row) }
                  })
                }.width('100%').constraintSize({ maxWidth: 1040 }).alignItems(HorizontalAlign.Start)
                  .padding({
                    left: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
                    right: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
                    bottom: VSpace.sm
                  })
              }.width('100%')
            }, (card: HabitCardState) => card.id + ':' + this.calendarVersion)
            ListItem() {
              Row().width('100%').height(VSpace.xxl)
            }.width('100%')
          }.height('100%').width('100%').alignListItem(ListItemAlign.Center).cachedCount(4)
            .edgeEffect(VScroll.edge, VScroll.page)
        } else {
          Scroll(this.scroll) {
            Column({ space: VSpace.sm }) {
              if (this.route !== 'energy') {
                this.RoutinesBar()
                if (this.phase.loading && !this.items.length) {
                  VSkeletonRows({ count: 4 })
                } else if (!this.phase.loading && !this.phase.loadError && !this.items.length) {
                  Caption({ label: '从一个值得记住的日子开始。' })
                }
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.items, (row: Obj) => {
                    Column({ space: VSpace.md }) {
                      Divider().color($r('app.color.line'))
                      this.DayCard(row, this.heroIds.includes(str(row, 'id')))
                    }.width(this.paneWidth >= 560 ? '50%' : '100%')
                      .padding({ left: this.paneWidth >= 560 ? VSpace.sm : 0, right: this.paneWidth >= 560 ? VSpace.sm : 0,
                        bottom: VSpace.sm })
                  }, (row: Obj) => str(row, 'id') + ':' + String(flag(row, 'pinned')) + ':' +
                    String(this.heroIds.includes(str(row, 'id'))) + ':' + str(row, 'updatedAt') + ':' +
                    str(row, 'name') + ':' + String(this.entityId === str(row, 'id')))
                }.width('100%')
              }
              this.EnergyPane()
            }.padding({ left: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg, right: this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg,
                top: VSpace.sm, bottom: VSpace.xxl }).alignItems(HorizontalAlign.Start)
              .width('100%').constraintSize({ maxWidth: this.route === 'energy' ? 680 : 1040 })
          }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
        }
      }.layoutWeight(1).width('100%').pullToRefresh(!this.sheetOpen && !this.phase.saving)
        .onRefreshing(() => this.load())
    }.width('100%').height('100%')
      .bindSheet($$this.sheetOpen, this.SheetContent(), {
        detents: [SheetSize.MEDIUM, SheetSize.LARGE],
        dragBar: true,
        showClose: false,
        backgroundColor: $r('app.color.elevated'),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
        onWillDismiss: (action: DismissSheetAction) => {
          if (this.phase.saving || this.uploadingCover) return
          if (this.isEditorDirty()) {
            allowLeave(this.getUIContext(), true, false).then((ok: boolean) => {
              if (ok && !this.phase.isDisposed()) {
                this.closeSheet(true)
                action.dismiss()
              }
            })
            return
          }
          this.closeSheet(true)
          action.dismiss()
        },
        onDisappear: () => {
          this.closeSheet(false)
        }
      })
  }
}
