import { updateManager } from '@kit.StoreKit'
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

  aboutToAppear(): void {
    this.update()
    this.name = str(api.user, 'displayName')
    try {
      this.version = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName
    } catch {}
    this.mode = device.mode()
    this.calendar = device.enabled('calendar')
    this.notices = device.enabled('notifications')
    if (this.route === 'account') device.onCalendar = (s: string) => { this.calendarInfo = s }
  }

  aboutToDisappear(): void {
    if (this.route === 'account') device.onCalendar = () => {}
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

  private async checkUpdate(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    try {
      const result = await updateManager.checkAppUpdate(context)
      if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        if (await updateManager.showUpdateDialog(context) !== updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS) {
          throw new Error('更新弹窗不可用')
        }
      } else {
        this.message = '应用市场没有返回可用更新'
      }
    } catch {
      this.message = '当前版本无法查询应用市场，请检查网络或应用上架状态'
    }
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
      .accessibilityText(this.route === 'me' ? '账号与设备' : '更换头像')
      .onClick(() => { if (this.route === 'me') this.go('account', ''); else this.run(() => this.avatar()) })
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
          }.height(40).width('100%').onClick(() => this.go(['today', 'today', 'inbox', 'reports', 'reports'][i], ''))
        })
      }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(19).padding(16)
    }
    Column() {
      ForEach(destinations, (dest: string, i: number) => {
        Row({ space: 13 }) {
          SymbolGlyph(icons[i]).fontSize(20).fontColor([$r('app.color.accent')])
          Text(titles[dest]).layoutWeight(1).fontSize(16).fontColor($r('app.color.ink'))
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([$r('app.color.subtle')])
        }.height(54).width('100%').padding({ left: 18, right: 18 }).onClick(() => this.go(dest, ''))
      })
    }.width('100%').backgroundColor($r('app.color.elevated')).borderRadius(19)
  }

  @Builder
  settings() {
    Row({ space: 10 }) {
      TextInput({ text: this.name, placeholder: '昵称' }).maxLength(50).onChange((v: string) => { this.name = v })
        .backgroundColor($r('app.color.mutedSurface')).fontColor($r('app.color.ink')).layoutWeight(1)
      Button('保存').backgroundColor($r('app.color.accent')).fontColor($r('app.color.onAccent'))
        .enabled(!!this.name.trim() && this.name.trim() !== str(this.profile, 'displayName'))
        .onClick(() => { this.run(async () => { await api.patch('/auth/me', { displayName: this.name.trim() }) }) })
    }.width('100%')
    Text('外观').fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).margin({ top: 12 })
    Row({ space: 5 }) {
      ForEach(themes, (theme: string, i: number) => {
        Button(themeNames[i]).fontSize(14).layoutWeight(1).padding(4)
          .fontColor(this.mode === theme ? $r('app.color.onAccent') : $r('app.color.ink'))
          .backgroundColor(this.mode === theme ? $r('app.color.accent') : $r('app.color.mutedSurface'))
          .onClick(() => { this.run(async () => { device.setMode(theme); this.mode = theme }) })
      })
    }.width('100%')
    Text('系统日历').fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).margin({ top: 12 })
    Text('开启后，前台每 30 秒读取未来八天的日历标题与时间，同步为待办。不会修改系统日历。')
      .fontSize(14).lineHeight(22).fontColor($r('app.color.muted'))
    Button(this.calendar ? '停止日历同步' : '授权并同步日历').fontColor($r('app.color.deep'))
      .backgroundColor($r('app.color.accentSoft')).onClick(() => {
        this.run(async () => { await device.useCalendar(!this.calendar); this.calendar = device.enabled('calendar') })
      })
    if (this.calendarInfo) {
      Text(this.calendarInfo).fontSize(13).fontColor($r('app.color.muted'))
    }
    Text('提醒与角标').fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).margin({ top: 12 })
    Button(this.notices ? '关闭本机推送' : '启用本机推送').fontColor($r('app.color.deep'))
      .backgroundColor($r('app.color.accentSoft')).onClick(() => {
        this.run(async () => { await device.notifications(!this.notices); this.notices = device.enabled('notifications') })
      })
    Button('检查应用市场更新').fontColor($r('app.color.deep')).backgroundColor($r('app.color.accentSoft'))
      .onClick(() => { this.run(() => this.checkUpdate()) })
    Button('退出登录').fontColor($r('app.color.danger')).backgroundColor($r('app.color.elevated'))
      .width('100%').margin({ top: 22 }).onClick(() => this.logout())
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
        }.width('100%').padding(16).alignItems(HorizontalAlign.Start).enabled(!this.busy)
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.height('100%').width('100%')
  }
}
