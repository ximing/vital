import { checkUpdates } from '../core/Store'
import { guard } from '../core/Guard'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { common, bundleManager } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { device } from '../core/Device'
import { Obj, str, flag, obj } from '../core/Json'
import { qrTicket, titles } from '../core/Workspace'
import { checklist, labels } from './Welcome'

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
  @State private calendar: boolean = false
  @State private notices: boolean = false
  @State private calendarInfo: string = ''
  private originalName: string = ''

  aboutToAppear(): void {
    this.update()
    this.name = str(api.user, 'displayName')
    this.originalName = this.name
    if (this.route === 'account') guard.set('account', '', () => this.allowLeave())
    try {
      this.version = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName
    } catch {}
    this.mode = device.mode()
    this.calendar = device.enabled('calendar')
    this.notices = device.enabled('notifications')
    if (this.route === 'account') device.onCalendar = (s: string) => { this.calendarInfo = s }
  }

  aboutToDisappear(): void {
    if (this.route === 'account') {
      device.onCalendar = () => {}
      guard.clear('account', '')
    }
  }

  private update(): void {
    if (str(this.profile, 'avatarUrl') !== str(api.user, 'avatarUrl')) this.failed = false
    this.profile = api.user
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

  private async switchSetting(calendar: boolean, enabled: boolean): Promise<void> {
    if (this.busy) return
    if (calendar) this.calendar = enabled
    else this.notices = enabled
    await this.run(async () => {
      if (calendar) await device.useCalendar(enabled)
      else await device.notifications(enabled)
    })
    this.calendar = device.enabled('calendar')
    this.notices = device.enabled('notifications')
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
    const status = str(await api.post('/auth/qr/scan', ticket), 'status')
    if (status === 'confirmed') {
      this.message = '已确认网页登录'
      return
    }
    if (status !== 'scanned') throw new Error('二维码已失效')
    const accepted = await new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '登录网页版？', message: '确认后，这台电脑将使用 ' + str(this.profile, 'email') + ' 登录。请确保二维码来自自己的电脑。',
        primaryButton: { value: '取消', action: () => resolve(false) },
        secondaryButton: { value: '确认登录', action: () => resolve(true) }, cancel: () => resolve(false)
      })
    })
    if (str(api.user, 'id') !== owner) return
    await api.post(accepted ? '/auth/qr/confirm' : '/auth/qr/cancel', ticket)
    this.message = accepted ? '已确认网页登录' : '已取消登录'
  }

  private logout(): void {
    this.getUIContext().showAlertDialog({
      title: '退出 Vital？', message: '本机登录信息将被清除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '退出', action: () => { this.run(async () => { await api.logout() }) } }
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
      Toggle({ type: ToggleType.Switch, isOn: calendar ? this.calendar : this.notices })
        .selectedColor($r('app.color.accent')).accessibilityText(label)
        .onChange((value: boolean) => { this.switchSetting(calendar, value) })
    }.width('100%').padding(16).constraintSize({ minHeight: 64 })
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
    this.section('此设备')
    Column() {
      this.settingSwitch('同步系统日历', '前台每 30 秒读取未来八天的日程标题和时间，同步为待办。关闭后保留已有任务。', true)
      if (this.calendarInfo) {
        Text(this.calendarInfo).fontSize(13).fontColor($r('app.color.deep')).width('100%')
          .padding({ left: 16, right: 16, bottom: 12 })
      }
      Divider().color($r('app.color.line')).width('90%')
      this.settingSwitch('本机推送', '允许接收任务与日子提醒。桌面角标显示今天的待办数量。', false)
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
