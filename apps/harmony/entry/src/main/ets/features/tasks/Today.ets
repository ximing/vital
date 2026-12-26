import { abilityAccessCtrl } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { LengthMetrics } from '@kit.ArkUI'
import { preferences } from '@kit.ArkData'
import { http } from '@kit.NetworkKit'
import { api } from '../../core/Api'
import { proposalBody } from '../personal/Models'
import { Obj, obj, rows, flag, num, str } from '../../core/Json'
import { Chip } from './Controls'
import { condition, nearestHoliday } from './Briefing'
import { listPath, localStamp, openToday, todayIn, WEEK } from './Model'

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
  @Prop dashboard: Obj
  @Prop @Watch('load') revision: number
  @Prop zone: string
  go: (route: string, id: string) => void = () => {}
  check: (task: Obj) => void = () => {}
  @State private habits: Obj[] = []
  @State private proposals: Obj[] = []
  @State private openedProposal: string = ''
  @State private upcoming: Obj[] = []
  @State private executions: Obj[] = []
  @State private busy: boolean = false
  @State private error: string = ''
  @State private expanded: boolean = false
  @State private place: string = ''
  @State private weather: string = ''
  @State private locating: boolean = false
  @State private editing: boolean = false
  private store?: preferences.Preferences
  private owner: string = ''
  private seq: number = 0
  private closed: boolean = false

  aboutToAppear(): void {
    this.closed = false
    this.owner = str(api.user, 'id')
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
      const sample: Obj = { status: 'ready', place: place, condition: sky, temperatureC: temperature, clothing: clothing }
      await api.put('/today/layout-context', { weather: sample, meetings: null }).catch((): Obj => ({}))
    } catch {
      this.weather = here ? '定位或天气暂不可用，请输入城市' : '天气暂不可用，点按重试'
    } finally {
      this.locating = false
    }
  }

  private async load(): Promise<void> {
    const seq = ++this.seq
    try {
      const results = await Promise.all([api.get('/habits'),
        api.get('/agent/actions?feedback=pending&days=7').catch((): Obj => ({})),
        api.get(listPath('smart:upcoming')).catch((): Obj => ({})),
        api.get('/agent/executions?days=1').catch((): Obj => ({}))])
      if (seq !== this.seq) return
      this.habits = rows(results[0]).filter((row: Obj) => flag(row, 'active'))
      this.proposals = rows(results[1]).slice(0, 3)
      this.upcoming = rows(results[2]).filter((row: Obj) => this.when(row).slice(0, 10) > todayIn(this.zone))
        .sort((a: Obj, b: Obj) => this.when(a).localeCompare(this.when(b))).slice(0, 4)
      this.executions = rows(results[3])
      this.error = ''
    } catch (err) {
      if (seq === this.seq) this.error = (err as Error).message
    }
  }

  private when(row: Obj): string {
    return localStamp(str(row, 'startAt') || str(row, 'dueAt'), this.zone)
  }

  private async act(path: string, input?: Obj): Promise<void> {
    if (this.busy) return
    this.busy = true
    try {
      await api.post(path, input)
    } catch (err) {
      this.error = (err as Error).message
    } finally {
      this.busy = false
    }
  }

  private tick(habit: Obj): void {
    if (num(habit, 'todayDone') >= num(habit, 'targetCount', 1)) return
    const id = str(habit, 'id')
    const active = rows(this.dashboard, 'tasks').find((item: Obj) => str(item, 'habitId') === id &&
      openToday(item, todayIn(this.zone), this.zone))
    if (active) this.check(active)
    else this.act('/habits/' + id + '/tick')
  }

  private modules(): Obj[] {
    const result = rows(obj(this.dashboard, 'layout'), 'modules')
    if (result.length) return result
    const fallback: Obj[] = [{ id: 'lead' }, { id: 'weather' }, { id: 'upcoming' }, { id: 'holiday' }, { id: 'focus' }]
    return fallback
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
  pulse(data: Obj) {
    Row() {
      Text(todayIn(this.zone).slice(5) + '  周' + WEEK[new Date(todayIn(this.zone) + 'T00:00Z').getUTCDay()])
        .fontColor($r('app.color.ink')).fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1)
      Chip({ label: '记录精力', tap: () => this.go('energy', '') })
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      Chip({ label: '待处理 ' + num(data, 'inboxPending'), tap: () => this.go('inbox', '') })
      Chip({ label: '复盘 ' + num(data, 'reportStreak') + ' 天', tap: () => {
        if (str(data, 'todayReportId')) this.go('report', str(data, 'todayReportId'))
        else this.go('reports', '')
      } })
      if (str(obj(data, 'upcomingDay'), 'name')) {
        Chip({ label: str(obj(data, 'upcomingDay'), 'name') + ' · ' + num(obj(data, 'upcomingDay'), 'daysUntil') + ' 天',
          tap: () => this.go('days', str(obj(data, 'upcomingDay'), 'id')) })
      }
      Chip({ label: '活动 ' + this.agentCount('running') + ' 运行 · ' + this.agentCount('failed') + ' 失败',
        tap: () => this.go('activity', '') })
    }
  }

  @Builder
  weatherLine() {
    Text(this.locating ? '查询天气中…' : (this.weather || '＋ 设置天气城市')).fontColor($r('app.color.deep')).fontSize(14)
      .constraintSize({ minHeight: 44 }).onClick(() => this.editing = !this.editing)
    if (this.editing) {
      Row({ space: 6 }) {
        TextInput({ text: this.place, placeholder: '城市名' }).fontSize(14).height(48).maxLength(60)
          .layoutWeight(1).fontColor($r('app.color.ink')).backgroundColor($r('app.color.surface'))
          .onChange((s: string) => this.place = s).onSubmit(() => this.forecast())
        Chip({ label: '查询', tap: () => this.forecast() })
      }
      Chip({ label: '查询当前位置', tap: () => this.forecast(true) })
      Text('天气由 Open-Meteo 提供。按城市查询会发送城市名，按位置查询仅发送取整到 0.1 度的经纬度。').fontSize(12).fontColor($r('app.color.muted'))
    }
  }

  @Builder
  brief(now: Obj) {
    Column({ space: 11 }) {
      Row() {
        Text(flag(now, 'quiet') ? '安静时段' : '当前可用 ' + num(now, 'continuousMinutes') + ' 分钟')
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.deep')).layoutWeight(1)
        Text(this.expanded ? '收起 ⌃' : '速览 ⌄').fontSize(14).fontColor($r('app.color.accent'))
      }.width('100%').constraintSize({ minHeight: 44 }).onClick(() => this.toggle())
      if (this.expanded) {
        ForEach(this.modules(), (item: Obj) => {
          if (str(item, 'id') === 'note') {
            Text(str(item, 'text')).fontSize(16).fontColor($r('app.color.ink'))
          } else if (str(item, 'id') === 'lead' && str(now, 'reason')) {
            Text(str(now, 'reason')).fontSize(15).lineHeight(21).fontColor($r('app.color.ink'))
          } else if (str(item, 'id') === 'weather') {
            this.weatherLine()
          } else if (str(item, 'id') === 'upcoming') {
            ForEach(this.upcoming, (row: Obj) => {
              Text(this.when(row).slice(5, 10) + '   ' + str(row, 'title')).fontColor($r('app.color.ink')).fontSize(14)
                .onClick(() => this.go('task', str(row, 'id')))
            })
          } else if (str(item, 'id') === 'holiday') {
            Text(nearestHoliday(todayIn(this.zone))).fontColor($r('app.color.deep')).fontSize(14)
              .onClick(() => this.go('days', ''))
          } else if (str(item, 'id') === 'focus') {
            ForEach(rows(now, 'recommendations'), (pick: Obj) => {
              Text('优先处理  ·  ' + str(pick, 'title')).fontSize(15).fontColor($r('app.color.deep'))
                .onClick(() => this.go('task', str(pick, 'taskId')))
            })
          }
        })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(18).backgroundColor($r('app.color.accentSoft'))
  }

  @Builder
  habitLane() {
    Row() {
      Text('习惯').fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
      Text('管理  ›').fontSize(14).fontColor($r('app.color.accent')).padding(6).onClick(() => this.go('habits', ''))
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      ForEach(this.habits, (habit: Obj) => {
        Chip({ label: str(habit, 'name') + '  ' + num(habit, 'todayDone') + '/' + num(habit, 'targetCount', 1),
          active: num(habit, 'todayDone') >= num(habit, 'targetCount', 1), tap: () => this.tick(habit) })
      })
      if (!this.habits.length && !this.error) {
        Chip({ label: '＋ 喝水', tap: () => this.act('/habits', { name: '喝水', kind: 'count',
          targetCount: 8, windowStart: '08:00', windowEnd: '22:00' }) })
        Chip({ label: '＋ 运动', tap: () => this.act('/habits', { name: '运动', kind: 'daily' }) })
        Chip({ label: '＋ 阅读', tap: () => this.act('/habits', { name: '阅读', kind: 'daily' }) })
      }
    }
  }

  @Builder
  threads() {
    Row() {
      Text('线程').fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
      Text('全部  ›').fontSize(14).fontColor($r('app.color.accent')).padding(6).onClick(() => this.go('threads', ''))
    }.width('100%')
    Scroll() {
      Row({ space: 8 }) {
        ForEach(rows(this.dashboard, 'outcomes'), (thread: Obj) => {
          Column({ space: 6 }) {
            Text(str(thread, 'name')).fontSize(15).maxLines(1).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            Text(str(thread, 'agentHeadline') || str(thread, 'ruleNextStep') || num(thread, 'openTaskCount') + ' 项未完成')
              .maxLines(2).fontSize(13).fontColor($r('app.color.muted')).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width(190).height(104).padding(14).alignItems(HorizontalAlign.Start)
            .backgroundColor($r('app.color.surface')).borderRadius(16)
            .onClick(() => this.go('thread', str(thread, 'id')))
        })
        Chip({ label: '＋ 新建线程', tap: () => this.go('threads', 'new') })
      }
    }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
  }

  build() {
    Column({ space: 10 }) {
      this.pulse(obj(this.dashboard, 'pulse'))
      this.brief(obj(this.dashboard, 'now'))
      if (!rows(obj(api.user, 'llm'), 'providers').length) {
        Text('设置模型，开启智能建议  ›').fontSize(14).fontColor($r('app.color.accent')).onClick(() => this.go('settings', 'llm'))
      }
      if (this.error) {
        Text(this.error + ' · 点按重试').fontSize(14).fontColor($r('app.color.danger')).onClick(() => this.load())
      }
      this.habitLane()
      if (rows(this.dashboard, 'outcomes').length) {
        this.threads()
      } else {
        Chip({ label: '＋ 新建线程', tap: () => this.go('threads', 'new') })
      }
      ForEach(this.proposals, (proposal: Obj) => {
        Column({ space: 8 }) {
          Text(str(proposal, 'targetName', '智能建议')).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          Text(proposalBody(proposal)).fontSize(15).lineHeight('23fp').fontColor($r('app.color.ink'))
            .maxLines(this.openedProposal === str(proposal, 'id') ? 5000 : 4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (proposalBody(proposal).length > 52 || proposalBody(proposal).split('\n').length > 3) {
            Button(this.openedProposal === str(proposal, 'id') ? '收起' : '查看完整建议').height(44)
              .fontSize(14).fontColor($r('app.color.deep')).backgroundColor(Color.Transparent)
              .onClick(() => {
                this.openedProposal = this.openedProposal === str(proposal, 'id') ? '' : str(proposal, 'id')
              })
          }
          Row({ space: 8 }) {
            Chip({ label: '采纳', active: true, tap: () => this.feedback(proposal, 'accepted') })
            Chip({ label: '忽略', tap: () => this.feedback(proposal, 'dismissed') })
          }.enabled(!this.busy)
        }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(14).backgroundColor($r('app.color.surface'))
      })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
