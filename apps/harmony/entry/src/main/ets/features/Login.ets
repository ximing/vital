import { common } from '@kit.AbilityKit'
import { cancelSignIn, openSignIn, pendingVerifier } from '../core/UnifiedLogin'
import { browserCode } from '../core/LoginAttempt'
import { api } from '../core/Api'
import { PrivacyLinks } from './Privacy'
import { VAction } from '../design/Controls'
import { VEntryFrame } from '../design/EntryFrame'
import { VRadius, VSize, VSpace, VType } from '../design/Tokens'

@Extend(TextInput)
function loginField() {
  .fontColor($r('app.color.ink'))
  .placeholderColor($r('app.color.subtle'))
  .fontSize(VType.body)
  .backgroundColor($r('app.color.field'))
  .height(VSize.field)
  .borderRadius(VRadius.field)
  .padding({ left: VSpace.md, right: VSpace.md })
}

@Component
export struct Login {
  @State email: string = ''
  @State password: string = ''
  @State name: string = ''
  @State signup: boolean = false
  @State error: string = ''
  @State busy: boolean = false
  done: () => void = () => {}

  @StorageLink('oidc.return') @Watch('receiveSignIn') callback: string = ''
  @State private pending: boolean = false
  @State private pin: string = ''

  aboutToAppear(): void {
    try {
      this.pending = !!pendingVerifier()
      this.receiveSignIn()
    } catch (err) { this.error = (err as Error).message }
  }

  private resetSignIn(): void {
    if (this.busy) return
    try { cancelSignIn() } catch (err) { this.error = (err as Error).message; return }
    this.pin = ''
    this.pending = false
    this.error = ''
  }

  private enterPin(value: string): void {
    if (this.busy || !this.pending) return
    this.pin = value.replace(/[^0-9]/g, '')
    if (this.pin.length === 8) this.unified(this.pin)
  }

  private receiveSignIn(): void {
    if (!this.callback || this.busy) return
    const code = browserCode(this.callback)
    this.callback = ''
    if (!this.pending) return
    if (!code) {
      this.resetSignIn()
      this.error = '统一登录未完成，请重试'
      return
    }
    this.pin = code
    this.unified(code)
  }

  private async unified(code: string): Promise<void> {
    if (this.busy || this.signup) return
    this.busy = true
    this.error = ''
    this.password = ''
    try {
      if (!code) {
        await openSignIn(this.getUIContext().getHostContext() as common.UIAbilityContext)
        this.pending = true
      } else {
        const verifier = pendingVerifier()
        if (!verifier) {
          this.pending = false
          this.error = '登录请求已过期，请重新登录'
          return
        }
        await api.exchangeSignIn(code, verifier)
        this.done()
        try { cancelSignIn() } catch { /* The server has already consumed this code. */ }
        this.pending = false
        this.pin = ''
      }
    } catch (err) {
      this.error = code ? '登录码无效、已过期或连接失败，请重新登录' : (err as Error).message
    } finally {
      this.busy = false
      this.receiveSignIn()
    }
  }

  async submit(): Promise<void> {
    if (this.busy) return
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(this.email.trim()) || !this.password) {
      this.error = '请填写有效的邮箱和密码'
      return
    }
    if (this.signup && (!this.name.trim() || this.password.length < 8)) {
      this.error = '请填写昵称，密码至少 8 位'
      return
    }
    this.error = ''
    this.busy = true
    try {
      await api.authenticate(this.email, this.password, this.signup ? this.name : null)
      this.password = ''
      this.done()
    } catch (e) {
      this.error = (e as Error).message
    } finally {
      this.busy = false
    }
  }

  private changeMode(): void {
    if (this.busy) return
    this.signup = !this.signup
    this.error = ''
    this.password = ''
  }

  build() {
    VEntryFrame({ subtitle: '收集想法，安排今天，回顾这一周。' }) {
      Column({ space: VSpace.md }) {
        if (this.pending) {
          Text('登录后请从浏览器返回 Vital。无法跳转时，请在 90 秒内输入登录码。')
            .fontSize(VType.control).fontColor($r('app.color.muted'))
          TextInput({ text: this.pin, placeholder: '8 位登录码' }).loginField().type(InputType.Number).maxLength(8)
            .enabled(!this.busy).onChange((value: string) => this.enterPin(value))
          if (this.error) { Text(this.error).fontSize(VType.control).fontColor($r('app.color.danger')) }
          VAction({ label: '完成登录', mode: 'primary', fill: true, disabled: this.busy || this.pin.length !== 8,
            tap: () => this.unified(this.pin) })
          VAction({ label: '返回登录页', mode: 'plain', fill: true, disabled: this.busy, tap: () => this.resetSignIn() })
        } else {
          Row() {
            Text(this.signup ? '创建账号' : '登录').fontWeight(FontWeight.Medium)
              .fontSize(VType.title).fontColor($r('app.color.ink')).layoutWeight(1)
            VAction({ label: this.signup ? '已有账号，去登录' : '注册新账号', mode: 'plain',
              disabled: this.busy, tap: () => this.changeMode() })
          }.width('100%')
          if (!this.signup) {
            VAction({ label: '使用统一账号登录', mode: 'primary', fill: true, disabled: this.busy,
              tap: () => this.unified('') })
          }
          if (this.signup) {
            TextInput({ text: this.name, placeholder: '昵称' }).loginField()
              .maxLength(50).accessibilityText('昵称').enterKeyType(EnterKeyType.Next).enabled(!this.busy)
              .onChange((s: string) => { this.name = s })
          }
          TextInput({ text: this.email, placeholder: '邮箱' }).loginField().type(InputType.Email)
            .maxLength(255).contentType(ContentType.USER_NAME).accessibilityText('邮箱')
            .enterKeyType(EnterKeyType.Next).enabled(!this.busy).onChange((s: string) => { this.email = s })
          TextInput({ text: this.password, placeholder: this.signup ? '密码（至少 8 位）' : '密码' })
            .loginField().type(InputType.Password).contentType(this.signup ? ContentType.NEW_PASSWORD : ContentType.PASSWORD)
            .enterKeyType(EnterKeyType.Done).accessibilityText(this.signup ? '密码，至少八位' : '密码')
            .maxLength(128).enabled(!this.busy).onChange((s: string) => { this.password = s })
            .onSubmit(() => { this.submit() })
          if (this.error) {
            Text(this.error).fontSize(VType.control).lineHeight('20fp').fontColor($r('app.color.danger'))
          }
          VAction({ label: this.busy ? '请稍候…' : this.signup ? '注册并登录' : '邮箱登录',
            mode: this.signup ? 'primary' : 'secondary', fill: true, disabled: this.busy, tap: () => { this.submit() } })
        }
        PrivacyLinks({ placement: 'login' })
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }
}
