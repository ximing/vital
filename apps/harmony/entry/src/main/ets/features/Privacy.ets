import { common } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { FoldGap } from '../core/Workspace'
import { PRIVACY_DATE, PRIVACY_SECTIONS, PRIVACY_VERSION, PrivacySection, SUPPORT_EMAIL, contactUri } from '../core/Privacy'

// A stale display rectangle must not split a window that has just been resized.
export function hasFoldGap(width: number, gap: FoldGap): boolean {
  return width >= 600 && Math.abs(gap.width - width) <= 1 && gap.left >= 280 &&
    gap.right > gap.left && width - gap.right >= 280
}

const POLICY = '隐私政策'
const FEEDBACK = '联系反馈'
const DELETION = '注销账号'

@Component
struct PrivacyReader {
  @Prop topic: string
  close: () => void = () => {}
  @StorageProp('vital.crease') crease: FoldGap = new FoldGap()
  @State private widthVp: number = 0
  @State private busy: boolean = false

  private folded(): boolean {
    return hasFoldGap(this.widthVp || this.crease.width, this.crease)
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }) } catch {}
  }

  private async copyAddress(): Promise<void> {
    if (this.busy) return
    this.busy = true
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, SUPPORT_EMAIL)
      await pasteboard.getSystemPasteboard().setData(data)
      this.toast('已复制收件邮箱')
    } catch {
      this.toast('复制失败，请长按邮箱地址复制或手动输入。')
    } finally {
      this.busy = false
    }
  }

  private async compose(): Promise<void> {
    if (this.busy) return
    this.busy = true
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.startAbility({ action: 'ohos.want.action.viewData', uri: contactUri(this.topic === DELETION) })
    } catch {
      const detail = this.topic === DELETION ?
        '请复制收件邮箱，用注册邮箱手动发送邮件，主题写“注销 Vital 账号”。' :
        '请复制收件邮箱，用你常用的邮件应用手动发送反馈。'
      this.getUIContext().showAlertDialog({
        title: '无法打开邮件应用', message: detail + '\n\n' + SUPPORT_EMAIL,
        alignment: DialogAlignment.Center,
        width: this.folded() ? Math.min(400, this.crease.width - this.crease.right - 28) : undefined,
        offset: { dx: this.folded() ? this.crease.right / 2 : 0, dy: 0 },
        primaryButton: { value: '关闭', action: () => {} },
        secondaryButton: { value: '复制', action: () => { this.copyAddress() } }
      })
    } finally {
      this.busy = false
    }
  }

  @Builder
  paragraph(content: string) {
    Text(content).fontSize(16).lineHeight(26).fontColor($r('app.color.ink')).width('100%')
  }

  @Builder
  policy() {
    Text('Vital  ·  ' + PRIVACY_DATE + '  ·  版本 ' + PRIVACY_VERSION)
      .fontSize(14).lineHeight(21).fontColor($r('app.color.muted'))
    ForEach(PRIVACY_SECTIONS, (section: PrivacySection) => {
      Column({ space: 7 }) {
        Text(section.title).fontSize(18).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        this.paragraph(section.text)
      }.width('100%').alignItems(HorizontalAlign.Start)
    })
  }

  @Builder
  contact() {
    if (this.topic === DELETION) {
      Text('注销后将无法恢复账号').fontSize(19).fontWeight(FontWeight.Bold).fontColor($r('app.color.danger'))
      this.paragraph('注销会删除账号和相关数据，所有设备将无法再使用该账号。请先保存需要保留的任务、笔记和复盘等内容。')
      this.paragraph('请用注册 Vital 的邮箱向下方地址发送申请，邮件主题写“注销 Vital 账号”。我们会核验身份，在收到申请后 15 个工作日内完成注销并按要求删除数据。')
    } else {
      this.paragraph('如有使用问题、建议或隐私相关请求，请给我们发邮件。你可以附上问题出现时的操作步骤，方便我们了解情况。')
    }
    Column({ space: 8 }) {
      Text('收件邮箱').fontSize(14).fontColor($r('app.color.muted'))
      Text(SUPPORT_EMAIL).fontSize(17).lineHeight(24).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        .copyOption(CopyOptions.LocalDevice).width('100%')
      Button('复制邮箱').height(46).fontSize(15).backgroundColor($r('app.color.accentSoft'))
        .fontColor($r('app.color.deep')).enabled(!this.busy).onClick(() => { this.copyAddress() })
    }.width('100%').padding(16).alignItems(HorizontalAlign.Start)
      .backgroundColor($r('app.color.elevated')).borderRadius(18)
    Text('请勿发送密码、验证码或其他密钥。打开草稿不会自动发送邮件' +
      (this.topic === DELETION ? '，也不会立即注销账号。' : '。') + '若无法打开，请复制邮箱后手动发送。')
      .fontSize(15).lineHeight(23).fontColor($r('app.color.muted'))
    Button(this.topic === DELETION ? '打开注销邮件草稿' : '打开反馈邮件草稿')
      .fontSize(16).height(50).width('100%').fontColor($r('app.color.onAccent'))
      .backgroundColor($r('app.color.accent')).enabled(!this.busy).onClick(() => { this.compose() })
  }

  build() {
    Row({ space: this.folded() ? this.crease.right - this.crease.left : 0 }) {
      if (this.folded()) {
        Column({ space: 14 }) {
          Image($r('app.media.logo')).width(64).height(64).borderRadius(18)
          Text('Vital').fontSize(32).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          Text('隐私与支持').fontSize(17).fontColor($r('app.color.muted'))
        }.width(this.crease.left)
      }
      Column() {
        Row({ space: 10 }) {
          Text(this.topic).layoutWeight(1).fontSize(23).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          Button('关闭').height(46).fontSize(15).fontColor($r('app.color.deep'))
            .backgroundColor($r('app.color.accentSoft')).onClick(() => this.close())
        }.width('100%').padding({ left: 20, right: 16, top: 12, bottom: 10 })
        Divider().color($r('app.color.line'))
        Scroll() {
          Column({ space: 20 }) {
            if (this.topic === POLICY) {
              this.policy()
            } else {
              this.contact()
            }
          }.padding({ top: 20, bottom: 32, left: 20, right: 20 }).alignItems(HorizontalAlign.Start)
            .width('100%').constraintSize({ maxWidth: this.topic === POLICY ? 720 : 540 })
        }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
      }.width(this.folded() ? (this.widthVp || this.crease.width) - this.crease.right : '100%')
        .constraintSize({ maxWidth: this.folded() ? '100%' : 720 }).height('100%')
    }.width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.canvas'))
      .onAreaChange((_: Area, area: Area) => {
        const width = parseFloat(String(area.width))
        if (width > 0) this.widthVp = width
      })
  }
}

@Component
export struct PrivacyLinks {
  @Prop placement: string
  @State private showing: boolean = false
  @State private topic: string = POLICY

  private open(topic: string): void {
    this.topic = topic
    this.showing = true
  }

  @Builder
  reader() {
    PrivacyReader({ topic: this.topic, close: () => { this.showing = false } })
  }

  @Builder
  accountLink(label: string) {
    Row({ space: 12 }) {
      Text(label).fontSize(16).layoutWeight(1).fontColor(label === DELETION ? $r('app.color.danger') : $r('app.color.ink'))
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.subtle')])
    }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .focusable(true).accessibilityGroup(true).accessibilityText(label).onClick(() => this.open(label))
  }

  build() {
    Column() {
      if (this.placement === 'gate') {
        Button('查看完整隐私政策').height(48).width('100%').fontSize(16).fontColor($r('app.color.deep'))
          .backgroundColor($r('app.color.accentSoft')).onClick(() => this.open(POLICY))
      } else if (this.placement === 'login') {
        Divider().color($r('app.color.line'))
        Row() {
          ForEach([POLICY, FEEDBACK, DELETION], (label: string) => {
            Button({ type: ButtonType.Normal }) {
              Text(label).fontSize(14).textAlign(TextAlign.Center).fontColor($r('app.color.deep'))
            }.layoutWeight(1).constraintSize({ minHeight: 48 }).padding(2).borderRadius(12)
              .backgroundColor(Color.Transparent).accessibilityText(label).onClick(() => this.open(label))
          })
        }.width('100%')
      } else {
        this.accountLink(POLICY)
        Divider().color($r('app.color.line')).width('90%')
        this.accountLink(FEEDBACK)
        Divider().color($r('app.color.line')).width('90%')
        this.accountLink(DELETION)
      }
    }.width('100%').backgroundColor(this.placement === 'account' ? $r('app.color.elevated') : Color.Transparent)
      .borderRadius(20).bindContentCover($$this.showing, this.reader())
  }
}

@Component
export struct PrivacyGate {
  accept: () => void = () => {}
  @StorageProp('vital.crease') crease: FoldGap = new FoldGap()
  @State private widthVp: number = 360
  @State private closing: boolean = false
  @State private error: string = ''

  private folded(): boolean {
    return hasFoldGap(this.widthVp, this.crease)
  }

  private async decline(): Promise<void> {
    if (this.closing) return
    this.closing = true
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.terminateSelf()
    } catch {
      this.error = '无法自动退出。你可以从系统任务列表关闭 Vital。'
      this.closing = false
    }
  }

  @Builder
  introduction() {
    Column({ space: 14 }) {
      Image($r('app.media.logo')).width(64).height(64).borderRadius(18)
      Text('欢迎使用 Vital').fontSize(28).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text('开始使用前，请阅读并了解我们如何处理你的信息。')
        .fontSize(16).lineHeight(25).fontColor($r('app.color.muted'))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Scroll() {
      Row({ space: this.folded() ? this.crease.right - this.crease.left : this.widthVp >= 840 ? 32 : 0 }) {
        if (this.folded() || this.widthVp >= 840) {
          Column() {
            this.introduction()
          }.width(this.folded() ? this.crease.left : 300).padding(22)
        }
        Column({ space: 16 }) {
          if (!this.folded() && this.widthVp < 840) {
            this.introduction()
          }
          Text('隐私保护提示').fontSize(20).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          Text('为提供登录、记录和同步服务，Vital 会处理你的账号信息和任务、日程、笔记等内容。注册时会建立统一登录身份。搜索和去重会通过检索服务处理文本片段。')
            .fontSize(16).lineHeight(25).fontColor($r('app.color.ink'))
          Text('使用可选功能时，Vital 可能读取你选择的文件或申请日历、通知等权限。天气、AI 和外部集成会按你的选择向相关服务发送必要信息。')
            .fontSize(16).lineHeight(25).fontColor($r('app.color.ink'))
          PrivacyLinks({ placement: 'gate' })
          if (this.error) {
            Text(this.error).fontSize(14).fontColor($r('app.color.danger'))
          }
          Button('同意并继续').height(50).width('100%').fontSize(17).backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.onAccent')).onClick(() => this.accept())
          Button('不同意并退出').height(48).width('100%').fontSize(16).backgroundColor($r('app.color.mutedSurface'))
            .fontColor($r('app.color.ink')).onClick(() => { this.decline() })
        }.width(this.folded() ? this.widthVp - this.crease.right : '100%')
          .constraintSize({ maxWidth: this.folded() ? '100%' : this.widthVp >= 840 ? 440 : 500 })
          .padding(this.widthVp < 340 ? 18 : 22).alignItems(HorizontalAlign.Start).enabled(!this.closing)
          .backgroundColor($r('app.color.elevated')).borderRadius(24)
      }.width('100%').justifyContent(FlexAlign.Center).padding(this.folded() ? 0 : 16)
    }.width('100%').height('100%').backgroundColor($r('app.color.canvas'))
      .onAreaChange((_: Area, area: Area) => {
        const width = parseFloat(String(area.width))
        if (width > 0) this.widthVp = width
      })
  }
}
