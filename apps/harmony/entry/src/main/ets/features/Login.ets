import { api } from '../core/Api'
import { FoldGap } from '../core/Workspace'
import { hasFoldGap, PrivacyLinks } from './Privacy'

@Component
export struct Login {
  @Prop paneWidth: number
  @StorageProp('vital.crease') crease: FoldGap = new FoldGap()
  @State email: string = ''
  @State password: string = ''
  @State name: string = ''
  @State signup: boolean = false
  @State error: string = ''
  @State busy: boolean = false
  done: () => void = () => {}

  private folded(): boolean {
    return hasFoldGap(this.paneWidth, this.crease)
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

  @Builder
  brand() {
    Column({ space: 16 }) {
      Image($r('app.media.logo')).borderRadius(19).width(74).height(74)
      Text('Vital').fontSize(40).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text('收集想法，安排今天，回顾这一周。').fontSize(15).lineHeight(24).fontColor($r('app.color.muted'))
    }.alignItems(HorizontalAlign.Start).padding({ top: 12, bottom: 18 })
      .constraintSize({ maxWidth: this.paneWidth >= 840 ? 290 : '100%' })
  }

  build() {
    Scroll() {
      Row({ space: this.folded() ? this.crease.right - this.crease.left : this.paneWidth >= 840 ? 60 : 0 }) {
        if (this.folded() || this.paneWidth >= 840) {
          Column() {
            this.brand()
          }.width(this.folded() ? this.crease.left : 290).padding(this.folded() ? 18 : 0)
        }
        Column({ space: 14 }) {
          if (!this.folded() && this.paneWidth < 840) {
            this.brand()
          }
          Text(this.signup ? '创建账号' : '登录').fontWeight(FontWeight.Bold).fontSize(24).fontColor($r('app.color.ink'))
          if (this.signup) {
            TextInput({ text: this.name, placeholder: '昵称' }).maxLength(50).accessibilityText('昵称')
              .enterKeyType(EnterKeyType.Next).fontColor($r('app.color.ink')).enabled(!this.busy)
              .backgroundColor($r('app.color.mutedSurface')).height(50).borderRadius(14)
              .onChange((s: string) => { this.name = s })
          }
          TextInput({ text: this.email, placeholder: '邮箱' }).type(InputType.Email).maxLength(255)
            .contentType(ContentType.USER_NAME).accessibilityText('邮箱').enterKeyType(EnterKeyType.Next)
            .fontColor($r('app.color.ink')).enabled(!this.busy)
            .backgroundColor($r('app.color.mutedSurface')).height(50).borderRadius(14)
            .onChange((s: string) => { this.email = s })
          TextInput({ text: this.password, placeholder: this.signup ? '密码（至少 8 位）' : '密码' })
            .type(InputType.Password).contentType(this.signup ? ContentType.NEW_PASSWORD : ContentType.PASSWORD)
            .fontColor($r('app.color.ink')).enabled(!this.busy).enterKeyType(EnterKeyType.Done)
            .accessibilityText(this.signup ? '密码，至少八位' : '密码').maxLength(128).height(50).borderRadius(14)
            .backgroundColor($r('app.color.mutedSurface')).onChange((s: string) => { this.password = s })
            .onSubmit(() => { this.submit() })
          if (this.error) {
            Text(this.error).fontSize(14).fontColor($r('app.color.danger'))
          }
          Button(this.busy ? '请稍候…' : this.signup ? '注册并登录' : '登录 Vital')
            .width('100%').height(49).margin({ top: 6 }).backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.onAccent')).enabled(!this.busy).onClick(() => { this.submit() })
          Button(this.signup ? '已有账号，去登录' : '注册新账号').width('100%').height(48)
            .backgroundColor(Color.Transparent).fontColor($r('app.color.accent')).enabled(!this.busy)
            .onClick(() => { this.signup = !this.signup; this.error = ''; this.password = '' })
          PrivacyLinks({ placement: 'login' })
        }.width(this.folded() ? this.paneWidth - this.crease.right : this.paneWidth >= 840 ? 382 : '100%')
          .constraintSize({ maxWidth: this.folded() ? '100%' : 440 })
          .alignItems(HorizontalAlign.Start).padding(this.paneWidth < 340 ? 16 : 24)
          .backgroundColor($r('app.color.elevated')).borderRadius(28)
      }.justifyContent(FlexAlign.Center).width('100%').padding(this.folded() ? 0 : this.paneWidth < 340 ? 12 : 18)
    }.height('100%').width('100%')
  }
}
