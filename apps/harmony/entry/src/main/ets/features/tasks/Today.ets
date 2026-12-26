import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { abilityAccessCtrl } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { LengthMetrics } from '@kit.ArkUI'
import { preferences } from '@kit.ArkData'
import { http } from '@kit.NetworkKit'
import { api } from '../../core/Api'
import { device } from '../../core/Device'
import { AiNotice } from '../AiNotice'
import { proposalBody, proposalNotice } from '../personal/Models'
import { Obj, obj, rows, flag, num, str } from '../../core/Json'
import {
  AgendaDay, AgendaSlot, calendarBrief, canUndoThread, condition, DailyPlan, dayPlan, habitInstance, moduleRows, nearestHoliday,
  PLAN_LABELS, PlanItem, rotatingPicks, targetFor, upcomingAgenda
} from './Briefing'
import { EnergyPad, ThreadCard } from './TodayCards'
import { listPath, localStamp, parseReady, todayIn, WEEK } from './Model'

// Public weather requests use an isolated transport with no Vital authorization header.
async function weatherData(url: string): Promise<Obj> {
  const client = http.createHttp()
  try {
    const response = await client.request(url, {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
      connectTimeout: 9000, readTimeout: 10000
    })
    if (response.responseCode !== 200) throw new Error('无法获取天气')
    return JSON.parse(response.result as string) as Obj
  } catch {
    throw new Error('天气服务暂不可用')
  } finally {
    client.destroy()
  }
}

@Component
export struct Today {
  @Prop @Watch('updatePlan') dashboard: Obj
  @Prop paneWidth: number
  @Prop @Watch('load') revision: number
  @Prop zone: string
  go: (route: string, id: string) => void = () => {}
  check: (task: Obj) => Promise<boolean> = () => Promise.resolve(false)
  energyChange: (dirty: boolean, saving: boolean) => void = () => {}
  @State private habits: Obj[] = []
  @State private proposals: Obj[] = []
  @State private openedProposal: string = ''
  @State private upcoming: AgendaDay[] = []
  @State private plan: DailyPlan = new DailyPlan()
  @State private pickOffset: number = 0
  @State private expandedDay: string = ''
  @State private reopen: Obj = {}
  @State private executions: Obj[] = []
  @State private busy: boolean = false
  @State private error: string = ''
  @State private expanded: boolean = false
  @State private place: string = ''
  @State private weather: string = ''
  @State private locating: boolean = false
  @State private editing: boolean = false
  private sample: Obj | null = null
  private lastContext: string = ''
  private publishing: boolean = false
  private publishPending: boolean = false
  private store?: preferences.Preferences
  private owner: string = ''
  private seq: number = 0
  private closed: boolean = false

  aboutToAppear(): void {
    this.closed = false
    this.owner = str(api.user, 'id')
    this.updatePlan()
    this.load()
    const context = this.getUIContext().getHostContext()
    if (context) {
      try {
        this.store = preferences.getPreferencesSync(context, { name: 'vital_weather' })
        this.place = this.store.getSync('city.' + this.owner, '') as string
        this.expanded = this.store.getSync('open.' + this.owner, false) as boolean
      } catch {
        this.store = undefined
      }
    }
    if (this.place) this.forecast()
  }

  aboutToDisappear(): void {
    this.closed = true
    this.seq++
  }

  private persist(key: string, value: string | boolean): void {
    try {
      this.store?.putSync(key + '.' + this.owner, value)
      this.store?.flush().catch(() => {})
    } catch {
      this.store = undefined
    }
  }

  private calendarAllowed(): boolean {
    if (!device.enabled('calendar')) return false
    try {
      const context = this.getUIContext().getHostContext()
      return Boolean(context && abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        context.applicationInfo.accessTokenId, 'ohos.permission.READ_WHOLE_CALENDAR') === 0)
    } catch {
      return false
    }
  }

  private async publishContext(): Promise<void> {
    this.publishPending = true
    if (this.publishing || !this.owner) return
    this.publishing = true
    try {
      // Serialize weather and calendar changes so an older response cannot
      // replace a more recent one. Recheck consent before every request.
      while (this.publishPending && !this.closed && this.owner === str(api.user, 'id')) {
        this.publishPending = false
        const today = todayIn(this.zone)
        const meetings = calendarBrief(rows(this.dashboard, 'tasks'), today,
          (iso: string) => localStamp(iso, this.zone), this.calendarAllowed())
        if (!meetings && !this.sample && !this.lastContext) return
        const input: Obj = { weather: this.sample, meetings: meetings }
        const key = today + JSON.stringify(input)
        if (key === this.lastContext) continue
        try {
          await api.put('/today/layout-context', input)
          this.lastContext = key
        } catch {
          // The next dashboard refresh retries without blocking the local briefing.
        }
      }
    } finally {
      this.publishing = false
    }
  }

  private async forecast(here: boolean = false): Promise<void> {
    const city = this.place.trim()
    if ((!here && !city) || this.locating) return
    this.locating = true
    try {
      let place = '当前位置'
      let lat = 0
      let lon = 0
      if (here) {
        const context = this.getUIContext().getHostContext()
        if (!context) throw new Error('无法访问系统定位')
        const consent = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(
          context, ['ohos.permission.APPROXIMATELY_LOCATION'])
        if (consent.authResults[0] !== 0) throw new Error('未开启定位，请输入城市')
        const position = await geoLocationManager.getCurrentLocation({
          locatingPriority: geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED, locatingTimeoutMs: 15000
        })
        lat = Math.round(position.latitude * 10) / 10
        lon = Math.round(position.longitude * 10) / 10
      } else {
        const result = await weatherData('https://geocoding-api.open-meteo.com/v1/search?count=1&language=zh&format=json&name=' +
          encodeURIComponent(city))
        const matches = rows(result, 'results')
        if (!matches.length) throw new Error('找不到城市')
        lat = num(matches[0], 'latitude')
        lon = num(matches[0], 'longitude')
        place = str(matches[0], 'name', city)
      }
      if (this.closed || this.owner !== str(api.user, 'id')) return
      const data = await weatherData('https://api.open-meteo.com/v1/forecast?latitude=' + lat + '&longitude=' + lon +
        '&current=temperature_2m,weather_code&timezone=auto')
      if (this.closed || this.owner !== str(api.user, 'id')) return
      const current = obj(data, 'current')
      const temperature = Math.round(num(current, 'temperature_2m', NaN))
      const code = num(current, 'weather_code', NaN)
      if (!Number.isFinite(temperature) || !Number.isFinite(code)) throw new Error('天气暂不可用')
      const sky = condition(code)
      const clothing = sky === '雨' ? '出门带伞' : sky === '雪' ? '注意保暖防滑' :
        temperature >= 28 ? '轻装出行' : temperature <= 10 ? '记得穿外套' : '适合薄外套'
      this.weather = place + '  ' + sky + '  ' + temperature + '°C  ·  ' + clothing
      this.place = here ? '' : city
      this.persist('city', this.place)
      this.editing = false
      this.sample = { status: 'ready', place: place.slice(0, 80), condition: sky, temperatureC: temperature, clothing: clothing }
      this.publishContext()
    } catch {
      if (this.closed || this.owner !== str(api.user, 'id')) return
      this.weather = here ? '定位或天气暂不可用，请输入城市' : '天气暂不可用，点按重试'
      this.sample = { status: 'unavailable' }
      this.publishContext()
    } finally {
      this.locating = false
    }
  }

  private async load(): Promise<void> {
    const seq = ++this.seq
    this.publishContext()
    try {
      const results = await Promise.all([api.get('/habits'),
        api.get('/agent/actions?feedback=pending&days=7').catch((): Obj => ({})),
        api.get(listPath('smart:upcoming')).catch((): Obj => ({})),
        api.get('/agent/executions?days=1').catch((): Obj => ({}))])
      if (seq !== this.seq) return
      this.habits = rows(results[0]).filter((row: Obj) => flag(row, 'active'))
      this.proposals = rows(results[1]).slice(0, 3)
      this.upcoming = upcomingAgenda(rows(results[2]), todayIn(this.zone),
        (iso: string) => localStamp(iso, this.zone))
      this.executions = rows(results[3])
      this.error = ''
    } catch (err) {
      if (seq === this.seq) this.error = (err as Error).message
    }
  }

  private async act(path: string, input?: Obj): Promise<boolean> {
    if (this.busy) return false
    this.busy = true
    this.error = ''
    try {
      await api.post(path, input)
      return !this.closed
    } catch (err) {
      if (!this.closed) this.error = (err as Error).message
      return false
    } finally {
      this.busy = false
    }
  }

  private async tick(habit: Obj): Promise<void> {
    if (this.busy || num(habit, 'todayDone') >= targetFor(habit)) return
    const id = str(habit, 'id')
    const active = habitInstance(rows(this.dashboard, 'tasks'), id)
    this.busy = true
    this.error = ''
    try {
      if (active) {
        if (!await this.check(active)) return
      } else {
        await api.post('/habits/' + id + '/tick')
      }
      // Do not expose the same relay task to the next tap while it is still being replaced.
      if (!this.closed) await this.load()
    } catch (err) {
      if (!this.closed) this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private toggle(): void {
    this.expanded = !this.expanded
    this.persist('open', this.expanded)
  }

  private agentCount(state: string): number {
    return this.executions.filter((item: Obj) => str(item, 'status') === state).length
  }

  private feedback(item: Obj, state: string): void {
    this.act('/agent/actions/' + str(item, 'id') + '/feedback', { feedback: state })
  }

  @Builder
  pulse(data: () => Obj) {
    Row({ space: VSpace.sm }) {
      Text(Number(todayIn(this.zone).slice(5, 7)) + '月' + Number(todayIn(this.zone).slice(8)) + '日')
        .fontColor($r('app.color.ink')).fontSize(this.paneWidth < 340 ? VType.title : VType.hero).fontWeight(FontWeight.Bold)
      Text('周' + WEEK[new Date(todayIn(this.zone) + 'T00:00Z').getUTCDay()])
        .fontColor($r('app.color.muted')).fontSize(VType.label).layoutWeight(1)
      VAction({ mode: 'plain', label: str(data(), 'todayReportId') ?
        (this.paneWidth < 340 ? '已复盘' : '今日已复盘') : (this.paneWidth < 340 ? '写复盘' : '写今日复盘'), tap: () => {
        if (str(data(), 'todayReportId')) this.go('report', str(data(), 'todayReportId'))
        else this.go('reports', '')
      } })
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
      VAction({ mode: 'choice', label: '待处理 ' + num(data(), 'inboxPending'), tap: () => this.go('inbox', '') })
      if (num(data(), 'reportStreak') > 0) {
        VAction({ mode: 'choice', label: '连续复盘 ' + num(data(), 'reportStreak') + ' 天', tap: () => this.go('reports', '') })
      }
      VAction({ mode: 'choice', label: '精力记录', tap: () => this.go('energy', '') })
      if (str(obj(data(), 'upcomingDay'), 'name')) {
        VAction({ mode: 'choice', label: str(obj(data(), 'upcomingDay'), 'name') + ' · ' + num(obj(data(), 'upcomingDay'), 'daysUntil') + ' 天',
          tap: () => this.go('days', str(obj(data(), 'upcomingDay'), 'id')) })
      }
      if (this.agentCount('running') + this.agentCount('failed') > 0) {
        VAction({ mode: 'choice', label: '活动 ' + this.agentCount('running') + ' 运行 · ' + this.agentCount('failed') + ' 失败',
          tap: () => this.go('activity', '') })
      }
    }
  }

  @Builder
  weatherLine() {
    Text(this.locating ? '查询天气中…' : (this.weather || '＋ 设置天气城市')).fontColor($r('app.color.deep')).fontSize(VType.label)
      .constraintSize({ minHeight: VSize.hit }).onClick(() => this.editing = !this.editing)
    if (this.editing) {
      Row({ space: VSpace.xs }) {
        TextInput({ text: this.place, placeholder: '城市名' }).fontSize(VType.label).height(VSize.field).borderRadius(VRadius.field).maxLength(60)
          .layoutWeight(1).fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface'))
          .onChange((s: string) => this.place = s).onSubmit(() => this.forecast())
        VAction({ label: '查询', tap: () => this.forecast() })
      }
      VAction({ label: '查询当前位置', tap: () => this.forecast(true) })
      Text('天气由 Open-Meteo 提供。按城市查询会发送城市名，按位置查询仅发送取整到 0.1 度的经纬度。').fontSize(VType.caption).fontColor($r('app.color.muted'))
    }
  }

  private updatePlan(): void {
    this.publishContext()
    this.plan = dayPlan(rows(this.dashboard, 'tasks'), rows(obj(this.dashboard, 'now'), 'recommendations'),
      todayIn(this.zone), (iso: string) => localStamp(iso, this.zone))
  }

  private labels(pick: Obj): string {
    const meta: string[] = []
    const thread = rows(this.dashboard, 'outcomes').find((row: Obj) => row.id === pick.outcomeId)
    if (thread) meta.push(str(thread, 'name'))
    meta.push(pick.estimateMinutes === null || pick.estimateMinutes === undefined ?
      '未估时' : num(pick, 'estimateMinutes') + ' 分钟')
    const due = localStamp(str(pick, 'dueAt'), this.zone)
    if (due) meta.push(due.slice(0, 10) === todayIn(this.zone) ?
      '今天' + (due.endsWith('T00:00') ? '' : ' ' + due.slice(11)) : due.slice(5, 10))
    return meta.join(' · ')
  }

  @Builder
  recommendation(pick: Obj) {
    Column({ space: 6 }) {
      Text(str(pick, 'title')).fontSize(VType.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.labels(pick)).fontSize(VType.control).lineHeight('19fp').fontColor($r('app.color.muted'))
    }.width('100%').alignItems(HorizontalAlign.Start).padding(12).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.surface')).onClick(() => this.go('task', str(pick, 'taskId')))
  }

  @Builder
  focus() {
    if (this.plan.picks.length) {
      Row() {
        Text('建议先做').fontWeight(FontWeight.Medium).fontSize(VType.body).fontColor($r('app.color.deep')).layoutWeight(1)
        if (this.plan.picks.length > 1) {
          VAction({ mode: 'plain', label: '换一换',
            tap: () => this.pickOffset = (this.pickOffset + 1) % this.plan.picks.length })
        }
      }.width('100%')
      if (this.paneWidth >= 440) {
        Row({ space: VSpace.sm }) {
          ForEach(rotatingPicks(this.plan.picks, this.pickOffset), (pick: Obj) => {
            Column() {
              this.recommendation(pick)
            }.layoutWeight(1)
          })
        }.width('100%').alignItems(VerticalAlign.Top)
      } else {
        ForEach(rotatingPicks(this.plan.picks, this.pickOffset), (pick: Obj) => {
          this.recommendation(pick)
        })
      }
    }
  }

  @Builder
  future() {
    Text('未来七天').fontSize(VType.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
    if (!this.upcoming.length) {
      Text('暂时没有安排').fontSize(VType.label).fontColor($r('app.color.muted'))
    }
    ForEach(this.upcoming, (entry: AgendaDay) => {
      Column({ space: 2 }) {
        Row() {
          Text(entry.day.slice(5) + '  周' + WEEK[new Date(entry.day + 'T00:00Z').getUTCDay()])
            .fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep')).layoutWeight(1)
          if (entry.slots.length > 4) {
            VAction({ mode: 'plain', label: this.expandedDay === entry.day ? '收起' : '另有 ' + (entry.slots.length - 4) + ' 项',
              tap: () => this.expandedDay = this.expandedDay === entry.day ? '' : entry.day })
          }
        }.width('100%')
        ForEach(entry.slots.slice(0, this.expandedDay === entry.day ? entry.slots.length : 4), (slot: AgendaSlot) => {
          Row({ space: VSpace.sm }) {
            Text(slot.clock || '全天').fontSize(VType.control).fontColor($r('app.color.muted'))
            Text(slot.title + (slot.count > 1 ? ' × ' + slot.count : '')).fontSize(VType.body)
              .fontColor($r('app.color.ink')).layoutWeight(1)
          }.width('100%').constraintSize({ minHeight: VSize.hit }).onClick(() => this.go('task', slot.id))
        })
      }.alignItems(HorizontalAlign.Start).width('100%').padding(10).borderRadius(VRadius.field)
        .backgroundColor($r('app.color.surface'))
    })
  }

  // A label and its count move to the next line together on small windows.
  @Builder
  priorityTotals(emphasize: boolean) {
    if (this.plan.priorityTotals.length) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.md), cross: LengthMetrics.vp(0) } }) {
        ForEach(this.plan.priorityTotals, (total: string) => {
          Text(total).fontSize(VType.label).lineHeight('21fp')
            .fontColor(emphasize ? $r('app.color.deep') : $r('app.color.ink'))
        }, (total: string) => total)
      }.width('100%')
    }
  }

  @Builder
  moduleItem(module: Obj) {
    if (str(module, 'id') === 'note') {
      AiNotice({ label: 'AI 生成速览，请核对内容' })
      Text(str(module, 'text')).fontSize(VType.body).lineHeight('22fp').fontColor($r('app.color.ink'))
    } else if (str(module, 'id') === 'lead') {
      this.priorityTotals(true)
      ForEach(this.plan.entries, (entry: PlanItem) => {
        Row({ space: VSpace.sm }) {
          Text(PLAN_LABELS[entry.rank]).fontSize(VType.control)
            .fontColor(entry.rank < 2 ? $r('app.color.danger') : $r('app.color.deep'))
          Text(str(entry.task, 'title')).fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
          if (entry.when) {
            Text(entry.when).fontSize(VType.control).fontColor($r('app.color.muted'))
          }
        }.width('100%').constraintSize({ minHeight: VSize.hit }).onClick(() => this.go('task', str(entry.task, 'id')))
      })
      if (!this.plan.titles.length) {
        Text('今天的待办已清空').fontSize(VType.label).fontColor($r('app.color.muted'))
      } else if (this.plan.titles.length > this.plan.entries.length) {
        Text((this.plan.entries.length ? '另有 ' : '共有 ') + (this.plan.titles.length - this.plan.entries.length) + ' 项待办')
          .fontSize(VType.label).fontColor($r('app.color.muted'))
      }
    } else if (str(module, 'id') === 'weather') {
      this.weatherLine()
    } else if (str(module, 'id') === 'upcoming') {
      this.future()
    } else if (str(module, 'id') === 'holiday') {
      Text(nearestHoliday(todayIn(this.zone))).fontColor($r('app.color.deep')).fontSize(VType.label)
        .constraintSize({ minHeight: VSize.hit }).onClick(() => this.go('days', ''))
    } else if (str(module, 'id') === 'focus') {
      this.focus()
    }
  }

  @Builder
  brief(now: () => Obj) {
    Column({ space: VSpace.xs }) {
      Row() {
        Text(flag(now(), 'quiet') ? '安静时段' :
          (this.paneWidth < 340 ? '可用 ' : '当前可用 ') + num(now(), 'continuousMinutes') + ' 分钟')
          .fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep')).layoutWeight(1)
        Text(this.expanded ? '收起' : this.paneWidth < 340 ? '展开' : '展开速览')
          .fontSize(VType.control).fontColor($r('app.color.deep'))
        SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(VType.caption).fontColor([$r('app.color.deep')]).margin({ left: VSpace.xs })
      }.width('100%').constraintSize({ minHeight: VSize.hit }).onClick(() => this.toggle())
      if (this.expanded) {
        if (str(now(), 'reason') && !flag(now(), 'quiet')) {
          Text(str(now(), 'reason')).fontSize(VType.label).lineHeight('20fp').fontColor($r('app.color.deep'))
        }
        ForEach(moduleRows(rows(obj(this.dashboard, 'layout'), 'modules'), this.plan.titles,
          this.paneWidth >= 430 && !this.editing), (pair: Obj[]) => {
          Row({ space: VSpace.sm }) {
            ForEach(pair, (part: Obj) => {
              Column({ space: 4 }) {
                this.moduleItem(part)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            })
          }.width('100%').alignItems(VerticalAlign.Top)
        })
      } else {
        if (this.weather) {
          Text(this.weather).fontSize(VType.label).fontColor($r('app.color.deep'))
        }
        this.priorityTotals(false)
        Text(nearestHoliday(todayIn(this.zone))).fontSize(VType.control).lineHeight('18fp').fontColor($r('app.color.muted'))
        if (this.plan.picks.length) {
          Text('建议先做  ·  ' + str(this.plan.picks[0], 'title')).fontSize(VType.body).fontWeight(FontWeight.Medium)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.deep'))
            .constraintSize({ minHeight: VSize.hit }).onClick(() => this.go('task', str(this.plan.picks[0], 'taskId')))
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: VSpace.xs, bottom: VSpace.md,
      left: VSpace.md, right: VSpace.md }).borderRadius(VRadius.panel).backgroundColor($r('app.color.selected'))
  }

  @Builder
  habitItem(habit: Obj) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: VSpace.sm }) {
        SymbolGlyph(num(habit, 'todayDone') >= targetFor(habit) ?
          $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(VType.section).fontColor([$r('app.color.accent')])
        Text(str(habit, 'name')).fontSize(VType.label).fontColor($r('app.color.ink')).flexShrink(1)
        Text(Math.min(num(habit, 'todayDone'), targetFor(habit)) + '/' + targetFor(habit))
          .fontSize(VType.caption).fontColor($r('app.color.deep'))
      }.padding({ left: VSpace.md, right: VSpace.md, top: VSpace.sm, bottom: VSpace.sm })
        .borderRadius(VRadius.control).backgroundColor($r('app.color.surface'))
    }.padding(0).constraintSize({ minHeight: VSize.hit, maxWidth: '100%' }).backgroundColor(Color.Transparent)
      .onClick(() => this.tick(habit))
  }

  private compactHabit(): boolean {
    return this.habits.length === 1 && this.paneWidth >= 310 && str(this.habits[0], 'name').length <= 6
  }

  @Builder
  habitLane() {
    Row() {
      Text('习惯').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
      if (this.compactHabit()) {
        this.habitItem(this.habits[0])
      }
      VAction({ mode: 'plain', label: '管理', tap: () => this.go('habits', '') })
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(0) } }) {
      ForEach(this.compactHabit() ? [] : this.habits, (habit: Obj) => {
        this.habitItem(habit)
      })
      if (!this.habits.length && !this.error) {
        VAction({ label: '＋ 喝水', tap: () => this.act('/habits', { name: '喝水', kind: 'count',
          targetCount: 8, windowStart: '08:00', windowEnd: '22:00' }) })
        VAction({ label: '＋ 运动', tap: () => this.act('/habits', { name: '运动', kind: 'daily' }) })
        VAction({ label: '＋ 阅读', tap: () => this.act('/habits', { name: '阅读', kind: 'daily' }) })
      }
    }
  }

  private async threadAction(thread: Obj, command: string): Promise<void> {
    if (this.busy) return
    const id = str(thread, 'id')
    if (command === 'open') {
      this.go('thread', id)
      return
    }
    if (command === 'undo' && !canUndoThread(thread)) {
      this.error = '撤销时间已过，线程仍保留'
      return
    }
    if (!['close', 'reopen', 'undo', 'refresh'].includes(command)) return
    if (await this.act('/outcomes/' + id + '/' + command)) {
      if (command === 'close') this.reopen = thread
      else if (str(this.reopen, 'id') === id) this.reopen = {}
    }
  }

  @Builder
  threads() {
    Row() {
      Text('线程').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
      VAction({ mode: 'plain', label: '新建线程', tap: () => this.go('threads', 'new') })
      VAction({ mode: 'plain', label: '全部', tap: () => this.go('threads', '') })
    }.width('100%')
    if (str(this.reopen, 'id')) {
      Row({ space: VSpace.sm }) {
        Text('已关闭「' + str(this.reopen, 'name') + '」').layoutWeight(1).fontSize(VType.label).fontColor($r('app.color.muted'))
        VAction({ label: '重开', tap: () => this.threadAction(this.reopen, 'reopen') })
      }.width('100%').enabled(!this.busy)
    }
    if (rows(this.dashboard, 'outcomes').length) {
      Scroll() {
        Row({ space: VSpace.sm }) {
          ForEach(rows(this.dashboard, 'outcomes'), (thread: Obj) => {
            ThreadCard({ thread: thread, cardWidth: rows(this.dashboard, 'outcomes').length === 1 ?
              this.paneWidth - VSpace.lg * 2 : Math.max(208, Math.min(296, this.paneWidth - 74)),
              act: (item: Obj, command: string) => this.threadAction(item, command) })
          })
        }.alignItems(VerticalAlign.Top)
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .edgeEffect(VScroll.edge, VScroll.nested)
    }
  }

  build() {
    Column({ space: VSpace.xs }) {
      this.pulse(() => obj(this.dashboard, 'pulse'))
      this.brief(() => obj(this.dashboard, 'now'))
      if (!parseReady(api.user, 'agent.headline')) {
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(VType.body).fontColor([$r('app.color.deep')])
          Text('设置模型，开启智能建议').fontSize(VType.control).fontColor($r('app.color.muted')).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(VType.caption).fontColor([$r('app.color.subtle')])
        }.width('100%').constraintSize({ minHeight: VSize.hit }).onClick(() => this.go('settings', 'llm'))
      }
      if (this.error) {
        Text(this.error + ' · 点按重试').fontSize(VType.label).fontColor($r('app.color.danger')).onClick(() => this.load())
      }
      EnergyPad({ revision: this.revision, zone: this.zone, changed: this.energyChange })
      Divider().color($r('app.color.line')).strokeWidth(0.5)
      this.habitLane()
      Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ top: VSpace.xs })
      this.threads()
      if (this.proposals.length) {
        Row() {
          Text('智能建议').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
          VAction({ mode: 'plain', label: '全部活动', tap: () => this.go('activity', '') })
        }.width('100%')
      }
      ForEach(this.proposals, (proposal: Obj) => {
        Column({ space: VSpace.sm }) {
          Text(str(proposal, 'targetName', '智能建议')).fontSize(VType.body).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          if (proposalNotice(proposal)) {
            AiNotice({ label: proposalNotice(proposal) })
          }
          Text(proposalBody(proposal)).fontSize(VType.body).lineHeight('23fp').fontColor($r('app.color.ink'))
            .maxLines(this.openedProposal === str(proposal, 'id') ? 5000 : 4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (proposalBody(proposal).length > 52 || proposalBody(proposal).split('\n').length > 3) {
            VAction({ mode: 'plain', label: this.openedProposal === str(proposal, 'id') ? '收起' : '查看完整建议',
              tap: () => {
                this.openedProposal = this.openedProposal === str(proposal, 'id') ? '' : str(proposal, 'id')
              } })
          }
          Row({ space: VSpace.sm }) {
            VAction({ mode: 'plain', label: '采纳', tap: () => this.feedback(proposal, 'accepted') })
            VAction({ label: '忽略', tap: () => this.feedback(proposal, 'dismissed') })
          }.enabled(!this.busy)
        }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(VRadius.panel).backgroundColor($r('app.color.surface'))
      })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
