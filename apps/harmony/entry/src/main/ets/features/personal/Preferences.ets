import { api } from '../../core/Api'
import { Obj, obj, str, num, flag, rows } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Action, Caption, Heading, InputLine, TimeChoice, Feedback, RequestState, confirmChange } from './Controls'
import { NOTIFICATIONS, TIMES } from './Copy'
import { notificationPayload } from './Models'
import { Providers } from './Providers'

@Component
export struct Preferences {
  @Prop entityId: string
  private firstProfile: string = ''
  private firstNotification: string = ''
  private firstChannel: string = ''
  private firstTopic: string = ''
  private providerDirty: () => boolean = () => false
  @State providersVisited: boolean = false
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State section: string = '偏好'
  @State timezone: string = ''
  @State start: number = 1
  @State limit: string = ''
  @State archive: boolean = false
  @State notifications: Obj = {}
  @State cap: string = ''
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

  private profileKey(): string {
    return JSON.stringify([this.timezone, this.limit, String(this.start), String(this.archive)])
  }

  private alertKey(): string {
    return this.cap + JSON.stringify(this.notifications)
  }

  private channelKey(): string {
    return String(this.enabledChannel) + this.nickname
  }

  private dirty(): boolean {
    return this.firstProfile !== this.profileKey() || this.firstNotification !== this.alertKey() ||
      (this.channelLoaded && this.firstChannel !== this.channelKey()) ||
      (this.inwitLoaded && (this.previousBase !== this.base || this.firstTopic !== this.topic || !!this.accessKey)) ||
      this.providerDirty()
  }

  aboutToAppear(): void {
    const profile = api.user
    this.timezone = str(profile, 'timezone', 'Asia/Shanghai')
    this.start = num(profile, 'weekStartsOn', 1)
    this.limit = String(num(profile, 'dailyModelCallLimit', 100))
    this.archive = flag(profile, 'convertArchiveOnComplete')
    this.notifications = JSON.parse(JSON.stringify(obj(profile, 'notifications'))) as Obj
    this.cap = String(num(this.notifications, 'scheduleDayCapMinutes', 540))
    this.firstProfile = this.profileKey()
    this.firstNotification = this.alertKey()
    guard.set('settings', this.entityId, () => allowLeave(this.getUIContext(), this.dirty(), this.phase.saving))
  }

  aboutToDisappear(): void {
    guard.clear('settings', this.entityId)
  }

  private applyInwit(result: Obj): void {
    this.base = str(result, 'baseUrl')
    this.previousBase = this.base
    this.connected = flag(result, 'accessKeySet')
    this.topic = str(result, 'defaultTopicId')
    this.firstTopic = this.topic
    this.accessKey = ''
    this.inwitLoaded = true
  }

  private open(section: string): void {
    this.section = section
    if (section === 'AI 模型') this.providersVisited = true
    this.phase.clear()
    this.phase.loadError = ''
    if (section === '通知' && !this.channelLoaded) {
      this.phase.load(() => Promise.all([api.get('/notification-channels')]), (data: Obj[]) => {
        const channel = rows(data[0]).find((row: Obj) => str(row, 'type') === 'meow')
        if (channel) {
          this.channel = str(channel, 'id')
          this.nickname = str(obj(channel, 'config'), 'nickname')
          this.enabledChannel = flag(channel, 'enabled')
        }
        this.firstChannel = this.channelKey()
        this.channelLoaded = true
      })
    } else if (section === 'Inwit' && !this.inwitLoaded) {
      this.phase.load(() => Promise.all([api.get('/integrations/inwit')]),
        (data: Obj[]) => this.applyInwit(data[0]))
    }
  }

  private saveProfile(): void {
    this.phase.save(async () => {
      const limit = Number(this.limit)
      if (!Number.isInteger(limit) || limit < 1 || limit > 10000) throw new Error('每日模型调用额度应为 1 至 10000')
      if (!this.timezone.trim()) throw new Error('请填写所在时区')
      await api.patch('/auth/me', {
        timezone: this.timezone.trim(), weekStartsOn: this.start, dailyModelCallLimit: limit,
        convertArchiveOnComplete: this.archive
      })
      this.firstProfile = this.profileKey()
    })
  }

  private saveNotifications(): void {
    this.phase.save(async () => {
      const values = notificationPayload(this.notifications, this.cap, Object.keys(TIMES))
      await api.patch('/auth/me', { notifications: values })
      this.firstNotification = this.alertKey()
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
    })
  }

  private saveInwit(): void {
    this.phase.save(async () => {
      const address = this.base.trim()
      if (!/^https?:\/\/\S+$/i.test(address)) throw new Error('请检查 Inwit 服务地址')
      if (this.connected && this.previousBase !== address && !this.accessKey.trim()) {
        throw new Error('更换服务地址时请重新输入访问令牌')
      }
      const data: Obj = { baseUrl: address, defaultTopicId: this.topic || null }
      if (this.accessKey.trim()) data['accessKey'] = this.accessKey.trim()
      const result = await api.put('/integrations/inwit', data)
      if (address !== this.previousBase || this.accessKey.trim()) {
        this.topics = []
        this.tested = false
      }
      this.applyInwit(result)
    })
  }

  private testInwit(): void {
    this.phase.save(async () => {
      if (this.base.trim() !== this.previousBase || this.accessKey.trim()) throw new Error('请先保存连接参数')
      const result = await api.post('/integrations/inwit/test', {})
      this.topics = rows(result, 'topics')
      this.tested = true
    }, '连接成功')
  }

  @Builder
  Profile() {
    Heading({ label: '日期与清单' })
    Caption({ label: '时区' })
    InputLine({
      label: '例如 Asia/Shanghai',
      value: this.timezone,
      write: (v: string) => { this.timezone = v },
      limit: 64
    })
    Caption({ label: '每周开始于' })
    Row() {
      Action({ label: '周一', tap: () => { this.start = 1 }, active: this.start === 1 })
      Action({ label: '周日', tap: () => { this.start = 0 }, active: this.start === 0 })
    }
    Row({ space: 12 }) {
      Text('完成任务时归档对应的收集条目').fontColor($r('app.color.ink')).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.archive }).selectedColor($r('app.color.accent'))
        .onChange((v: boolean) => { this.archive = v })
    }.width('100%')
    Caption({ label: '每日后台模型调用上限，手动调用不计入' })
    InputLine({ label: '1 至 10000', value: this.limit, write: (v: string) => { this.limit = v }, limit: 5 })
    Row() {
      Action({ label: '保存偏好', tap: () => this.saveProfile(), active: true })
      Action({ label: '账号与设备', tap: () => this.go('account', '') })
    }
  }

  @Builder
  Notifications() {
    Heading({ label: '通知内容' })
    ForEach(Object.keys(NOTIFICATIONS), (key: string) => {
      Row({ space: 12 }) {
        Text(NOTIFICATIONS[key]).fontColor($r('app.color.ink')).fontSize(16).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: flag(this.notifications, key, true) })
          .selectedColor($r('app.color.accent')).onChange((v: boolean) => { this.notifications[key] = v })
      }.width('100%')
    })
    Heading({ label: '通知与工作时间' })
    Caption({ label: '按账号时区，24 小时制。免打扰时间可同时留空。' })
    ForEach(Object.keys(TIMES), (key: string) => {
      TimeChoice({
        label: TIMES[key], value: str(this.notifications, key), optional: key.startsWith('quietHours'),
        write: (v: string) => { this.notifications[key] = v }
      })
    })
    Caption({ label: '每日排程上限（分钟）' })
    InputLine({ label: '30 至 1440', value: this.cap, write: (v: string) => { this.cap = v }, limit: 4 })
    Action({ label: '保存通知设置', tap: () => this.saveNotifications(), active: true })
    if (this.channelLoaded) {
      Row() {
        Heading({ label: '喵提醒' })
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.enabledChannel }).selectedColor($r('app.color.accent'))
          .onChange((v: boolean) => { this.enabledChannel = v })
      }.width('100%')
      InputLine({ label: '喵提醒昵称', value: this.nickname, write: (v: string) => { this.nickname = v }, limit: 64 })
      Row() {
        Action({ label: '保存渠道', tap: () => this.saveChannel(), active: true })
        if (this.channel) {
          Action({
            label: '测试渠道',
            tap: () => {
              this.phase.save(async () => { await api.post('/notification-channels/' + this.channel + '/test') }, '测试已发送')
            }
          })
        }
      }
    }
  }

  @Builder
  Inwit() {
    Heading({ label: '导出到 Inwit' })
    Caption({ label: '服务地址' })
    InputLine({
      label: 'https://inwit.aimo.plus',
      value: this.base,
      write: (v: string) => { this.base = v },
      limit: 512
    })
    Caption({ label: this.connected ? '访问令牌已配置，留空保持不变' : '访问令牌' })
    TextInput({ text: this.accessKey, placeholder: 'Inwit 访问令牌' }).type(InputType.Password)
      .backgroundColor($r('app.color.mutedSurface')).fontColor($r('app.color.ink'))
      .borderRadius(12).onChange((v: string) => { this.accessKey = v })
    if (this.tested) {
      Caption({ label: this.topics.length ? '默认主题' : '当前账号没有可选主题' })
      Flex({ wrap: FlexWrap.Wrap }) {
        Action({ label: '不指定', tap: () => { this.topic = '' }, active: !this.topic })
        ForEach(this.topics, (row: Obj) => {
          Action({
            label: str(row, 'title'),
            tap: () => { this.topic = str(row, 'id') },
            active: this.topic === str(row, 'id')
          })
        })
      }
    } else {
      Caption({ label: '保存后测试连接以选择默认主题。' })
    }
    Flex({ wrap: FlexWrap.Wrap }) {
      Action({ label: '保存连接', tap: () => this.saveInwit(), active: true })
      if (this.connected) {
        Action({ label: '测试连接', tap: () => this.testInwit() })
      }
    }
  }

  build() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(['偏好', '通知', 'AI 模型', 'Inwit'], (section: string) => {
          Action({ label: section, tap: () => this.open(section), active: this.section === section })
        })
      }.padding({ top: 10, left: 14, right: 10 }).enabled(!this.phase.saving && !this.phase.loading)
      Feedback({ phase: this.phase, retry: () => this.open(this.section) })
      if (this.providersVisited) {
        Column() {
          Providers({ track: (dirty: () => boolean) => { this.providerDirty = dirty } })
        }.layoutWeight(1).width('100%').visibility(this.section === 'AI 模型' ? Visibility.Visible : Visibility.None)
      }
      if (this.section !== 'AI 模型') {
        Scroll() {
          Column({ space: 14 }) {
            if (this.section === '偏好') {
              this.Profile()
            } else if (this.section === '通知') {
              this.Notifications()
            } else if (this.inwitLoaded) {
              this.Inwit()
            }
          }.width('100%').constraintSize({ maxWidth: 640 }).alignItems(HorizontalAlign.Start)
            .padding(16).enabled(!this.phase.saving)
        }.layoutWeight(1).width('100%').align(Alignment.Top)
      }
    }.height('100%').width('100%')
  }
}
