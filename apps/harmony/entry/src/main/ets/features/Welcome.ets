import { api } from '../core/Api'
import { Obj, flag, obj } from '../core/Json'

export const checklist: string[] = ['createdTask', 'completedTask', 'capturedInbox', 'openedWeekly', 'pinnedTask']
export const labels: string[] = ['新建一条任务', '完成一条任务', '收集一篇文章', '打开周报', '把任务钉进报告']

export function showWelcome(user: Obj): boolean {
  const state = obj(user, 'onboarding')
  return !flag(state, 'dismissed') && !checklist.some((key: string) => flag(state, key))
}

@Component
export struct Welcome {
  @State private index: number = 0
  @State private busy: boolean = false
  @State private error: string = ''
  finish: (route: string) => void = () => {}

  private async dismiss(): Promise<void> {
    this.busy = true
    try {
      await api.patch('/auth/onboarding', { dismissed: true })
      this.finish('today')
    } catch (e) {
      this.error = (e as Error).message
    } finally {
      this.busy = false
    }
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        Image($r('app.media.logo')).width(64).height(64).borderRadius(16)
        Text('开始使用 Vital    ' + (this.index + 1) + ' / 3').fontColor($r('app.color.accent')).fontSize(14)
        Text(['把一页收进来', '建一条今天的任务', '打开周报，钉上任务'][this.index]).fontSize(28)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text(['粘贴链接或写下想法，留给稍后阅读。', '从今天下手。完成后可以撤销。', '选择已经完成的任务，记录这一周的进展。'][this.index])
          .fontSize(16).lineHeight(25).fontColor($r('app.color.muted'))
        Button(['去收集', '去今天', '去复盘'][this.index]).width('100%').backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.onAccent')).onClick(() => this.finish(['inbox', 'today', 'reports'][this.index]))
        if (this.error) {
          Text(this.error).fontColor($r('app.color.danger'))
        }
        Row() {
          Button('跳过引导').backgroundColor(Color.Transparent).fontColor($r('app.color.muted'))
            .onClick(() => { this.dismiss() })
          Blank()
          Button(this.index < 2 ? '下一步' : '开始使用').backgroundColor($r('app.color.accentSoft'))
            .fontColor($r('app.color.deep'))
            .onClick(() => { if (this.index < 2) this.index++; else this.dismiss() })
        }.width('100%')
      }.enabled(!this.busy).width('100%').constraintSize({ maxWidth: 480 }).padding(28)
        .alignItems(HorizontalAlign.Start)
    }.height('100%').width('100%')
  }
}
