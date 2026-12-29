import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { vToast, VSkeletonRows } from '../../design/Feedback'
import { api } from '../../core/Api'
import { device } from '../../core/Device'
import { Obj, obj, str, num, flag, rows } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Segment, stamp, Caption, Heading, SectionTitle, InputLine, TimeChoice, Feedback, RequestState, confirmChange } from './Controls'
import { NOTIFICATIONS, TIMES, ZONES } from './Copy'
import { notificationChanges, notificationDraft, withTime, preferredSection, executionCount } from './Models'
import { changedFields, inwitSettings, mergeFields, preferencePayload, profileFields, validTimezone } from './Settings'
import { Providers } from './Providers'

@Component
export struct Preferences {
  @Prop pageKey: number = 0
  @Prop @Watch('onRevision') revision: number
  @Prop paneWidth: number
  @Prop @Watch('onTarget') entityId: string
  @Prop @Watch('onSelection') selectionRevision: number = 0
  private guardedId: string = ''
  private firstProfile: Obj = {}
  private firstNotification: Obj = {}
  private writes: Promise<void> = Promise.resolve()
  private usageRequest: number = 0
  @State refreshing: boolean = false
  @State providerRevision: number = 0
  private firstChannel: string = ''
  private firstTopic: string = ''
  private providerDirty: () => boolean = () => false
  private providerBusy: () => boolean = () => false
  @State providersVisited: boolean = false
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State section: string = '偏好'
  @State daily: number = -1
  @State channelStatus: string = ''
  private scroll: Scroller = new Scroller()
  @State timezone: string = ''
  @State start: number = 1
  @State limit: string = ''
  @State archive: boolean = false
  @State notifications: Obj = {}
  @State channel: string = ''
  @State nickname: string = ''
  @State enabledChannel: boolean = true
  @State channelLoaded: boolean = false
  @State inwitLoaded: boolean = false
  @State base: string = ''
  @State previousBase: string = ''
  @State accessKey: string = ''
  @State connected: boolean = false
  @State topic: string = ''
  @State topics: Obj[] = []
  @State tested: boolean = false
  @State devicePush: boolean = true
  @State devicePushBlocked: boolean = false
  private devicePushBusy: boolean = false

  private localProfile(): Obj {
    return {
      timezone: this.timezone, weekStartsOn: this.start, dailyModelCallLimit: this.limit,
      convertArchiveOnComplete: this.archive
    }
  }

  private applyUser(profile: Obj, sentProfile: Obj = {}, sentAlerts: Obj = {}): void {
    const server = profileFields(profile)
    const alerts = notificationDraft(obj(profile, 'notifications'))
    alerts['scheduleDayCapMinutes'] = String(alerts['scheduleDayCapMinutes'])
    const next = mergeFields(this.firstProfile, this.localProfile(), server, sentProfile)
    this.notifications = mergeFields(this.firstNotification, this.notifications, alerts, sentAlerts)
    this.timezone = str(next, 'timezone')
    this.start = num(next, 'weekStartsOn')
    this.limit = str(next, 'dailyModelCallLimit')
    this.archive = flag(next, 'convertArchiveOnComplete')
    this.firstProfile = server
    this.firstNotification = alerts
    this.providerRevision++
  }

  private channelKey(): string {
    return String(this.enabledChannel) + this.nickname
  }

  private channelDirty(): boolean {
    return this.channelLoaded && this.firstChannel !== this.channelKey()
  }

  private inwitDirty(): boolean {
    return this.inwitLoaded && (this.previousBase !== this.base || this.firstTopic !== this.topic || !!this.accessKey)
  }

  private dirty(): boolean {
    return Object.keys(changedFields(this.firstProfile, this.localProfile())).length > 0 ||
      Object.keys(changedFields(this.firstNotification, this.notifications)).length > 0 ||
      this.channelDirty() || this.inwitDirty() || this.providerDirty()
  }

  private onRevision(): void {
    if (this.paneWidth <= 0 || this.phase.saving || this.refreshing) return
    this.applyUser(api.user)
    if (this.section === '偏好') this.loadUsage()
  }

  private async flushLimits(): Promise<void> {
    this.saveField(false, 'dailyModelCallLimit')
    this.saveField(true, 'scheduleDayCapMinutes')
    await this.writes
  }

  aboutToAppear(): void {
    this.applyUser(api.user)
    this.open(preferredSection(this.entityId))
    this.installGuard()
  }

  // A left-pane shortcut can target a section other than the one selected inside
  // a still-mounted settings page. Keep drafts and only switch on explicit navigation.
  private onSelection(): void {
    const requested = preferredSection(this.entityId)
    if (this.section !== requested) this.open(requested)
  }

  private onTarget(): void {
    guard.clear('settings', this.guardedId, this.pageKey)
    this.installGuard()
    this.onSelection()
  }

  private installGuard(): void {
    this.guardedId = this.entityId
    guard.set('settings', this.guardedId, async (): Promise<boolean> => {
      await this.flushLimits()
      return allowLeave(this.getUIContext(), this.dirty(), this.phase.saving || this.providerBusy())
    }, () => this.flushLimits(), this.pageKey)
  }

  aboutToDisappear(): void {
    this.usageRequest++
    this.phase.dispose()
    guard.clear('settings', this.guardedId, this.pageKey)
  }

  private loadUsage(): void {
    const ticket = ++this.usageRequest
    api.get('/agent/executions?days=1').then((result: Obj) => {
      if (ticket === this.usageRequest && !this.phase.isDisposed()) this.daily = executionCount(rows(result))
    }).catch(() => { if (ticket === this.usageRequest && !this.phase.isDisposed()) this.daily = -1 })
  }

  private chooseZone(): void {
    const trimmed = this.timezone.trim()
    const options = !trimmed || ZONES.includes(trimmed) || !validTimezone(trimmed) ? ZONES : [trimmed].concat(ZONES)
    this.getUIContext().showTextPickerDialog({
      range: options, selected: Math.max(0, options.indexOf(trimmed)),
      onAccept: (res: TextPickerResult) => {
        if (typeof res.index === 'number') {
          this.timezone = options[res.index]
          this.saveField(false, 'timezone')
        }
      }
    })
  }

  private timeEnabled(key: string): boolean {
    if (key === 'morningBriefTime') return flag(this.notifications, 'morningBrief', true)
    if (key === 'quietHoursEnd') return !!str(this.notifications, 'quietHoursStart')
    return true
  }

  private applyInwit(result: Obj): void {
    if (this.previousBase !== str(result, 'baseUrl') || !flag(result, 'accessKeySet')) {
      this.topics = []
      this.tested = false
    }
    this.base = str(result, 'baseUrl') || 'https://inwit.aimo.plus'
    this.previousBase = this.base
    this.connected = flag(result, 'accessKeySet')
    this.topic = str(result, 'defaultTopicId')
    this.firstTopic = this.topic
    this.accessKey = ''
    this.inwitLoaded = true
  }

  private applyChannel(response: Obj): void {
    if (this.channelDirty()) return
    const channel = rows(response).find((row: Obj) => str(row, 'type') === 'meow')
    this.channel = channel ? str(channel, 'id') : ''
    this.nickname = channel ? str(obj(channel, 'config'), 'nickname') : ''
    this.enabledChannel = !channel || flag(channel, 'enabled')
    this.channelStatus = ''
    if (channel) {
      this.channelStatus = str(channel, 'lastError') ? '上次发送失败，请确认配置后再试。' :
        (str(channel, 'lastSuccessAt') ? '最近发送成功  ' + stamp(str(channel, 'lastSuccessAt')) : '')
    }
    this.firstChannel = this.channelKey()
    this.channelLoaded = true
  }

  private open(section: string): void {
    if (section !== this.section && this.section !== 'AI 模型') this.scroll.scrollEdge(Edge.Top)
    this.section = section
    this.phase.clear()
    this.phase.loadError = ''
    if (section === 'AI 模型') {
      this.providersVisited = true
      this.providerRevision++
    } else if (section === '偏好') {
      this.loadUsage()
    } else if (section === '通知') {
      this.readDevicePush()
      if (!this.channelDirty()) {
        this.phase.resetLoading()
        this.phase.load(() => Promise.all([api.get('/notification-channels')]),
          (data: Obj[]) => this.applyChannel(data[0]))
      }
    } else if (section === 'Inwit' && !this.inwitDirty()) {
      this.phase.resetLoading()
      this.phase.load(() => Promise.all([api.get('/integrations/inwit')]), (data: Obj[]) => {
        if (!this.inwitDirty()) this.applyInwit(data[0])
      })
    }
  }

  private async refresh(): Promise<void> {
    try {
      await this.writes
      if (this.phase.saving || this.phase.isDisposed()) return
      this.phase.resetLoading()
      await this.phase.load(() => Promise.all([api.get('/auth/me')]), (data: Obj[]) => this.applyUser(data[0]))
      if (!this.phase.loadError && !this.phase.isDisposed()) this.open(this.section)
    } finally {
      if (!this.phase.isDisposed()) this.refreshing = false
    }
  }

  // Blur, switch and lifecycle events can arrive in the same frame. Serialize them,
  // computing each delta against the last acknowledged profile, not an older snapshot.
  private saveField(notifications: boolean, field: string = ''): void {
    this.writes = this.writes.then(async () => {
      const changes = notifications ? changedFields(this.firstNotification, this.notifications, field) :
        changedFields(this.firstProfile, this.localProfile(), field)
      if (!Object.keys(changes).length) return
      await this.phase.save(async () => {
        if (notifications) {
          const values = notificationChanges(this.firstNotification, changes, Object.keys(TIMES))
          const result = await api.patch('/auth/me', { notifications: values })
          this.applyUser(result, {}, changes)
        } else {
          const result = await api.patch('/auth/me', preferencePayload(changes))
          this.applyUser(result, changes)
        }
      }, '')
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success(notifications ? '通知设置已保存' : '偏好已保存')
      }
    })
  }

  private saveChannel(): void {
    this.phase.save(async () => {
      if (!/^[^/\s]{1,64}$/.test(this.nickname.trim())) throw new Error('请检查喵提醒昵称')
      const config: Obj = { nickname: this.nickname.trim() }
      const data: Obj = { enabled: this.enabledChannel, config: config }
      if (this.channel) await api.patch('/notification-channels/' + this.channel, data)
      else {
        data['type'] = 'meow'
        const created = await api.post('/notification-channels', data)
        this.channel = str(created, 'id')
      }
      this.firstChannel = this.channelKey()
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success('通知渠道已保存')
      }
    })
  }

  private saveInwit(): void {
    this.phase.save(async () => {
      const data = inwitSettings(this.base, this.previousBase, this.connected, this.accessKey, this.topic)
      const newConnection = this.base.trim() !== this.previousBase || !!this.accessKey.trim()
      const result = await api.put('/integrations/inwit', data)
      if (newConnection) {
        this.topics = []
        this.tested = false
      }
      this.applyInwit(result)
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success('Inwit 连接已保存')
      }
    })
  }

  private testInwit(): void {
    this.phase.save(async () => {
      if (this.base.trim() !== this.previousBase || this.accessKey.trim()) throw new Error('请先保存连接参数')
      const result = await api.post('/integrations/inwit/test', {})
      this.topics = rows(result, 'topics')
      this.tested = true
    }, '').then(() => {
      if (this.phase.isDisposed()) return
      if (this.phase.error) {
        vToast.error(this.phase.error)
        this.phase.clear()
      } else {
        vToast.success('Inwit 连接成功')
      }
    })
  }

  private savedTopicLabel(): string {
    if (!this.topic) return '不指定'
    const found = this.topics.find((row: Obj) => str(row, 'id') === this.topic)
    return found ? str(found, 'title') : this.topic
  }

  @Builder
  Profile() {
    SectionTitle({ label: '日期与清单', icon: $r('sys.symbol.calendar') })
    Row({ space: VSpace.sm }) {
      Text('时区').fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
      VAction({ mode: 'plain', label: '常用时区', tap: () => this.chooseZone() })
    }.width('100%')
    InputLine({
      label: '例如 Asia/Shanghai',
      value: this.timezone,
      write: (v: string) => { this.timezone = v },
      limit: 64
    })
    if (this.timezone.trim() && !validTimezone(this.timezone)) {
      Text('无效的时区名称，请输入如 Asia/Shanghai 的 IANA 时区')
        .fontSize(VType.caption).fontColor($r('app.color.danger'))
    }
    Row({ space: VSpace.sm }) {
      Text('每周开始于').fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
      Column() {
        Segment({ labels: ['周一', '周日'], selected: this.start ? '周一' : '周日',
          choose: (day: string) => { this.start = day === '周一' ? 1 : 0; this.saveField(false, 'weekStartsOn') } })
      }.width(134)
    }.width('100%')
    Row({ space: VSpace.md }) {
      Text('完成任务时归档对应的收集条目').fontSize(VType.body).lineHeight('22fp')
        .fontColor($r('app.color.ink')).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.archive }).selectedColor($r('app.color.accent'))
        .accessibilityText('完成任务时归档对应的收集条目').onChange((v: boolean) => {
          if (this.archive !== v) { this.archive = v; this.saveField(false, 'convertArchiveOnComplete') }
        })
    }.width('100%').constraintSize({ minHeight: VSize.hit })
    Divider().color($r('app.color.line')).margin({ bottom: VSpace.sm })
    SectionTitle({ label: '助手', icon: $r('sys.symbol.wand_and_stars') })
    Row({ space: VSpace.sm }) {
      Text(this.daily < 0 ? '执行记录' : '今天执行 ' + this.daily + ' 次').fontSize(VType.body)
        .fontColor($r('app.color.ink')).layoutWeight(1)
      VAction({ mode: 'plain', label: '查看记录', tap: () => this.go('activity', 'runs') })
    }.width('100%')
    Row({ space: VSpace.md }) {
      Column({ space: VSpace.xs }) {
        Text('每日后台模型调用上限').fontSize(VType.body).fontColor($r('app.color.ink'))
        Caption({ label: '手动调用不计入' })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Column() {
        InputLine({ label: '1 至 10000', numeric: true, value: this.limit, write: (v: string) => { this.limit = v },
          commit: () => this.saveField(false, 'dailyModelCallLimit'), limit: 5 })
      }.width(102)
    }.width('100%')
    Divider().color($r('app.color.line')).margin({ top: VSpace.sm })
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
      VAction({ mode: 'plain', label: '账号与设备', tap: () => this.go('account', '') })
      VAction({ label: '保存偏好', disabled: this.phase.saving, tap: () => this.saveField(false), mode: 'primary' })
    }.width('100%')
  }

  private async readDevicePush(): Promise<void> {
    const preferred = device.enabled('notifications')
    const allowed = await device.notificationsAllowed().catch(() => false)
    if (this.phase.isDisposed()) return
    this.devicePush = preferred
    this.devicePushBlocked = preferred && !allowed
  }

  private async setDevicePush(on: boolean): Promise<void> {
    if (this.devicePushBusy) return
    this.devicePushBusy = true
    try {
      await device.notifications(on)
      if (!this.phase.isDisposed()) await this.readDevicePush()
    } catch (e) {
      if (!this.phase.isDisposed()) {
        await this.readDevicePush()
        vToast.error((e as Error).message || '推送设置未完成，请重试')
      }
    } finally {
      this.devicePushBusy = false
    }
  }

  @Builder
  Notifications() {
    SectionTitle({ label: '本机推送', icon: $r('sys.symbol.bell') })
    Row({ space: VSpace.md }) {
      Column({ space: VSpace.xs }) {
        Text('接收推送').fontSize(VType.body).fontColor($r('app.color.ink'))
        Caption({ label: this.devicePushBlocked ?
          '系统通知权限未开启。允许后才能收到提醒，并在图标上显示今天待完成和已延期任务的数量。' :
          '开启后接收任务与日子提醒。桌面角标显示今天待完成和已延期任务的总数。' })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.devicePush })
        .selectedColor($r('app.color.accent')).enabled(!this.devicePushBusy).accessibilityText('接收推送')
        .onChange((v: boolean) => {
          if (this.devicePushBusy || v === this.devicePush) return
          this.devicePush = v
          this.setDevicePush(v)
        })
    }.width('100%').constraintSize({ minHeight: VSize.hit })
    if (this.devicePushBlocked) {
      Row() {
        VAction({ label: '去开启通知权限', mode: 'plain', disabled: this.devicePushBusy,
          tap: () => {
            device.openNotificationSettings().catch((e: Error) => vToast.error(e.message || '请从系统设置中打开 Vital 的通知权限'))
          } })
      }.width('100%')
    }
    Divider().color($r('app.color.line')).margin({ top: VSpace.sm, bottom: VSpace.sm })
    SectionTitle({ label: '通知内容', icon: $r('sys.symbol.bell') })
    Column() {
      ForEach(Object.keys(NOTIFICATIONS), (key: string) => {
        Row({ space: VSpace.md }) {
          Text(NOTIFICATIONS[key]).fontColor($r('app.color.ink')).fontSize(VType.body).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: flag(this.notifications, key, true) })
            .selectedColor($r('app.color.accent')).accessibilityText(NOTIFICATIONS[key]).onChange((v: boolean) => {
              if (flag(this.notifications, key, true) !== v) {
                this.notifications[key] = v
                this.saveField(true, key)
              }
            })
        }.width('100%').constraintSize({ minHeight: VSize.hit })
      }, (key: string) => key)
    }.width('100%')
    Divider().color($r('app.color.line')).margin({ bottom: VSpace.sm })
    SectionTitle({ label: '通知与工作时间', icon: $r('sys.symbol.calendar') })
    Caption({ label: '按账号时区，24 小时制。免打扰时间可同时留空。' })
    Column() {
      ForEach(Object.keys(TIMES), (key: string) => {
        Column() {
          TimeChoice({
            label: TIMES[key], value: str(this.notifications, key), optional: key.startsWith('quietHours'),
            write: (v: string) => {
              this.notifications = withTime(this.notifications, key, v)
              this.saveField(true, key)
            }
          })
        }.width('100%').enabled(this.timeEnabled(key)).opacity(this.timeEnabled(key) ? 1 : 0.5)
      }, (key: string) => key)
    }.width('100%')
    Row({ space: VSpace.sm }) {
      Text('每日排程上限（分钟）').fontSize(VType.body).fontColor($r('app.color.ink')).layoutWeight(1)
      Column() {
        InputLine({ label: '30 至 1440', numeric: true, value: str(this.notifications, 'scheduleDayCapMinutes'),
          write: (v: string) => { this.notifications['scheduleDayCapMinutes'] = v },
          commit: () => this.saveField(true, 'scheduleDayCapMinutes'), limit: 4 })
      }.width(104)
    }.width('100%')
    Row() {
      Blank()
      VAction({ label: '保存通知设置', disabled: this.phase.saving, tap: () => this.saveField(true), mode: 'primary' })
    }.width('100%')
    if (this.channelLoaded) {
      Divider().color($r('app.color.line'))
      Row() {
        Heading({ label: '喵提醒' })
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.enabledChannel }).selectedColor($r('app.color.accent'))
          .onChange((v: boolean) => { this.enabledChannel = v })
      }.width('100%')
      if (this.channelStatus) {
        Caption({ label: this.channelStatus })
      }
      InputLine({ label: '喵提醒昵称', value: this.nickname, write: (v: string) => { this.nickname = v }, limit: 64 })
      Row() {
        VAction({ label: '保存渠道', disabled: this.phase.saving, tap: () => this.saveChannel() })
        if (this.channel) {
          VAction({
            label: '测试渠道', mode: 'plain', disabled: this.phase.saving,
            tap: () => {
              this.phase.save(async () => {
                if (this.channelKey() !== this.firstChannel) throw new Error('请先保存渠道配置')
                await api.post('/notification-channels/' + this.channel + '/test')
                this.channelStatus = '最近发送成功  ' + stamp(new Date().toISOString())
              }, '').then(() => {
                if (this.phase.isDisposed()) return
                if (this.phase.error) {
                  vToast.error(this.phase.error)
                  this.phase.clear()
                } else {
                  vToast.success('测试通知已发送')
                }
              })
            }
          })
        }
      }
    }
  }

  @Builder
  Inwit() {
    SectionTitle({ label: '导出到 Inwit', icon: $r('sys.symbol.link') })
    Caption({ label: '服务地址' })
    InputLine({
      label: 'https://inwit.aimo.plus',
      value: this.base,
      write: (v: string) => { this.base = v },
      limit: 512
    })
    if (this.base.trim() !== this.previousBase && this.firstTopic) {
      Caption({ label: '切换服务地址后需要重新选择默认主题。' })
    }
    Caption({ label: this.connected ? '访问令牌已配置，留空保持不变' : '访问令牌' })
    TextInput({ text: this.accessKey, placeholder: 'Inwit 访问令牌' }).type(InputType.Password).height(VSize.field)
      .fontSize(VType.body).placeholderColor($r('app.color.subtle'))
      .backgroundColor($r('app.color.field')).fontColor($r('app.color.ink'))
      .borderRadius(VRadius.field).onChange((v: string) => { this.accessKey = v })
    if (this.tested && this.base.trim() === this.previousBase && !this.accessKey.trim()) {
      Caption({ label: this.topics.length ? '默认主题' : '当前账号没有可选主题' })
      Flex({ wrap: FlexWrap.Wrap }) {
        VAction({ label: '不指定', tap: () => { this.topic = '' }, mode: 'choice', active: !this.topic })
        ForEach(this.topics, (row: Obj) => {
          VAction({
            label: str(row, 'title'),
            tap: () => { this.topic = str(row, 'id') },
            mode: 'choice', active: this.topic === str(row, 'id')
          })
        }, (row: Obj) => str(row, 'id'))
      }
    } else {
      if (this.connected && this.base.trim() === this.previousBase) {
        Row({ space: VSpace.sm }) {
          Text('当前默认主题').fontSize(VType.body).fontColor($r('app.color.ink'))
          Text(this.savedTopicLabel()).fontSize(VType.control)
            .fontColor(this.topic ? $r('app.color.deep') : $r('app.color.muted'))
            .layoutWeight(1).textAlign(TextAlign.End).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%').constraintSize({ minHeight: VSize.denseHit })
      }
      Caption({ label: this.connected ? '点击测试连接可加载并切换默认主题。' : '保存后测试连接以选择默认主题。' })
    }
    Flex({ wrap: FlexWrap.Wrap }) {
      VAction({ label: '保存连接', disabled: this.phase.saving, tap: () => this.saveInwit(), mode: 'primary' })
      if (this.connected) {
        VAction({ mode: 'plain', label: '测试连接', disabled: this.phase.saving, tap: () => this.testInwit() })
      }
    }
  }

  build() {
    Column() {
      Column() {
        Segment({ labels: ['偏好', '通知', 'AI 模型', 'Inwit'], selected: this.section,
          choose: (section: string) => this.open(section) })
      }.padding({ top: VSpace.sm, left: VSpace.lg, right: VSpace.lg, bottom: VSpace.xs }).width('100%')
        .constraintSize({ maxWidth: 660 })
      Feedback({ phase: this.phase, retry: () => this.refresh() })
      if (this.providersVisited) {
        Column() {
          Providers({ revision: this.providerRevision, paneWidth: this.paneWidth,
            track: (dirty: () => boolean, busy: () => boolean) => { this.providerDirty = dirty; this.providerBusy = busy } })
        }.layoutWeight(1).width('100%').visibility(this.section === 'AI 模型' ? Visibility.Visible : Visibility.None)
      }
      if (this.section !== 'AI 模型') {
        Refresh({ refreshing: $$this.refreshing }) {
          Scroll(this.scroll) {
            Column({ space: VSpace.sm }) {
              if (this.section === '偏好') {
                this.Profile()
              } else if (this.section === '通知') {
                this.Notifications()
              } else if (this.inwitLoaded) {
                this.Inwit()
              } else if (this.phase.loading) {
                VSkeletonRows({ count: 3 })
              }
            }.width('100%').constraintSize({ maxWidth: 660 }).alignItems(HorizontalAlign.Start)
              .padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg)
          }.height('100%').width('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
        }.layoutWeight(1).width('100%').pullToRefresh(!this.phase.saving && !this.phase.loading)
          .onRefreshing(() => this.refresh())
      }
    }.height('100%').width('100%')
  }
}
