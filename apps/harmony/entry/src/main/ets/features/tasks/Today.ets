import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize, VShadow } from '../../design/Tokens'
import { VAction, VIconButton, VSectionHeader } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { abilityAccessCtrl } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { LengthMetrics } from '@kit.ArkUI'
import { preferences } from '@kit.ArkData'
import { http } from '@kit.NetworkKit'
import { api } from '../../core/Api'
import { CoalescedRunner, createCoalescedRunner } from '../../core/Coalesce'
import { device } from '../../core/Device'
import { readerSpeech } from '../../core/ReaderSpeech'
import { AiNotice } from '../AiNotice'
import { proposalBody, proposalNotice } from '../personal/Models'
import { Obj, obj, rows, flag, num, str } from '../../core/Json'
import {
  AgendaDay, AgendaSlot, calendarBrief, canUndoThread, condition, DailyPlan, dayPlan, habitInstance, moduleRows, nearestHoliday,
  PLAN_LABELS, PlanItem, rotatingPicks, targetFor, upcomingAgenda
} from './Briefing'
import { EnergyPad, ThreadCard } from './TodayCards'
import { listPath, localStamp, parseReady, sortThreads, todayIn, upcomingDayLabel, WEEK } from './Model'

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
  @Prop @Watch('onForegroundChange') paneActive: boolean = true
  @Prop @Watch('updatePlan') dashboard: Obj
  @Prop paneWidth: number
  @Prop @Watch('load') revision: number
  @Prop zone: string
  @StorageProp('vital_foreground') @Watch('onForegroundChange') appForeground: boolean = true
  go: (route: string, id: string) => void = () => {}
  check: (task: Obj) => Promise<boolean> = () => Promise.resolve(false)
  energyChange: (dirty: boolean, saving: boolean) => void = () => {}
  @BuilderParam tasksSlot: () => void = this.emptySlot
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
  @State private pendingHabitIds: string[] = []
  @State private error: string = ''
  @State private expanded: boolean = false
  @State private loaded: boolean = false
  @State private place: string = ''
  @State private weather: string = ''
  @State private weatherStatus: string = 'idle'
  @State private locating: boolean = false
  @State private editing: boolean = false
  @State private calendarEnabled: boolean = false
  @State private calendarBannerDismissed: boolean = false
  @State private enablingCalendar: boolean = false
  @State private newThreadOpen: boolean = false
  @State private newThreadName: string = ''
  @State private newThreadError: string = ''
  @State private creatingThread: boolean = false
  @State private localThreads: Obj[] = []
  @State private speaking: boolean = false
  private sample: Obj | null = null
  private lastContext: string = ''
  private publishing: boolean = false
  private publishPending: boolean = false
  private autoWeatherTried: boolean = false
  private loadRunner: CoalescedRunner = createCoalescedRunner()
  private store?: preferences.Preferences
  private owner: string = ''
  private seq: number = 0
  private closed: boolean = false
  private execTimer: number = -1
  private pollingExec: boolean = false
  private visible: boolean = true

  @Builder
  emptySlot() {}

  aboutToAppear(): void {
    this.closed = false
    this.visible = true
    this.owner = str(api.user, 'id')
    this.calendarEnabled = device.enabled('calendar')
    this.updatePlan()
    this.load()
    this.startExecPoll()
    let savedLat = ''
    let savedLon = ''
    const context = this.getUIContext().getHostContext()
    if (context) {
      try {
        this.store = preferences.getPreferencesSync(context, { name: 'vital_weather' })
        this.place = this.store.getSync('city.' + this.owner, '') as string
        this.expanded = this.store.getSync('open.' + this.owner, false) as boolean
        savedLat = this.store.getSync('weather.lat.' + this.owner, '') as string
        savedLon = this.store.getSync('weather.lon.' + this.owner, '') as string
        this.autoWeatherTried = this.store.getSync('weather.autoTried.' + this.owner, false) as boolean
        this.calendarBannerDismissed = this.store.getSync('calendar.bannerDismissed.' + this.owner, false) as boolean
      } catch {
        this.store = undefined
      }
    }
    if (this.place) {
      this.forecast()
    } else if (savedLat && savedLon) {
      const lat = Number(savedLat)
      const lon = Number(savedLon)
      if (Number.isFinite(lat) && Number.isFinite(lon)) this.forecast(false, lat, lon)
    } else if (!this.autoWeatherTried) {
      this.tryAutoWeather()
    }
  }

  aboutToDisappear(): void {
    this.closed = true
    this.visible = false
    this.stopExecPoll()
    this.seq++
  }

  private onForegroundChange(): void {
    if (this.closed) return
    if (this.speaking && !readerSpeech.isPlaying(this.briefSpeechId())) {
      this.speaking = false
    }
    if (this.paneActive && this.appForeground && this.visible) {
      this.startExecPoll()
      this.pollExecutions()
    } else {
      this.stopExecPoll()
    }
  }

  private startExecPoll(): void {
    if (!this.paneActive || this.closed || !this.visible || !this.appForeground || this.execTimer >= 0) return
    this.execTimer = setTimeout(() => {
      this.execTimer = -1
      this.pollExecutions().finally(() => this.startExecPoll())
    }, this.executions.some((item: Obj) => ['running', 'queued', 'pending'].includes(str(item, 'status'))) ? 15000 : 60000)
  }

  private stopExecPoll(): void {
    if (this.execTimer >= 0) {
      clearTimeout(this.execTimer)
      this.execTimer = -1
    }
  }

  private executionsEqual(a: Obj[], b: Obj[]): boolean {
    if (a.length !== b.length) return false
    for (let i = 0; i < a.length; i++) {
      if (str(a[i], 'id') !== str(b[i], 'id') ||
        str(a[i], 'status') !== str(b[i], 'status') ||
        str(a[i], 'updatedAt') !== str(b[i], 'updatedAt')) return false
    }
    return true
  }

  private async pollExecutions(): Promise<void> {
    if (!this.paneActive || this.closed || !this.visible || !this.appForeground || this.pollingExec || this.owner !== str(api.user, 'id')) return
    this.pollingExec = true
    try {
      const res = await api.getShared('/agent/executions?days=1')
      if (this.closed || this.owner !== str(api.user, 'id')) return
      const next = rows(res)
      if (!this.executionsEqual(this.executions, next)) {
        this.executions = next
      }
    } catch {
      // Background status poll stays silent on transient errors.
    } finally {
      this.pollingExec = false
    }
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

  private tryAutoWeather(): void {
    if (this.autoWeatherTried || this.place || this.locating || this.closed) return
    this.autoWeatherTried = true
    this.persist('weather.autoTried', true)
    this.forecast(true)
  }

  private showCalendarBanner(): boolean {
    return device.calendarAvailable() && !this.calendarEnabled && !this.calendarBannerDismissed
  }

  private dismissCalendarBanner(): void {
    this.calendarBannerDismissed = true
    this.persist('calendar.bannerDismissed', true)
  }

  private async enableCalendarSync(): Promise<void> {
    if (this.enablingCalendar || this.closed) return
    this.enablingCalendar = true
    try {
      await device.useCalendar(true)
      if (this.closed) return
      this.calendarEnabled = device.enabled('calendar')
      if (this.calendarEnabled) vToast.success('已开启手机日历同步')
    } catch (err) {
      if (!this.closed) {
        vToast.error((err as Error).message, '', '去设置', () => this.go('settings', 'calendar'))
      }
    } finally {
      this.enablingCalendar = false
    }
  }

  private async forecast(here: boolean = false, savedLat?: number, savedLon?: number): Promise<void> {
    const hasCoords = savedLat !== undefined && savedLon !== undefined
    const city = this.place.trim()
    if ((!here && !hasCoords && !city) || this.locating) return
    this.locating = true
    this.weatherStatus = 'loading'
    try {
      let place = '当前位置'
      let lat = 0
      let lon = 0
      if (savedLat !== undefined && savedLon !== undefined) {
        lat = savedLat
        lon = savedLon
      } else if (here) {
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
      this.weatherStatus = 'ready'
      if (here || hasCoords) {
        this.place = ''
        this.persist('city', '')
        this.persist('weather.lat', String(lat))
        this.persist('weather.lon', String(lon))
      } else {
        this.place = city
        this.persist('city', this.place)
        this.persist('weather.lat', '')
        this.persist('weather.lon', '')
      }
      this.editing = false
      this.sample = { status: 'ready', place: place.slice(0, 80), condition: sky, temperatureC: temperature, clothing: clothing }
      this.publishContext()
    } catch {
      if (this.closed || this.owner !== str(api.user, 'id')) return
      this.weather = here ? '定位或天气暂不可用，请输入城市' : '天气暂不可用，点按重试'
      this.weatherStatus = 'unavailable'
      this.sample = { status: 'unavailable' }
      this.publishContext()
    } finally {
      this.locating = false
    }
  }

  private load(): Promise<void> {
    return this.loadRunner(() => this.doLoad())
  }

  private async doLoad(): Promise<void> {
    if (this.closed || !this.paneActive) return
    const seq = ++this.seq
    this.calendarEnabled = device.enabled('calendar')
    this.publishContext()
    try {
      const results = await Promise.all([api.getShared('/habits'),
        api.get('/agent/actions?feedback=pending&days=7').catch((): Obj => ({})),
        api.get(listPath('smart:upcoming')).catch((): Obj => ({})),
        api.getShared('/agent/executions?days=1').catch((): Obj => ({}))])
      if (this.closed || seq !== this.seq) return
      this.habits = rows(results[0]).filter((row: Obj) => flag(row, 'active'))
      this.proposals = rows(results[1]).slice(0, 3)
      this.upcoming = upcomingAgenda(rows(results[2]), todayIn(this.zone),
        (iso: string) => localStamp(iso, this.zone))
      this.executions = rows(results[3])
      this.stopExecPoll()
      this.startExecPoll()
      this.error = ''
    } catch (err) {
      if (!this.closed && seq === this.seq) this.error = (err as Error).message
    } finally {
      if (!this.closed && seq === this.seq) this.loaded = true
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

  private adjustHabitCount(id: string, delta: number): void {
    this.habits = this.habits.map((row: Obj) => {
      if (str(row, 'id') !== id) return row
      const copy: Obj = {}
      for (const key of Object.keys(row)) copy[key] = row[key]
      copy.todayDone = Math.max(0, num(row, 'todayDone') + delta)
      return copy
    })
  }

  private isHabitPending(id: string): boolean {
    return this.pendingHabitIds.includes(id)
  }

  private async tick(habit: Obj): Promise<void> {
    const id = str(habit, 'id')
    if (!id || this.isHabitPending(id) || num(habit, 'todayDone') >= targetFor(habit)) return
    const active = habitInstance(rows(this.dashboard, 'tasks'), id)
    this.pendingHabitIds = this.pendingHabitIds.concat([id])
    this.error = ''
    this.adjustHabitCount(id, 1)
    try {
      if (active) {
        if (!await this.check(active)) {
          if (!this.closed) this.adjustHabitCount(id, -1)
          return
        }
      } else {
        await api.post('/habits/' + id + '/tick')
      }
    } catch (err) {
      if (!this.closed) {
        this.adjustHabitCount(id, -1)
        this.error = (err as Error).message
      }
    } finally {
      this.pendingHabitIds = this.pendingHabitIds.filter((item: string) => item !== id)
    }
  }

  private toggle(): void {
    this.expanded = !this.expanded
    this.persist('open', this.expanded)
    if (this.expanded && !this.place && this.weatherStatus === 'idle' && !this.autoWeatherTried) {
      this.tryAutoWeather()
    }
  }

  private briefSpeechId(): string {
    return 'vital-today-' + todayIn(this.zone)
  }

  private buildBriefScript(): string {
    const today = todayIn(this.zone)
    const parts: string[] = []
    const month = Number(today.slice(5, 7))
    const day = Number(today.slice(8))
    const weekday = WEEK[new Date(today + 'T00:00Z').getUTCDay()]
    parts.push('今天是 ' + month + ' 月 ' + day + ' 日，星期' + weekday + '。')

    if (this.weatherStatus === 'ready' && this.weather) {
      parts.push('天气方面，' + this.weather.replace(/\s*·\s*/g, '，').replace(/\s+/g, ' ') + '。')
    }

    const now = obj(this.dashboard, 'now')
    if (flag(now, 'quiet')) {
      parts.push('当前处于安静时段。')
    } else if (num(now, 'continuousMinutes') > 0) {
      parts.push('当前约有 ' + num(now, 'continuousMinutes') + ' 分钟连续可用时间。')
    }

    const overdueCount = this.plan.counts[0]
    if (overdueCount > 0) {
      parts.push('目前有 ' + overdueCount + ' 项逾期任务需要优先处理。')
    }

    if (this.plan.picks.length > 0) {
      const topPick = str(this.plan.picks[0], 'title')
      if (topPick) {
        parts.push('优先建议从「' + topPick + '」开始。')
      }
    }

    const cal = calendarBrief(rows(this.dashboard, 'tasks'), today,
      (iso: string) => localStamp(iso, this.zone), true)
    const calEvents = cal ? rows(cal, 'events') : []
    if (calEvents.length > 0) {
      const agendaParts: string[] = []
      for (const item of calEvents.slice(0, 3)) {
        const title = str(item, 'title')
        if (!title) continue
        agendaParts.push(flag(item, 'allDay') ? '全天 ' + title : str(item, 'start') + ' ' + title)
      }
      if (agendaParts.length > 0) {
        parts.push('当日重点日程有：' + agendaParts.join('、') + '。')
      }
    }

    if (this.plan.entries.length > 0) {
      const highlights: string[] = []
      for (const entry of this.plan.entries.slice(0, 3)) {
        const title = str(entry.task, 'title')
        if (!title) continue
        highlights.push(entry.when ? entry.when + ' ' + title : title)
      }
      if (highlights.length > 0) {
        parts.push('今日重点待办包括：' + highlights.join('、') + '。')
      }
    } else if (this.taskTotal() === 0) {
      parts.push('今天的待办任务已经清空。')
    } else {
      parts.push('今天共有 ' + this.taskTotal() + ' 项待办任务。')
    }

    const pendingHabits = this.habits.filter((habit: Obj) => !this.habitDone(habit))
    if (pendingHabits.length > 0) {
      const names = pendingHabits.slice(0, 3)
        .map((habit: Obj) => str(habit, 'name'))
        .filter((name: string) => Boolean(name))
      parts.push('待完成习惯还有 ' + pendingHabits.length + ' 项' +
        (names.length > 0 ? '，包括' + names.join('、') : '') + '。')
    } else if (this.habits.length > 0) {
      parts.push('今天的习惯已全部完成。')
    }

    return parts.join('')
  }

  private async toggleBriefSpeech(): Promise<void> {
    const id = this.briefSpeechId()
    if (this.speaking || readerSpeech.isPlaying(id)) {
      await readerSpeech.stop()
      if (!this.closed) this.speaking = false
      return
    }
    const script = this.buildBriefScript()
    const ok = await readerSpeech.speak(this.getUIContext().getHostContext(), id, '今日速览', 'Vital', script)
    if (!this.closed) {
      this.speaking = ok
      if (!ok) vToast.error('语音播报暂不可用')
    }
  }

  private agentCount(state: string): number {
    return this.executions.filter((item: Obj) => str(item, 'status') === state).length
  }

  private feedback(item: Obj, state: string): void {
    this.act('/agent/actions/' + str(item, 'id') + '/feedback', { feedback: state })
  }

  private totalColor(total: string): Resource {
    if (total.startsWith('逾期') || total.startsWith('紧急')) return $r('app.color.danger')
    if (total.startsWith('高')) return $r('app.color.amber')
    if (total.startsWith('中')) return $r('app.color.blue')
    return $r('app.color.muted')
  }

  private totalBg(total: string): Resource {
    if (total.startsWith('逾期') || total.startsWith('紧急')) return $r('app.color.dangerSoft')
    if (total.startsWith('高')) return $r('app.color.amberSoft')
    if (total.startsWith('中')) return $r('app.color.blueSoft')
    return $r('app.color.field')
  }

  @Builder
  pulseChip(glyph: Resource, glyphColor: Resource, strong: string, label: string, accentTail: string, tap: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 5 }) {
        SymbolGlyph(glyph).fontSize(13).fontColor([glyphColor])
        if (strong) {
          Text(strong).fontSize(VType.caption).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        }
        Text(label).fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        if (accentTail) {
          Text(accentTail).fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
        }
      }.padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .constraintSize({ minHeight: 30 }).borderRadius(VRadius.pill)
        .backgroundColor($r('app.color.surface'))
        .border({ width: 0.75, color: $r('app.color.line') })
        .shadow(VShadow.subtle)
    }.padding(0).constraintSize({ minHeight: 36 }).backgroundColor(Color.Transparent)
      .accessibilityText((strong ? strong + ' ' : '') + label + (accentTail ? ' ' + accentTail : ''))
      .onClick(() => tap())
  }

  @Builder
  pulse(data: () => Obj) {
    if (this.paneWidth < 310) {
      Text(Number(todayIn(this.zone).slice(5, 7)) + '月' + Number(todayIn(this.zone).slice(8)) + '日 · 周' +
        WEEK[new Date(todayIn(this.zone) + 'T00:00Z').getUTCDay()])
        .fontColor($r('app.color.subtle')).fontSize(VType.caption)
    }
    Scroll() {
      Row({ space: VSpace.xs + 2 }) {
        this.pulseChip($r('sys.symbol.bookmark'), $r('app.color.muted'),
          String(num(data(), 'inboxPending')), '条待处理', '', () => this.go('inbox', ''))
        if (num(data(), 'reportStreak') > 0) {
          this.pulseChip($r('sys.symbol.flame'), $r('app.color.amber'),
            '', '复盘连续 ' + num(data(), 'reportStreak') + ' 天', '', () => this.go('reports', ''))
        } else {
          this.pulseChip($r('sys.symbol.flame'), $r('app.color.subtle'),
            '', '开始连续复盘', '', () => this.go('reports', ''))
        }
        if (str(data(), 'todayReportId')) {
          this.pulseChip($r('sys.symbol.checkmark_circle_fill'), $r('app.color.accent'),
            '', '今日复盘已写', '', () => this.go('report', str(data(), 'todayReportId')))
        } else {
          this.pulseChip($r('sys.symbol.square_and_pencil'), $r('app.color.deep'),
            '', '今日复盘', '去写', () => this.go('reports', ''))
        }
        if (str(obj(data(), 'upcomingDay'), 'name')) {
          this.pulseChip($r('sys.symbol.calendar'), $r('app.color.blue'),
            '', upcomingDayLabel(str(obj(data(), 'upcomingDay'), 'name'), num(obj(data(), 'upcomingDay'), 'daysUntil')),
            '', () => this.go('days', str(obj(data(), 'upcomingDay'), 'id')))
        }
        if (this.agentCount('running') + this.agentCount('failed') > 0) {
          this.pulseChip($r('sys.symbol.wand_and_stars'),
            this.agentCount('failed') > 0 ? $r('app.color.amber') : $r('app.color.accent'),
            '', '活动 ' + this.agentCount('running') + ' 运行 · ' + this.agentCount('failed') + ' 失败',
            '', () => this.go('activity', ''))
        }
        this.pulseChip($r('sys.symbol.bolt'), $r('app.color.deep'),
          '', '精力记录', '', () => this.go('energy', ''))
      }.padding({ top: 1, bottom: 2 })
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
      .edgeEffect(VScroll.edge, VScroll.nested)
  }

  @Builder
  weatherLine() {
    Row({ space: VSpace.xs }) {
      if (this.weatherStatus === 'loading' || this.locating) {
        LoadingProgress().width(14).height(14).color($r('app.color.accent'))
        Text('正在获取天气…').fontColor($r('app.color.muted')).fontSize(VType.label)
      } else if (this.weatherStatus === 'ready' && this.weather) {
        Text(this.weather).fontColor($r('app.color.deep')).fontSize(VType.label).layoutWeight(1)
      } else if (this.weatherStatus === 'unavailable') {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(14).fontColor([$r('app.color.amber')])
        Text(this.weather || '定位或天气暂不可用，点按设置城市').fontColor($r('app.color.muted')).fontSize(VType.label)
          .layoutWeight(1)
      } else {
        Text('＋ 设置天气城市').fontColor($r('app.color.deep')).fontSize(VType.label)
      }
    }.width('100%').constraintSize({ minHeight: VSize.hit }).alignItems(VerticalAlign.Center)
      .onClick(() => this.editing = !this.editing)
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

  private taskTotal(): number {
    return num(this.dashboard, 'taskTotal', this.plan.titles.length)
  }

  private updatePlan(): void {
    this.publishContext()
    if (this.localThreads.length) {
      const serverIds = new Set(rows(this.dashboard, 'outcomes').map((row: Obj) => str(row, 'id')))
      const remaining = this.localThreads.filter((row: Obj) => !serverIds.has(str(row, 'id')))
      if (remaining.length !== this.localThreads.length) this.localThreads = remaining
    }
    this.plan = dayPlan(rows(this.dashboard, 'tasks'), rows(obj(this.dashboard, 'now'), 'recommendations'),
      todayIn(this.zone), (iso: string) => localStamp(iso, this.zone))
  }

  private pickBaseMeta(pick: Obj): string {
    const meta: string[] = []
    const thread = rows(this.dashboard, 'outcomes').find((row: Obj) => row.id === pick.outcomeId)
    if (thread) meta.push(str(thread, 'name'))
    meta.push(pick.estimateMinutes === null || pick.estimateMinutes === undefined ?
      '未估时' : num(pick, 'estimateMinutes') + ' 分钟')
    return meta.join(' · ')
  }

  private pickDueText(pick: Obj): string {
    const due = localStamp(str(pick, 'dueAt'), this.zone)
    if (!due) return ''
    const today = todayIn(this.zone)
    const day = due.slice(0, 10)
    if (day < today) return '逾期 ' + due.slice(5, 10)
    if (day === today) return '今天' + (due.endsWith('T00:00') ? '' : ' ' + due.slice(11))
    return due.slice(5, 10)
  }

  private pickDueColor(pick: Obj): Resource {
    const due = localStamp(str(pick, 'dueAt'), this.zone)
    if (!due) return $r('app.color.subtle')
    const today = todayIn(this.zone)
    const day = due.slice(0, 10)
    if (day < today) return $r('app.color.danger')
    if (day === today) return $r('app.color.accent')
    return $r('app.color.subtle')
  }

  @Builder
  recommendation(pick: Obj) {
    Column({ space: 6 }) {
      Text(str(pick, 'title')).fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        .lineHeight('20fp').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text() {
        Span(this.pickBaseMeta(pick)).fontColor($r('app.color.subtle'))
        if (this.pickDueText(pick)) {
          Span(' · ').fontColor($r('app.color.subtle'))
          Span(this.pickDueText(pick)).fontColor(this.pickDueColor(pick)).fontWeight(FontWeight.Medium)
        }
      }.fontSize(VType.caption).lineHeight('17fp')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.field')).border({ width: 0.5, color: $r('app.color.line') })
      .onClick(() => this.go('task', str(pick, 'taskId')))
  }

  @Builder
  focus() {
    if (this.plan.picks.length) {
      Row() {
        Text('建议开始').fontWeight(FontWeight.Medium).fontSize(VType.control).fontColor($r('app.color.subtle')).layoutWeight(1)
        if (this.plan.picks.length > 1) {
          VAction({ mode: 'choice', active: true, label: '换一个',
            tap: () => this.pickOffset = (this.pickOffset + 1) % this.plan.picks.length })
        }
      }.width('100%')
      if (this.paneWidth >= 440) {
        Row({ space: VSpace.sm }) {
          ForEach(rotatingPicks(this.plan.picks, this.pickOffset), (pick: Obj) => {
            Column() {
              this.recommendation(pick)
            }.layoutWeight(1)
          }, (pick: Obj) => str(pick, 'taskId') + ':' + str(pick, 'title') + ':' + str(pick, 'dueAt'))
        }.width('100%').alignItems(VerticalAlign.Top)
      } else {
        Column({ space: VSpace.sm }) {
          ForEach(rotatingPicks(this.plan.picks, this.pickOffset), (pick: Obj) => {
            this.recommendation(pick)
          }, (pick: Obj) => str(pick, 'taskId') + ':' + str(pick, 'title') + ':' + str(pick, 'dueAt'))
        }.width('100%')
      }
    }
  }

  @Builder
  future() {
    Text('未来七天').fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.subtle'))
    if (!this.upcoming.length) {
      Text('暂时没有安排').fontSize(VType.label).fontColor($r('app.color.muted'))
    }
    ForEach(this.upcoming, (entry: AgendaDay) => {
      Column({ space: 2 }) {
        Row() {
          Text(entry.day.slice(5) + '  周' + WEEK[new Date(entry.day + 'T00:00Z').getUTCDay()])
            .fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep')).layoutWeight(1)
          if (entry.slots.length > 4) {
            VAction({ mode: 'plain', label: this.expandedDay === entry.day ? '收起' : '另有 ' + (entry.slots.length - 4) + ' 项',
              tap: () => this.expandedDay = this.expandedDay === entry.day ? '' : entry.day })
          }
        }.width('100%')
        ForEach(entry.slots.slice(0, this.expandedDay === entry.day ? entry.slots.length : 4), (slot: AgendaSlot) => {
          Row({ space: VSpace.sm }) {
            Text(slot.clock || '全天').fontSize(VType.caption).fontColor($r('app.color.subtle')).constraintSize({ minWidth: 38 })
            Text(slot.title + (slot.count > 1 ? ' × ' + slot.count : '')).fontSize(VType.label)
              .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%').constraintSize({ minHeight: VSize.denseHit }).onClick(() => this.go('task', slot.id))
        }, (slot: AgendaSlot) => slot.id + ':' + slot.clock + ':' + slot.count)
      }.alignItems(HorizontalAlign.Start).width('100%').padding(VSpace.sm).borderRadius(VRadius.field)
        .backgroundColor($r('app.color.surface')).border({ width: 0.5, color: $r('app.color.line') })
    }, (entry: AgendaDay) => entry.day + ':' + entry.slots.length + ':' + (this.expandedDay === entry.day ? '1' : '0'))
  }

  // A label and its count move to the next line together on small windows.
  @Builder
  priorityTotals(emphasize: boolean) {
    if (this.plan.priorityTotals.length) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(VSpace.xs) } }) {
        ForEach(this.plan.priorityTotals, (total: string) => {
          Text(total).fontSize(VType.caption).lineHeight('21fp').fontWeight(FontWeight.Medium)
            .fontColor(emphasize ? $r('app.color.deep') : this.totalColor(total))
            .backgroundColor(emphasize ? $r('app.color.accentSoft') : this.totalBg(total))
            .padding({ left: VSpace.sm, right: VSpace.sm, top: 1, bottom: 1 })
            .borderRadius(VRadius.pill)
        }, (total: string) => total)
      }.width('100%')
    }
  }

  @Builder
  moduleItem(module: Obj) {
    if (str(module, 'id') === 'note') {
      AiNotice({ label: 'AI 生成速览，请核对内容' })
      Text(str(module, 'text')).fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.ink'))
    } else if (str(module, 'id') === 'lead') {
      this.priorityTotals(false)
      ForEach(this.plan.entries, (entry: PlanItem) => {
        Row({ space: VSpace.sm }) {
          Text(PLAN_LABELS[entry.rank]).fontSize(VType.micro).fontWeight(FontWeight.Medium)
            .fontColor(entry.rank < 2 ? $r('app.color.danger') : $r('app.color.deep'))
            .constraintSize({ minWidth: 28 })
          Text(str(entry.task, 'title')).fontSize(VType.label).fontColor($r('app.color.ink')).layoutWeight(1)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (entry.when) {
            Text(entry.when).fontSize(VType.caption).fontColor($r('app.color.subtle'))
          }
        }.width('100%').constraintSize({ minHeight: VSize.denseHit }).onClick(() => this.go('task', str(entry.task, 'id')))
      }, (entry: PlanItem) => str(entry.task, 'id') + ':' + entry.rank + ':' + entry.when + ':' + str(entry.task, 'title'))
      if (!this.taskTotal()) {
        Text('今天的待办已清空').fontSize(VType.label).fontColor($r('app.color.muted'))
      } else if (this.taskTotal() > this.plan.entries.length) {
        Text((this.plan.entries.length ? '另有 ' : '共有 ') + (this.taskTotal() - this.plan.entries.length) + ' 项待办')
          .fontSize(VType.caption).fontColor($r('app.color.subtle'))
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
    Row() {
      Row().width(4).backgroundColor($r('app.color.accent')).alignSelf(ItemAlign.Stretch)
      Column({ space: VSpace.xs + 2 }) {
        Row({ space: VSpace.xs }) {
          Row({ space: VSpace.sm }) {
            Text(flag(now(), 'quiet') ? '安静时段' : '今日速览')
              .fontSize(VType.micro).fontWeight(FontWeight.Bold).fontColor($r('app.color.deep'))
              .letterSpacing(0.8)
            if (!this.expanded && !flag(now(), 'quiet')) {
              Text('· 可用 ' + num(now(), 'continuousMinutes') + ' 分钟')
                .fontSize(VType.caption).fontColor($r('app.color.muted')).layoutWeight(1)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            } else {
              Blank()
            }
          }.layoutWeight(1).constraintSize({ minHeight: 32 }).onClick(() => this.toggle())
          VAction({
            mode: 'choice',
            active: this.speaking,
            label: this.speaking ? '停止' : '听简报',
            tap: () => { this.toggleBriefSpeech() }
          })
          Row({ space: 3 }) {
            Text(this.expanded ? '收起' : '展开')
              .fontSize(VType.caption).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
            SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
              .fontSize(VType.micro).fontColor([$r('app.color.deep')])
          }.padding({ left: VSpace.sm, right: VSpace.sm, top: 3, bottom: 3 })
            .borderRadius(VRadius.pill).backgroundColor($r('app.color.accentSoft'))
            .onClick(() => this.toggle())
        }.width('100%').constraintSize({ minHeight: 32 }).alignItems(VerticalAlign.Center)

        if (this.expanded) {
          if (!flag(now(), 'quiet')) {
            Column({ space: 2 }) {
              Text((this.paneWidth < 340 ? '可用 ' : '当前可用 ') + num(now(), 'continuousMinutes') + ' 分钟')
                .fontSize(this.paneWidth < 340 ? VType.section : VType.title).fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.ink'))
              if (str(now(), 'reason')) {
                Text(str(now(), 'reason')).fontSize(VType.control).lineHeight('19fp').fontColor($r('app.color.muted'))
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          ForEach(moduleRows(rows(obj(this.dashboard, 'layout'), 'modules'), this.plan.titles,
            this.paneWidth >= 430 && !this.editing), (pair: Obj[]) => {
            Row({ space: VSpace.sm }) {
              ForEach(pair, (part: Obj) => {
                Column({ space: 6 }) {
                  this.moduleItem(part)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  .padding(VSpace.sm).borderRadius(VRadius.field)
                  .backgroundColor($r('app.color.secondarySurface'))
                  .border({ width: 0.5, color: $r('app.color.line') })
              }, (part: Obj) => str(part, 'id') + ':' + str(part, 'text'))
            }.width('100%').alignItems(VerticalAlign.Top)
          }, (pair: Obj[]) => pair.map((part: Obj) => str(part, 'id') + ':' + str(part, 'text').length).join('+'))
        } else {
          // Collapsed glance bar aligned with RN NowCard: concise chips + optional single recommended task.
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
            space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(VSpace.xs) } }) {
            if (this.weatherStatus === 'loading' || this.locating) {
              Text('获取天气中…').fontSize(VType.caption).fontColor($r('app.color.muted'))
                .backgroundColor($r('app.color.field')).padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 })
                .borderRadius(VRadius.pill)
            } else if (this.weatherStatus === 'ready' && this.weather) {
              Text(this.weather).fontSize(VType.caption).fontColor($r('app.color.deep'))
                .backgroundColor($r('app.color.field')).padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 })
                .borderRadius(VRadius.pill)
            } else if (this.weatherStatus === 'unavailable') {
              Text('天气暂不可用 · 点此设置').fontSize(VType.caption).fontColor($r('app.color.amber'))
                .backgroundColor($r('app.color.amberSoft')).padding({ left: VSpace.sm, right: VSpace.sm, top: 2, bottom: 2 })
                .borderRadius(VRadius.pill).onClick(() => {
                  this.expanded = true
                  this.editing = true
                  this.persist('open', true)
                })
            }
            Text(nearestHoliday(todayIn(this.zone))).fontSize(VType.caption).lineHeight('21fp').fontColor($r('app.color.muted'))
              .backgroundColor($r('app.color.field')).padding({ left: VSpace.sm, right: VSpace.sm, top: 1, bottom: 1 })
              .borderRadius(VRadius.pill).onClick(() => this.go('days', ''))
            ForEach(this.plan.priorityTotals, (total: string) => {
              Text(total).fontSize(VType.caption).lineHeight('21fp').fontWeight(FontWeight.Medium)
                .fontColor(this.totalColor(total)).backgroundColor(this.totalBg(total))
                .padding({ left: VSpace.sm, right: VSpace.sm, top: 1, bottom: 1 }).borderRadius(VRadius.pill)
            }, (total: string) => total)
            if (this.plan.picks.length) {
              Text('✦ ' + str(this.plan.picks[0], 'title')).fontSize(VType.caption).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.deep')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick(() => this.go('task', str(this.plan.picks[0], 'taskId')))
            }
          }.width('100%')
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        .padding({ top: VSpace.sm, bottom: VSpace.sm + 2, left: VSpace.md, right: VSpace.md })
    }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card).clip(true)
  }

  private habitDone(habit: Obj): boolean {
    return num(habit, 'todayDone') >= targetFor(habit)
  }

  private habitRatio(habit: Obj): number {
    const target = Math.max(1, targetFor(habit))
    return Math.min(1, Math.max(0, num(habit, 'todayDone') / target))
  }

  @Builder
  habitCard(habit: Obj, fillWidth: boolean) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: VSpace.sm }) {
        Stack() {
          Progress({
            value: Math.min(num(habit, 'todayDone'), targetFor(habit)),
            total: Math.max(1, targetFor(habit)),
            type: ProgressType.Ring
          }).width(28).height(28)
            .color($r('app.color.accent'))
            .backgroundColor($r('app.color.accentSoft'))
            .style({ strokeWidth: 3, enableSmoothEffect: true })
          if (this.isHabitPending(str(habit, 'id'))) {
            LoadingProgress().width(14).height(14).color($r('app.color.accent'))
          } else if (this.habitDone(habit)) {
            Stack() {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(11).fontWeight(FontWeight.Bold)
                .fontColor([$r('app.color.onAccent')])
            }.width(20).height(20).borderRadius(10).backgroundColor($r('app.color.accent'))
          } else if (targetFor(habit) > 1) {
            Text(String(Math.min(num(habit, 'todayDone'), targetFor(habit))))
              .fontSize(VType.micro).fontWeight(FontWeight.Bold).fontColor($r('app.color.deep'))
          }
        }.width(28).height(28)
        Column({ space: 1 }) {
          Text(str(habit, 'name')).fontSize(VType.label).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.isHabitPending(str(habit, 'id')) ? '打卡中…' :
            (this.habitDone(habit) ? '已完成' : Math.min(num(habit, 'todayDone'), targetFor(habit)) + ' / ' + targetFor(habit)))
            .fontSize(VType.micro).fontColor(this.habitDone(habit) ? $r('app.color.deep') : $r('app.color.subtle'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width(fillWidth ? '100%' : 132).alignItems(VerticalAlign.Center)
        .padding({ left: VSpace.sm + 2, right: VSpace.sm + 2, top: VSpace.sm + 1, bottom: VSpace.sm + 1 })
        .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
        .border({ width: 0.5, color: this.habitDone(habit) ? $r('app.color.accentSoft') : $r('app.color.line') })
        .shadow(VShadow.subtle)
    }.padding(0).width(fillWidth ? '100%' : 'auto').backgroundColor(Color.Transparent)
      .accessibilityText(str(habit, 'name') + ' ' + Math.min(num(habit, 'todayDone'), targetFor(habit)) + '/' + targetFor(habit))
      .onClick(() => this.tick(habit))
  }

  @Builder
  habitLane() {
    Column({ space: VSpace.xs }) {
      VSectionHeader({ title: '习惯', count: this.habits.length ? String(this.habits.length) : '',
        actionLabel: '管理', actionTap: () => this.go('habits', '') })
      if (!this.loaded && !this.habits.length && !this.error) {
        VSkeletonRows({ count: 4, compact: true })
      } else if (this.habits.length) {
        if (this.habits.length <= 3 && this.paneWidth >= 320) {
          Row({ space: VSpace.sm }) {
            ForEach(this.habits, (habit: Obj) => {
              Column() {
                this.habitCard(habit, true)
              }.layoutWeight(1)
            }, (habit: Obj) => str(habit, 'id') + ':' + num(habit, 'todayDone') + ':' + targetFor(habit) + ':' + str(habit, 'name'))
          }.width('100%')
        } else if (this.paneWidth < 320) {
          Column({ space: VSpace.xs }) {
            ForEach(this.habits, (habit: Obj) => {
              this.habitCard(habit, true)
            }, (habit: Obj) => str(habit, 'id') + ':' + num(habit, 'todayDone') + ':' + targetFor(habit) + ':' + str(habit, 'name'))
          }.width('100%')
        } else {
          Scroll() {
            Row({ space: VSpace.sm }) {
              ForEach(this.habits, (habit: Obj) => {
                this.habitCard(habit, false)
              }, (habit: Obj) => str(habit, 'id') + ':' + num(habit, 'todayDone') + ':' + targetFor(habit) + ':' + str(habit, 'name'))
            }.padding({ top: 1, bottom: 2 })
          }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
            .edgeEffect(VScroll.edge, VScroll.nested)
        }
      } else if (!this.error) {
        Column({ space: VSpace.sm }) {
          Row({ space: VSpace.sm }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(16).fontColor([$r('app.color.accent')])
            }.width(32).height(32).borderRadius(VRadius.control).backgroundColor($r('app.color.accentSoft'))
            Column({ space: 2 }) {
              Text('建立你的每日小习惯').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
              Text('选一个轻量模板开始，每天一键打卡并追踪完成进度。')
                .fontSize(VType.caption).lineHeight('18fp').fontColor($r('app.color.muted'))
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%').alignItems(VerticalAlign.Top)
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(VSpace.xs), cross: LengthMetrics.vp(VSpace.xs) } }) {
            VAction({ mode: 'secondary', label: '＋ 喝水 8 杯', tap: () => this.act('/habits', { name: '喝水', kind: 'count',
              targetCount: 8, windowStart: '08:00', windowEnd: '22:00' }) })
            VAction({ mode: 'secondary', label: '＋ 运动', tap: () => this.act('/habits', { name: '运动', kind: 'daily' }) })
            VAction({ mode: 'secondary', label: '＋ 阅读', tap: () => this.act('/habits', { name: '阅读', kind: 'daily' }) })
            VAction({ mode: 'plain', label: '自定义', tap: () => this.go('habits', '') })
          }.width('100%')
        }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md)
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private orderedThreads(): Obj[] {
    const remote = rows(this.dashboard, 'outcomes')
    if (!this.localThreads.length) return sortThreads(remote)
    const ids = new Set(remote.map((item: Obj) => str(item, 'id')))
    const merged = remote.concat(this.localThreads.filter((item: Obj) => !ids.has(str(item, 'id'))))
    return sortThreads(merged)
  }

  private openNewThread(): void {
    this.newThreadError = ''
    this.newThreadName = ''
    this.newThreadOpen = true
  }

  private async createThread(): Promise<void> {
    const name = this.newThreadName.trim()
    if (!name || this.creatingThread) return
    this.creatingThread = true
    this.newThreadError = ''
    try {
      const created = await api.post('/outcomes', { name: name })
      if (this.closed) return
      let row: Obj = created
      if (!str(created, 'id')) {
        const local: Obj = {}
        local['id'] = 'local-' + Date.now()
        local['name'] = name
        local['status'] = 'open'
        local['openTaskCount'] = 0
        local['materialCount'] = 0
        local['updatedAt'] = new Date().toISOString()
        row = local
      }
      this.localThreads = [row].concat(this.localThreads.filter((item: Obj) => str(item, 'id') !== str(row, 'id')))
      this.newThreadName = ''
      this.newThreadOpen = false
    } catch (err) {
      if (!this.closed) this.newThreadError = (err as Error).message
    } finally {
      this.creatingThread = false
    }
  }

  @Builder
  newThreadSheet() {
    Column({ space: VSpace.md }) {
      Column({ space: 2 }) {
        Text('新建线程').fontSize(VType.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text('把相关待办、资料和进展收拢在一条持续推进的脉络中。')
          .fontSize(VType.caption).fontColor($r('app.color.muted'))
      }.width('100%').alignItems(HorizontalAlign.Start)
      TextInput({ text: this.newThreadName, placeholder: '输入线程名称，例如：Q2 产品发布' })
        .height(VSize.field).maxLength(120).fontSize(VType.body)
        .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle'))
        .backgroundColor($r('app.color.field')).borderRadius(VRadius.field)
        .enabled(!this.creatingThread)
        .onChange((s: string) => { this.newThreadName = s; this.newThreadError = '' })
        .onSubmit(() => this.createThread())
      if (this.newThreadError) {
        Text(this.newThreadError).fontSize(VType.caption).fontColor($r('app.color.danger'))
      }
      Row({ space: VSpace.sm }) {
        VAction({ mode: 'secondary', label: '取消', disabled: this.creatingThread, tap: () => {
          this.newThreadOpen = false
          this.newThreadError = ''
        } })
        Blank()
        VAction({ mode: 'primary', label: this.creatingThread ? '创建中…' : '创建线程',
          disabled: this.creatingThread || !this.newThreadName.trim(), tap: () => this.createThread() })
      }.width('100%')
    }.width('100%').padding({ left: VSpace.lg, right: VSpace.lg, top: VSpace.md, bottom: VSpace.xl })
      .alignItems(HorizontalAlign.Start)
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
    Column({ space: VSpace.xs }) {
      Row({ space: VSpace.sm }) {
        Text('线程').fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        if (this.orderedThreads().length) {
          Text(String(this.orderedThreads().length)).fontSize(VType.caption).fontColor($r('app.color.subtle'))
        }
        Row().layoutWeight(1).height(0.75).backgroundColor($r('app.color.line'))
        VAction({ mode: 'plain', label: '新建线程', tap: () => this.openNewThread() })
        VAction({ mode: 'plain', label: '全部', tap: () => this.go('threads', '') })
      }.width('100%').alignItems(VerticalAlign.Center)
      if (str(this.reopen, 'id')) {
        Row({ space: VSpace.sm }) {
          Text('已关闭「' + str(this.reopen, 'name') + '」').layoutWeight(1).fontSize(VType.label).fontColor($r('app.color.muted'))
          VAction({ label: '重开', tap: () => this.threadAction(this.reopen, 'reopen') })
        }.width('100%').padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
          .border({ width: 0.5, color: $r('app.color.line') }).enabled(!this.busy)
      }
      if (this.orderedThreads().length) {
        Scroll() {
          Row({ space: VSpace.sm }) {
            ForEach(this.orderedThreads(), (thread: Obj) => {
              ThreadCard({ thread: thread, cardWidth: this.orderedThreads().length === 1 ?
                this.paneWidth - VSpace.lg * 2 : Math.max(208, Math.min(296, this.paneWidth - 74)),
                act: (item: Obj, command: string) => this.threadAction(item, command) })
            }, (thread: Obj) => str(thread, 'id') + ':' + str(thread, 'status') + ':' + str(thread, 'agentState') + ':' +
              str(thread, 'agentHeadline') + ':' + num(thread, 'openTaskCount') + ':' + num(thread, 'materialCount'))
          }.alignItems(VerticalAlign.Top).padding({ top: 2, bottom: 4 })
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
          .edgeEffect(VScroll.edge, VScroll.nested)
      } else {
        Column({ space: VSpace.sm }) {
          Row({ space: VSpace.sm }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.flag')).fontSize(16).fontColor([$r('app.color.deep')])
            }.width(32).height(32).borderRadius(VRadius.control).backgroundColor($r('app.color.accentSoft'))
            Column({ space: 2 }) {
              Text('用线程串联持续推进的目标').fontSize(VType.label).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
              Text('把相关待办与资料归集到同一条脉络，随时掌握推进节奏。')
                .fontSize(VType.caption).lineHeight('18fp').fontColor($r('app.color.muted'))
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%').alignItems(VerticalAlign.Top)
          Row({ space: VSpace.xs }) {
            VAction({ mode: 'soft', label: '＋ 新建线程', tap: () => this.openNewThread() })
            VAction({ mode: 'plain', label: '查看全部', tap: () => this.go('threads', '') })
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md)
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
          .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.subtle)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: VSpace.sm + 2 }) {
      // RN TodayWorkspace hierarchy: compact Energy -> Pulse -> compact NowCard -> ModelBanner -> compact HabitLane -> Tasks -> Threads -> Proposals
      EnergyPad({ revision: this.revision, zone: this.zone, changed: this.energyChange })
      this.pulse(() => obj(this.dashboard, 'pulse'))
      this.brief(() => obj(this.dashboard, 'now'))
      if (!parseReady(api.user, 'agent.headline')) {
        Row({ space: VSpace.sm }) {
          SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(15).fontColor([$r('app.color.deep')])
          Text('设置模型，开启智能建议').fontSize(VType.control).fontColor($r('app.color.muted')).layoutWeight(1)
          Text('去设置').fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
        }.width('100%').constraintSize({ minHeight: VSize.denseHit })
          .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
          .border({ width: 0.5, color: $r('app.color.line') })
          .onClick(() => this.go('settings', 'llm'))
      }
      if (this.showCalendarBanner()) {
        Row({ space: VSpace.xs }) {
          SymbolGlyph($r('sys.symbol.calendar')).fontSize(15).fontColor([$r('app.color.deep')])
          Text('同步手机日历，自动汇聚今日日程').fontSize(VType.control).fontColor($r('app.color.muted'))
            .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          VAction({ mode: 'soft', label: this.enablingCalendar ? '开启中…' : '去开启',
            disabled: this.enablingCalendar, tap: () => this.enableCalendarSync() })
          VIconButton({ glyph: $r('sys.symbol.xmark'), label: '关闭日历同步引导',
            tap: () => this.dismissCalendarBanner() })
        }.width('100%').constraintSize({ minHeight: VSize.hit })
          .padding({ left: VSpace.md, right: VSpace.xs, top: VSpace.xs, bottom: VSpace.xs })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.field)
          .border({ width: 0.5, color: $r('app.color.line') })
      }
      if (this.error) {
        Text(this.error + ' · 点按重试').fontSize(VType.label).fontColor($r('app.color.danger')).onClick(() => this.load())
      }
      this.habitLane()
      this.tasksSlot()
      this.threads()
      if (this.proposals.length) {
        VSectionHeader({ title: 'AGENT 提案', count: String(this.proposals.length),
          actionLabel: '全部活动', actionTap: () => this.go('activity', '') })
      }
      ForEach(this.proposals, (proposal: Obj) => {
        Column({ space: VSpace.sm }) {
          Row({ space: VSpace.sm }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(15).fontColor([$r('app.color.deep')])
            }.width(28).height(28).borderRadius(VRadius.control).backgroundColor($r('app.color.accentSoft'))
            Text(str(proposal, 'targetName', '智能建议')).fontSize(VType.body).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.ink')).layoutWeight(1)
          }.width('100%')
          if (proposalNotice(proposal)) {
            AiNotice({ label: proposalNotice(proposal) })
          }
          Text(proposalBody(proposal)).fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.ink'))
            .maxLines(this.openedProposal === str(proposal, 'id') ? 5000 : 4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (proposalBody(proposal).length > 52 || proposalBody(proposal).split('\n').length > 3) {
            VAction({ mode: 'plain', label: this.openedProposal === str(proposal, 'id') ? '收起' : '查看完整建议',
              tap: () => {
                this.openedProposal = this.openedProposal === str(proposal, 'id') ? '' : str(proposal, 'id')
              } })
          }
          Row({ space: VSpace.sm }) {
            VAction({ mode: 'choice', active: true, label: '采纳', tap: () => this.feedback(proposal, 'accepted') })
            VAction({ mode: 'plain', label: '忽略', tap: () => this.feedback(proposal, 'dismissed') })
          }.enabled(!this.busy)
        }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.md).borderRadius(VRadius.panel)
          .backgroundColor($r('app.color.surface')).border({ width: 0.5, color: $r('app.color.line') })
          .shadow(VShadow.card)
      }, (proposal: Obj) => str(proposal, 'id') + ':' + str(proposal, 'updatedAt'))
    }.width('100%').alignItems(HorizontalAlign.Start)
      .bindSheet($$this.newThreadOpen, this.newThreadSheet(), {
        detents: [SheetSize.FIT_CONTENT], showClose: false, dragBar: true,
        preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.elevated'),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
        onWillDismiss: (action: DismissSheetAction) => { if (!this.creatingThread) action.dismiss() },
        onDisappear: () => { this.newThreadOpen = false }
      })
      .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, currentRatio: number) => {
        this.visible = isVisible && currentRatio > 0
        if (this.paneActive && this.visible && this.appForeground) this.startExecPoll()
        else this.stopExecPoll()
      })
  }
}
