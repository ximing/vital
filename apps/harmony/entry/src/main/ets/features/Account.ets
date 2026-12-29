import { VScroll } from '../design/Scrolling'
import { VRadius, VSize, VSpace, VType } from '../design/Tokens'
import { VAction, VSegment } from '../design/Controls'
import { VAvatar, VMenuRow } from '../design/Rows'
import { vToast } from '../design/Feedback'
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
  @Prop pageKey: number = 0
  @Prop route: string
  @Prop @Watch('update') revision: number
  go: (route: string, id: string) => void = () => {}
  @State private profile: Obj = {}
  @State private name: string = ''
  @State private message: string = ''
  @State private savingName: boolean = false
  @State private uploadingAvatar: boolean = false
  @State private avatarProgress: number = -1
  @State private checkingUpdate: boolean = false
  @State private togglingPush: boolean = false
  @State private togglingCalendar: boolean = false
  @State private scanning: boolean = false
  @State private scanSheetOpen: boolean = false
  @State private scanStep: string = ''
  @State private scanSubmitting: boolean = false
  @State private dismissingOnboarding: boolean = false
  @State private loggingOut: boolean = false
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
  private scanResolve: ((ok: boolean) => void) | null = null

  aboutToAppear(): void {
    this.active = true
    this.supportsCalendarSync = this.route === 'account' && device.calendarAvailable()
    this.update()
    this.name = str(api.user, 'displayName')
    this.originalName = this.name
    if (this.route === 'account') guard.set('account', '', () => this.allowLeave(), undefined, this.pageKey)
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
    this.resolveScanSheet(false)
    this.calendarCheck++
    this.checkedNotices++
    if (this.route === 'account') {
      if (this.supportsCalendarSync) device.onCalendar = () => {}
      guard.clear('account', '', this.pageKey)
    }
  }

  private update(): void {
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

  private async runTask(busy: () => boolean, setBusy: (value: boolean) => void, work: () => Promise<void>): Promise<void> {
    if (busy()) return
    setBusy(true)
    this.message = ''
    try {
      await work()
      if (this.active) this.update()
    } catch (e) {
      if (this.active) {
        const msg = (e as Error).message || '操作未完成，请重试'
        this.message = ''
        vToast.error(msg)
      }
    } finally {
      if (this.active) setBusy(false)
    }
  }

  private async avatar(): Promise<void> {
    this.avatarProgress = 0
    try {
      const upload: Obj | null = await api.pickImage({
        square: true,
        onProgress: (pct: number) => {
          if (this.active) this.avatarProgress = pct
        }
      })
      if (!upload) return
      if (this.active) this.avatarProgress = 100
      await api.post('/uploads/' + str(upload, 'id') + '/bind', { ownerType: 'user', ownerId: str(api.user, 'id') })
      await api.patch('/auth/me', { avatarAttachmentId: str(upload, 'id') })
      if (this.active) vToast.success('头像已更新')
    } finally {
      if (this.active) this.avatarProgress = -1
    }
  }

  private async allowLeave(): Promise<boolean> {
    if (this.savingName || this.loggingOut) return false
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
    vToast.success('昵称已保存')
  }

  private async changeCalendar(enabled: boolean, recover: boolean = false): Promise<void> {
    if (this.togglingCalendar || !this.supportsCalendarSync) return
    const owner = str(api.user, 'id')
    this.calendarCheck++
    this.calendarAttempted = enabled
    this.calendarInfo = ''
    if (!recover) this.calendar = new CalendarStatus(enabled, true)
    await this.runTask(() => this.togglingCalendar, (v: boolean) => { this.togglingCalendar = v }, async () => {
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
    if (!this.togglingPush) this.notices = preferred
    this.blocked = !allowed && (preferred || this.triedNotices)
  }

  private async changeNotifications(enabled: boolean): Promise<void> {
    if (this.togglingPush) return
    this.triedNotices = enabled
    this.notices = enabled
    let failed = false
    await this.runTask(() => this.togglingPush, (v: boolean) => { this.togglingPush = v }, async () => {
      try {
        await device.notifications(enabled)
      } catch (err) {
        failed = true
        throw err as Error
      }
    })
    this.notices = device.enabled('notifications')
    await this.readNotifications()
    if (!failed && this.active) {
      if (this.blocked && enabled) {
        vToast.error('系统通知权限已关闭，请前往系统设置开启')
      } else {
        vToast.success(this.notices ? '已开启本机推送' : '已关闭本机推送')
      }
    }
  }

  private async checkUpdate(): Promise<void> {
    const result = await checkUpdates(this.getUIContext().getHostContext() as common.UIAbilityContext, true)
    if (this.active && result) vToast.success(result)
  }

  private resolveScanSheet(confirmed: boolean): void {
    const resolver = this.scanResolve
    this.scanResolve = null
    if (!confirmed) {
      this.scanSheetOpen = false
      this.scanSubmitting = false
    }
    if (resolver) resolver(confirmed)
  }

  private closeScanSheet(): void {
    this.scanResolve = null
    this.scanSheetOpen = false
    this.scanSubmitting = false
    this.scanStep = ''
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
    try {
      const outcome = await confirmWebLogin(
        async (path: string) => {
          if (this.active && this.scanSheetOpen) this.scanSubmitting = true
          try {
            return str(await api.post(path, ticket), 'status')
          } finally {
            if (this.active) this.scanSubmitting = false
          }
        },
        (step: string) => this.askLogin(step),
        () => this.active && str(api.user, 'id') === owner)
      if (this.active && outcome) {
        vToast.success(outcome)
      }
    } finally {
      if (this.active) this.closeScanSheet()
    }
  }

  private askLogin(step: string): Promise<boolean> {
    return new Promise<boolean>((resolve) => {
      this.scanStep = step
      this.scanSubmitting = false
      this.scanResolve = resolve
      this.scanSheetOpen = true
    })
  }

  private logout(): void {
    if (this.loggingOut) return
    const owner = str(api.user, 'id')
    this.getUIContext().showAlertDialog({
      title: '退出 Vital？', message: '本机登录信息将被清除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '退出', action: () => {
        this.runTask(() => this.loggingOut, (v: boolean) => { this.loggingOut = v }, async () => {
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
  scanConfirmSheet() {
    Column({ space: VSpace.md }) {
      Row({ space: VSpace.sm }) {
        SymbolGlyph($r('sys.symbol.qrcode')).fontSize(VSize.icon).fontColor([$r('app.color.accent')])
        Text(this.scanStep === 'scan' ? '未能连接扫码服务' :
          this.scanStep === 'confirm' ? '尚未收到登录结果' : '确认登录网页版')
          .fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
      }.width('100%')
      Text(this.scanStep === 'scan' ? '网络恢复后可以重试本次扫码。' :
        (this.scanStep === 'confirm' ? '请先查看网页，若尚未登录可重试确认。' : '') +
        '确认后，这台电脑将使用以下账号登录 Vital 网页版。请确保二维码来自自己的电脑。')
        .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted')).width('100%')
      Row({ space: VSpace.md }) {
        VAvatar({ name: str(this.profile, 'displayName'), url: str(this.profile, 'avatarUrl') })
        Column({ space: 3 }) {
          Text(str(this.profile, 'displayName')).fontSize(VType.body).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(str(this.profile, 'email')).fontSize(VType.control).fontColor($r('app.color.muted'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').padding(VSpace.md).borderRadius(VRadius.field)
        .backgroundColor($r('app.color.secondarySurface'))
      if (this.scanSubmitting) {
        Row({ space: VSpace.sm }) {
          LoadingProgress().width(18).height(18).color($r('app.color.accent'))
          Text('正在与网页端同步登录状态…').fontSize(VType.control).fontColor($r('app.color.muted'))
        }.width('100%').justifyContent(FlexAlign.Center)
      }
      Column({ space: VSpace.sm }) {
        VAction({
          label: this.scanSubmitting ? '确认中…' :
            (this.scanStep === 'scan' ? '重试' : this.scanStep === 'confirm' ? '重试确认' : '确认登录'),
          mode: 'primary',
          fill: true,
          disabled: this.scanSubmitting,
          tap: () => this.resolveScanSheet(true)
        })
        VAction({
          label: '取消',
          mode: 'secondary',
          fill: true,
          disabled: this.scanSubmitting,
          tap: () => this.resolveScanSheet(false)
        })
      }.width('100%').padding({ top: VSpace.xs })
    }.width('100%').padding({ left: VSpace.xl, right: VSpace.xl, top: VSpace.md, bottom: VSpace.xxl })
      .alignItems(HorizontalAlign.Start)
  }

  @Builder
  profileRow() {
    Row({ space: VSpace.md }) {
      VAvatar({ name: str(this.profile, 'displayName'), url: str(this.profile, 'avatarUrl') })
      Column({ space: 5 }) {
        Text(str(this.profile, 'displayName')).fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.route === 'me' ? '账号、外观与设备' :
          (this.uploadingAvatar ? ('正在上传头像 ' + Math.max(0, this.avatarProgress) + '%') : str(this.profile, 'email')))
          .fontSize(VType.control)
          .fontColor(this.route !== 'me' && this.uploadingAvatar ? $r('app.color.deep') : $r('app.color.muted'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.route !== 'me' && this.uploadingAvatar && this.avatarProgress >= 0) {
          Stack({ alignContent: Alignment.Start }) {
            Row().height(3).width('100%').borderRadius(2).backgroundColor($r('app.color.mutedSurface'))
            Row().height(3).width(Math.min(100, Math.max(4, this.avatarProgress)) + '%')
              .borderRadius(2).backgroundColor($r('app.color.accent'))
          }.width('100%').margin({ top: 2 })
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.route !== 'me' && this.uploadingAvatar) {
        LoadingProgress().width(VSize.icon).height(VSize.icon).color($r('app.color.accent'))
      } else {
        SymbolGlyph(this.route === 'me' ? $r('sys.symbol.chevron_right') : $r('sys.symbol.square_and_pencil'))
          .fontColor([$r('app.color.subtle')]).fontSize(this.route === 'me' ? VType.caption : VSize.icon)
      }
    }.padding(VSpace.lg).width('100%')
      .accessibilityGroup(true).accessibilityText(str(this.profile, 'displayName') +
        (this.route === 'me' ? '，账号与设备' : '，更换头像')).focusable(true)
      .onClick(() => {
        if (this.route === 'me') this.go('account', '')
        else this.runTask(() => this.uploadingAvatar, (v: boolean) => { this.uploadingAvatar = v }, () => this.avatar())
      })
  }

  @Builder
  destination(icon: Resource, label: string, route: string, id: string = '') {
    VMenuRow({ glyph: icon, label: label, tap: () => this.go(route, id) })
  }

  @Builder
  menu() {
    if (this.checklistVisible()) {
      Column({ space: 6 }) {
        Row() {
          Text('开始使用').fontColor($r('app.color.ink')).fontSize(VType.body).fontWeight(FontWeight.Medium)
          Blank()
          VAction({ label: '完成引导', mode: 'plain', disabled: this.dismissingOnboarding,
            tap: () => {
              this.runTask(() => this.dismissingOnboarding, (v: boolean) => { this.dismissingOnboarding = v },
                async () => { await api.patch('/auth/onboarding', { dismissed: true }) })
            } })
        }.width('100%')
        ForEach(checklist, (key: string, i: number) => {
          Row({ space: 12 }) {
            SymbolGlyph(flag(obj(this.profile, 'onboarding'), key) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
              .fontSize(VSize.icon)
              .fontColor([flag(obj(this.profile, 'onboarding'), key) ? $r('app.color.accent') : $r('app.color.subtle')])
            Text(labels[i]).fontSize(VType.body)
              .fontColor(flag(obj(this.profile, 'onboarding'), key) ? $r('app.color.muted') : $r('app.color.ink'))
              .decoration({ type: flag(obj(this.profile, 'onboarding'), key) ? TextDecorationType.LineThrough : TextDecorationType.None })
          }.constraintSize({ minHeight: VSize.hit }).width('100%').focusable(true).accessibilityGroup(true)
            .accessibilityText(labels[i] + (flag(obj(this.profile, 'onboarding'), key) ? '，已完成' : '，未完成'))
            .onClick(() => {
              if (key === 'openedWeekly' && !flag(obj(this.profile, 'onboarding'), 'openedWeekly')) {
                api.patch('/auth/onboarding', { openedWeekly: true }).catch(() => {})
              }
              this.go(['today', 'today', 'inbox', 'reports', 'reports'][i], key === 'openedWeekly' ? 'weekly' : '')
            })
        }, (key: string) => key + ':' + String(flag(obj(this.profile, 'onboarding'), key)))
      }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel).padding(VSpace.lg)
    }
    Column() {
      ForEach(destinations.slice(0, 6), (dest: string, i: number) => {
        this.destination(icons[i], titles[dest], dest)
      }, (dest: string) => dest)
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel)
    Column() {
      this.destination(icons[6], '偏好与服务', 'settings')
      this.destination($r('sys.symbol.bell'), '提醒与通知', 'settings', 'notifications')
      this.destination($r('sys.symbol.wand_and_stars'), '模型配置', 'settings', 'llm')
      this.destination($r('sys.symbol.link'), 'Inwit', 'settings', 'inwit')
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel)
  }

  @Builder
  section(title: string) {
    Text(title).fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
      .padding({ top: VSpace.sm, left: VSpace.xs })
  }

  @Builder
  settingSwitch(label: string, desc: string, calendar: boolean) {
    Row({ space: 14 }) {
      Column({ space: 5 }) {
        Text(label).fontSize(VType.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Text(desc).fontSize(VType.control).lineHeight('20fp').fontColor($r('app.color.muted'))
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: calendar ? this.calendar.active : this.notices })
        .selectedColor($r('app.color.accent')).accessibilityText(label)
        .enabled(calendar ? !this.togglingCalendar : !this.togglingPush)
        .onChange((value: boolean) => {
          if (calendar) this.changeCalendar(value)
          else this.changeNotifications(value)
        })
    }.width('100%').padding({ top: VSpace.md, bottom: VSpace.md, left: VSpace.lg, right: VSpace.md })
      .constraintSize({ minHeight: VSize.hit })
  }

  @Builder
  calendarSettings() {
    if (this.supportsCalendarSync) {
      this.settingSwitch('同步系统日历', '前台每 30 秒读取未来八天的日程标题和时间，同步为待办。关闭后保留已有任务。', true)
      if (this.calendar.blocked) {
        Column({ space: 8 }) {
          Text(this.calendar.paused ? '日历权限已关闭，同步已暂停。恢复权限后将继续同步。' : '需要日历读取权限才能开始同步。')
            .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted')).width('100%')
          VAction({ label: '授权并同步日历', mode: 'primary', disabled: this.togglingCalendar,
            tap: () => this.changeCalendar(true, true) })
          if (this.calendar.paused) {
            VAction({ label: '停止日历同步', disabled: this.togglingCalendar,
              tap: () => this.changeCalendar(false) })
          }
        }.width('100%').padding({ left: 16, right: 16, bottom: 12 })
      } else if (this.calendarInfo) {
        Text(this.calendarInfo).fontSize(VType.control).fontColor($r('app.color.deep')).width('100%')
          .padding({ left: 16, right: 16, bottom: 12 })
      }
    }
    Column() {
      CalendarImport()
    }.width('100%').padding(VSpace.lg)
  }

  @Builder
  settings() {
    Row({ space: 10 }) {
      TextInput({ text: this.name, placeholder: '昵称' }).maxLength(50).onChange((v: string) => { this.name = v })
        .accessibilityText('昵称').height(VSize.field).backgroundColor($r('app.color.surface'))
        .fontSize(VType.body).fontColor($r('app.color.ink')).borderRadius(VRadius.field).layoutWeight(1)
        .enabled(!this.savingName)
      VAction({ label: this.savingName ? '保存中…' : '保存', mode: 'primary',
        disabled: this.savingName || !this.name.trim() || this.name.trim() === str(this.profile, 'displayName'),
        tap: () => { this.runTask(() => this.savingName, (v: boolean) => { this.savingName = v }, () => this.saveName()) } })
    }.width('100%')
    this.section('外观')
    VSegment({ labels: themeNames, selected: themes.indexOf(this.mode), select: (i: number) => {
      try {
        device.setMode(themes[i])
        this.mode = themes[i]
      } catch (e) {
        vToast.error((e as Error).message || '外观切换失败，请重试')
      }
    } })
    this.section('隐私与支持')
    PrivacyLinks({ placement: 'account' })
    this.section('此设备')
    Column() {
      this.settingSwitch('本机推送', this.blocked ? '系统通知权限已关闭，暂时无法收到提醒。' :
        '允许接收任务与日子提醒。桌面角标显示今天的待办数量。', false)
      if (this.blocked) {
        VAction({ label: '管理系统通知', mode: 'plain', disabled: this.togglingPush,
          tap: () => {
            this.runTask(() => this.togglingPush, (v: boolean) => { this.togglingPush = v },
              () => device.openNotificationSettings())
          } })
      }
      Divider().color($r('app.color.line')).width('90%')
      this.calendarSettings()
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel)
    this.section('关于 Vital')
    Column() {
      VMenuRow({ glyph: $r('sys.symbol.arrow_clockwise'), label: '检查更新',
        hint: this.checkingUpdate ? '检查中…' : (this.version ? 'v' + this.version : '应用市场'),
        tap: () => {
          this.runTask(() => this.checkingUpdate, (v: boolean) => { this.checkingUpdate = v }, () => this.checkUpdate())
        } })
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel)
    VAction({ label: this.loggingOut ? '退出中…' : '退出登录', fill: true, danger: true,
      disabled: this.loggingOut, tap: () => this.logout() })
  }

  build() {
    Column() {
      if (this.message) {
        Text(this.message).fontColor($r('app.color.deep')).fontSize(VType.label).padding(12).width('100%')
          .backgroundColor($r('app.color.accentSoft')).onClick(() => { this.message = '' })
      }
      Scroll() {
        Column({ space: VSpace.md }) {
          Column() {
            this.profileRow()
            if (this.route === 'me') {
              Divider().width('90%').color($r('app.color.line')).strokeWidth(0.5)
              VMenuRow({ glyph: $r('sys.symbol.qrcode'), label: '扫码登录网页版',
                hint: this.scanning ? '扫码中…' : '', chevron: false,
                tap: () => {
                  this.runTask(() => this.scanning, (v: boolean) => { this.scanning = v }, () => this.scan())
                } })
            }
          }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(VRadius.panel)
          if (this.route === 'me') {
            this.menu()
          } else {
            this.settings()
          }
          Text('Vital  ·  HarmonyOS  ' + this.version).fontSize(VType.caption).fontColor($r('app.color.subtle')).width('100%').textAlign(TextAlign.Center)
        }.width('100%').constraintSize({ maxWidth: 680 })
          .padding({ top: VSpace.sm, bottom: VSpace.xxl, left: VSpace.lg, right: VSpace.lg })
          .alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(VScroll.edge, VScroll.page)
    }.height('100%').width('100%').backgroundColor($r('app.color.canvas'))
      .bindSheet($$this.scanSheetOpen, this.scanConfirmSheet(), {
        detents: [SheetSize.FIT_CONTENT],
        dragBar: true,
        showClose: false,
        backgroundColor: $r('app.color.elevated'),
        onWillDismiss: (action: DismissSheetAction) => {
          if (this.scanSubmitting) return
          this.resolveScanSheet(false)
          action.dismiss()
        },
        onDisappear: () => {
          if (this.scanResolve) this.resolveScanSheet(false)
        }
      })
  }
}
