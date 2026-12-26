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
        Row() {
          Text(this.signup ? '创建账号' : '登录').fontWeight(FontWeight.Medium)
            .fontSize(VType.title).fontColor($r('app.color.ink')).layoutWeight(1)
          VAction({ label: this.signup ? '已有账号，去登录' : '注册新账号', mode: 'plain',
            disabled: this.busy, tap: () => this.changeMode() })
        }.width('100%')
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
        VAction({ label: this.busy ? '请稍候…' : this.signup ? '注册并登录' : '登录 Vital',
          mode: 'primary', fill: true, disabled: this.busy, tap: () => { this.submit() } })
        PrivacyLinks({ placement: 'login' })
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }
}
