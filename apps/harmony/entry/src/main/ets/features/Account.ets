import { checkUpdates } from '../core/Store'
import { PrivacyLinks } from './Privacy'
import { guard } from '../core/Guard'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { common, bundleManager } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { device } from '../core/Device'
import { Obj, str, flag, obj } from '../core/Json'
import { qrTicket, titles } from '../core/Workspace'
import { checklist, labels } from './Welcome'
import { CalendarStatus, confirmWebLogin } from './AccountFlow'
import { CalendarImport } from './personal/CalendarImport'

const destinations = ['threads', 'habits', 'days', 'energy', 'activity', 'memory', 'settings']
const icons: Resource[] = [$r('sys.symbol.flag'), $r('sys.symbol.checkmark_circle'), $r('sys.symbol.calendar'),
  $r('sys.symbol.bolt'), $r('sys.symbol.waveform'), $r('sys.symbol.rectangle_stack'), $r('sys.symbol.gearshape')]
const themes = ['system', 'light', 'dark']
const themeNames = ['跟随系统', '浅色', '深色']

@Component
export struct Account {
  @Prop route: string
  @Prop compact: boolean = false
  @Prop @Watch('update') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private profile: Obj = {}
  @State private name: string = ''
  @State private failed: boolean = false
  @State private message: string = ''
  @State private busy: boolean = false
  @State private version: string = ''
  @State private mode: string = 'system'
  @State private calendar: CalendarStatus = new CalendarStatus()
  @State private notices: boolean = false
  @State private blocked: boolean = false
  private checkedNotices: number = 0
  private triedNotices: boolean = false
  @State private calendarInfo: string = ''
  private calendarCheck: number = 0
  private supportsCalendarSync: boolean = false
  private calendarAttempted: boolean = false
  private active: boolean = false
  private originalName: string = ''

  aboutToAppear(): void {
    this.active = true
    this.supportsCalendarSync = this.route === 'account' && device.calendarAvailable()
    this.update()
    this.name = str(api.user, 'displayName')
    this.originalName = this.name
    if (this.route === 'account') guard.set('account', '', () => this.allowLeave())
    try {
      this.version = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName
    } catch {}
    this.mode = device.mode()
    this.notices = device.enabled('notifications')
    if (this.supportsCalendarSync) {
      device.onCalendar = (s: string) => {
        this.calendarInfo = s
        this.checkCalendar()
      }
    }
  }

  aboutToDisappear(): void {
    this.active = false
    this.calendarCheck++
    this.checkedNotices++
    if (this.route === 'account') {
      if (this.supportsCalendarSync) device.onCalendar = () => {}
      guard.clear('account', '')
    }
  }

  private update(): void {
    if (str(this.profile, 'avatarUrl') !== str(api.user, 'avatarUrl')) this.failed = false
    this.profile = api.user
    if (this.supportsCalendarSync) this.checkCalendar()
    if (this.route === 'account') this.readNotifications()
  }

  private async checkCalendar(): Promise<void> {
    const request = ++this.calendarCheck
    const granted = await device.calendarGranted().catch(() => false)
    if (request !== this.calendarCheck || !this.active) return
    this.calendar = new CalendarStatus(device.enabled('calendar'), granted, this.calendarAttempted)
    if (this.calendar.blocked) this.calendarInfo = ''
  }

  private async run(work: () => Promise<void>): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.message = ''
    try {
      await work()
      this.update()
    } catch (e) {
      this.message = (e as Error).message || '操作未完成，请重试'
    } finally {
      this.busy = false
    }
  }

  private async avatar(): Promise<void> {
    const upload = await api.pickImage()
    await api.post('/uploads/' + str(upload, 'id') + '/bind', { ownerType: 'user', ownerId: str(api.user, 'id') })
    await api.patch('/auth/me', { avatarAttachmentId: str(upload, 'id') })
  }

  private async allowLeave(): Promise<boolean> {
    if (this.busy) return false
    if (this.name.trim() === this.originalName) return true
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '昵称修改尚未保存', message: '离开后会保留原昵称。',
        primaryButton: { value: '继续编辑', action: () => resolve(false) },
        secondaryButton: { value: '放弃修改', action: () => resolve(true) },
        cancel: () => resolve(false)
      })
    })
  }

  private async saveName(): Promise<void> {
    await api.patch('/auth/me', { displayName: this.name.trim() })
    this.name = str(api.user, 'displayName')
    this.originalName = this.name
    this.message = '昵称已保存'
  }

  private async changeCalendar(enabled: boolean, recover: boolean = false): Promise<void> {
    if (this.busy || !this.supportsCalendarSync) return
    const owner = str(api.user, 'id')
    this.calendarCheck++
    this.calendarAttempted = enabled
    this.calendarInfo = ''
    if (!recover) this.calendar = new CalendarStatus(enabled, true)
    await this.run(async () => {
      if (recover && !(await device.requestCalendarSettings())) return
      if (!this.active || owner !== str(api.user, 'id')) return
      await device.useCalendar(enabled)
    })
    await this.checkCalendar()
  }

  private async readNotifications(): Promise<void> {
    const serial = ++this.checkedNotices
    const allowed = await device.notificationsAllowed().catch(() => false)
    if (!this.active || serial !== this.checkedNotices) return
    const preferred = device.enabled('notifications')
    if (!this.busy) this.notices = preferred
    this.blocked = !allowed && (preferred || this.triedNotices)
  }

  private async changeNotifications(enabled: boolean): Promise<void> {
    if (this.busy) return
    this.triedNotices = enabled
    this.notices = enabled
    await this.run(() => device.notifications(enabled))
    this.notices = device.enabled('notifications')
    await this.readNotifications()
  }

  private async checkUpdate(): Promise<void> {
    this.message = await checkUpdates(this.getUIContext().getHostContext() as common.UIAbilityContext, true)
  }

  private async scan(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    const owner = str(this.profile, 'id')
    let result: scanBarcode.ScanResult
    try {
      result = await scanBarcode.startScanForResult(context, { scanTypes: [scanCore.ScanType.QR_CODE] })
    } catch {
      throw new Error('扫码已取消或当前设备无法使用扫码服务')
    }
    if (str(api.user, 'id') !== owner) return
    const ticket = qrTicket(result.originalValue)
    if (!ticket) throw new Error('这不是 Vital 登录二维码')
    this.message = await confirmWebLogin(
      async (path: string) => str(await api.post(path, ticket), 'status'),
      (step: string) => this.askLogin(step),
      () => this.active && str(api.user, 'id') === owner)
  }

  private askLogin(step: string): Promise<boolean> {
    const scanning = step === 'scan'
    const retry = step === 'confirm'
    const detail = '确认后，这台电脑将使用 ' + str(this.profile, 'email') + ' 登录。请确保二维码来自自己的电脑。'
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: scanning ? '未能连接扫码服务' : retry ? '尚未收到登录结果' : '登录网页版？',
        message: scanning ? '网络恢复后可以重试本次扫码。' :
          (retry ? '请先查看网页，若尚未登录可重试确认。' : '') + detail,
        primaryButton: { value: '取消', action: () => resolve(false) },
        secondaryButton: { value: scanning ? '重试' : retry ? '重试确认' : '确认登录', action: () => resolve(true) },
        cancel: () => resolve(false)
      })
    })
  }

  private logout(): void {
    const owner = str(api.user, 'id')
    this.getUIContext().showAlertDialog({
      title: '退出 Vital？', message: '本机登录信息将被清除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '退出', action: () => {
        this.run(async () => {
          if (!this.active || owner !== str(api.user, 'id')) return
          await device.detachNotifications()
          if (owner === str(api.user, 'id')) await api.logout()
        })
      } }
    })
  }

  private checklistVisible(): boolean {
    const state = obj(this.profile, 'onboarding')
    return !flag(state, 'dismissed') && checklist.some((k: string) => !flag(state, k))
  }

  @Builder
  profileRow() {
    Row({ space: 14 }) {
      if (!this.failed && str(this.profile, 'avatarUrl').startsWith('https://')) {
        Image(str(this.profile, 'avatarUrl')).width(54).height(54).borderRadius(27)
          .objectFit(ImageFit.Cover).onError(() => { this.failed = true })
      } else {
        Text(str(this.profile, 'displayName', 'V').slice(0, 1)).height(54).width(54)
          .backgroundColor($r('app.color.accentSoft')).fontSize(22).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.deep')).borderRadius(27).textAlign(TextAlign.Center)
      }
      Column({ space: 5 }) {
        Text(str(this.profile, 'displayName')).fontSize(19).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.route === 'me' ? '账号、外观与设备' : str(this.profile, 'email')).fontSize(13)
          .fontColor($r('app.color.muted')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      SymbolGlyph(this.route === 'me' ? $r('sys.symbol.chevron_right') : $r('sys.symbol.square_and_pencil'))
        .fontColor([$r('app.color.accent')]).fontSize(18)
    }.padding(16).width('100%').backgroundColor($r('app.color.elevated')).borderRadius(19)
      .accessibilityGroup(true).accessibilityText(str(this.profile, 'displayName') +
        (this.route === 'me' ? '，账号与设备' : '，更换头像')).focusable(true)
      .onClick(() => { if (this.route === 'me') this.go('account', ''); else this.run(() => this.avatar()) })
  }

  @Builder
  destination(icon: Resource, label: string, route: string, id: string = '') {
    Row({ space: 14 }) {
      SymbolGlyph(icon).fontSize(21).fontColor([$r('app.color.accent')])
      Text(label).layoutWeight(1).fontSize(16).fontColor($r('app.color.ink'))
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.subtle')])
    }.constraintSize({ minHeight: 56 }).padding({ left: 18, right: 16, top: 8, bottom: 8 }).width('100%')
      .focusable(true).accessibilityGroup(true).accessibilityText(label).onClick(() => this.go(route, id))
  }

  @Builder
  menu() {
    Button('扫码登录网页版').width('100%').height(44).fontColor($r('app.color.deep'))
      .backgroundColor($r('app.color.accentSoft')).onClick(() => { this.run(() => this.scan()) })
    if (this.checklistVisible()) {
      Column({ space: 6 }) {
        Row() {
          Text('开始使用').fontColor($r('app.color.ink')).fontWeight(FontWeight.Bold)
          Blank()
          Button('完成引导').fontSize(13).backgroundColor(Color.Transparent).fontColor($r('app.color.accent'))
            .onClick(() => { this.run(async () => { await api.patch('/auth/onboarding', { dismissed: true }) }) })
        }.width('100%')
        ForEach(checklist, (key: string, i: number) => {
          Row({ space: 12 }) {
            SymbolGlyph(flag(obj(this.profile, 'onboarding'), key) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
              .fontSize(17).fontColor([$r('app.color.accent')])
            Text(labels[i]).fontSize(15).fontColor($r('app.color.ink'))
          }.constraintSize({ minHeight: 48 }).width('100%').onClick(() => this.go(['today', 'today', 'inbox', 'reports', 'reports'][i], key === 'openedWeekly' ? 'weekly' : ''))
        })
      }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(19).padding(16)
    }
    Column() {
      ForEach(destinations.slice(0, 6), (dest: string, i: number) => {
        this.destination(icons[i], titles[dest], dest)
      })
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(20)
    Column() {
      this.destination(icons[6], '偏好与服务', 'settings')
      this.destination($r('sys.symbol.bell'), '提醒与通知', 'settings', 'notifications')
      this.destination($r('sys.symbol.wand_and_stars'), '模型配置', 'settings', 'llm')
      this.destination($r('sys.symbol.link'), 'Inwit', 'settings', 'inwit')
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(20)
  }

  @Builder
  section(title: string) {
    Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
      .padding({ top: 8, left: 14, right: 12 })
  }

  @Builder
  settingSwitch(label: string, desc: string, calendar: boolean) {
    Row({ space: 14 }) {
      Column({ space: 5 }) {
        Text(label).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Text(desc).fontSize(13).lineHeight(20).fontColor($r('app.color.muted'))
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: calendar ? this.calendar.active : this.notices })
        .selectedColor($r('app.color.accent')).accessibilityText(label)
        .onChange((value: boolean) => {
          if (calendar) this.changeCalendar(value)
          else this.changeNotifications(value)
        })
    }.width('100%').padding(16).constraintSize({ minHeight: 64 })
  }

  @Builder
  calendarSettings() {
    if (this.supportsCalendarSync) {
      this.settingSwitch('同步系统日历', '前台每 30 秒读取未来八天的日程标题和时间，同步为待办。关闭后保留已有任务。', true)
      if (this.calendar.blocked) {
        Column({ space: 8 }) {
          Text(this.calendar.paused ? '日历权限已关闭，同步已暂停。恢复权限后将继续同步。' : '需要日历读取权限才能开始同步。')
            .fontSize(14).lineHeight(21).fontColor($r('app.color.muted')).width('100%')
          Button('授权并同步日历').width('100%').height(46).fontColor($r('app.color.deep'))
            .backgroundColor($r('app.color.accentSoft')).onClick(() => { this.changeCalendar(true, true) })
          if (this.calendar.paused) {
            Button('停止日历同步').width('100%').height(46).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.mutedSurface')).onClick(() => { this.changeCalendar(false) })
          }
        }.width('100%').padding({ left: 16, right: 16, bottom: 12 })
      } else if (this.calendarInfo) {
        Text(this.calendarInfo).fontSize(13).fontColor($r('app.color.deep')).width('100%')
          .padding({ left: 16, right: 16, bottom: 12 })
      }
    }
    Column() {
      CalendarImport()
    }.width('100%').padding(16)
  }

  @Builder
  settings() {
    Row({ space: 10 }) {
      TextInput({ text: this.name, placeholder: '昵称' }).maxLength(50).onChange((v: string) => { this.name = v })
        .accessibilityText('昵称').height(48).backgroundColor($r('app.color.elevated'))
        .fontColor($r('app.color.ink')).layoutWeight(1)
      Button('保存').height(46).backgroundColor($r('app.color.accent')).fontColor($r('app.color.onAccent'))
        .enabled(!!this.name.trim() && this.name.trim() !== str(this.profile, 'displayName'))
        .onClick(() => { this.run(() => this.saveName()) })
    }.width('100%')
    this.section('外观')
    Row({ space: 4 }) {
      ForEach(themes, (theme: string, i: number) => {
        Button(themeNames[i]).fontSize(14).layoutWeight(1).height(44).padding(2)
          .fontColor(this.mode === theme ? $r('app.color.deep') : $r('app.color.muted'))
          .backgroundColor(this.mode === theme ? $r('app.color.elevated') : Color.Transparent)
          .fontWeight(this.mode === theme ? FontWeight.Bold : FontWeight.Medium)
          .accessibilitySelected(this.mode === theme)
          .onClick(() => { this.run(async () => { device.setMode(theme); this.mode = theme }) })
      })
    }.width('100%').padding(4).borderRadius(26).backgroundColor($r('app.color.mutedSurface'))
    this.section('隐私与支持')
    PrivacyLinks({ placement: 'account' })
    this.section('此设备')
    Column() {
      this.settingSwitch('本机推送', this.blocked ? '系统通知权限已关闭，暂时无法收到提醒。' :
        '允许接收任务与日子提醒。桌面角标显示今天的待办数量。', false)
      if (this.blocked) {
        Button('管理系统通知').height(46).fontColor($r('app.color.deep'))
          .backgroundColor($r('app.color.accentSoft')).margin({ bottom: 14 })
          .onClick(() => { this.run(() => device.openNotificationSettings()) })
      }
      Divider().color($r('app.color.line')).width('90%')
      this.calendarSettings()
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(20)
    this.section('关于 Vital')
    Row({ space: 12 }) {
      Text('检查更新').fontColor($r('app.color.ink')).fontSize(16).layoutWeight(1)
      Text(this.version ? 'v' + this.version : '应用市场').fontColor($r('app.color.muted')).fontSize(14)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([$r('app.color.subtle')]).fontSize(14)
    }.padding(16).width('100%').constraintSize({ minHeight: 56 }).backgroundColor($r('app.color.elevated'))
      .borderRadius(20).focusable(true).accessibilityGroup(true).accessibilityText('检查应用市场更新')
      .onClick(() => { this.run(() => this.checkUpdate()) })
    Button('退出登录').fontColor($r('app.color.danger')).backgroundColor($r('app.color.elevated'))
      .width('100%').height(48).margin({ top: 14 }).onClick(() => this.logout())
  }

  build() {
    Column() {
      if (this.message) {
        Text(this.message).fontColor($r('app.color.deep')).fontSize(14).padding(12).width('100%')
          .backgroundColor($r('app.color.accentSoft')).onClick(() => { this.message = '' })
      }
      Scroll() {
        Column({ space: 14 }) {
          this.profileRow()
          if (this.busy) {
            LoadingProgress().width(28).height(28).color($r('app.color.accent'))
          }
          if (this.route === 'me') {
            this.menu()
          } else {
            this.settings()
          }
          Text('Vital  ·  HarmonyOS  ' + this.version).fontSize(12).fontColor($r('app.color.subtle')).width('100%').textAlign(TextAlign.Center)
        }.width('100%').constraintSize({ maxWidth: 680 })
          .padding({ top: 10, bottom: this.compact && this.route === 'me' ? 88 : 24, left: 16, right: 16 })
          .alignItems(HorizontalAlign.Start).enabled(!this.busy)
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
    }.height('100%').width('100%')
  }
}
