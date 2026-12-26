import { api } from '../core/Api'
import { Obj, flag, obj, str } from '../core/Json'
import { leaveWelcome } from './AccountFlow'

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
  finish: (route: string) => void = () => {}

  private async complete(skip: boolean): Promise<void> {
    if (this.busy) return
    this.busy = true
    const owner = str(api.user, 'id')
    try {
      await leaveWelcome(skip, () => api.patch('/auth/onboarding', { dismissed: true }), () => {
        if (owner === str(api.user, 'id')) this.finish('today')
      })
    } finally {
      this.busy = false
    }
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        Image($r('app.media.logo')).width(64).height(64).borderRadius(16)
        Row({ space: 6 }) {
          ForEach([0, 1, 2], (step: number) => {
            Blank().height(5).width(step === this.index ? 26 : 8).borderRadius(4)
              .backgroundColor(step === this.index ? $r('app.color.accent') : $r('app.color.line'))
          })
        }.accessibilityGroup(true).accessibilityText('第 ' + (this.index + 1) + ' 步，共三步')
        Text(['把一页收进来', '建一条今天的任务', '打开周报，钉上任务'][this.index]).fontSize(28)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text(['粘贴链接或写下想法，留给稍后阅读。', '从今天下手。完成后可以撤销。', '选择已经完成的任务，记录这一周的进展。'][this.index])
          .fontSize(16).lineHeight(25).fontColor($r('app.color.muted'))
        Button(['去收集', '去今天', '去复盘'][this.index]).width('100%').height(50).backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.onAccent')).onClick(() => this.finish(['inbox', 'today', 'reports'][this.index]))
        Row() {
          Button('跳过引导').height(48).backgroundColor(Color.Transparent).fontColor($r('app.color.muted'))
            .onClick(() => { this.complete(true) })
          Blank()
          Button(this.index < 2 ? '下一步' : '开始使用').height(48).backgroundColor($r('app.color.accentSoft'))
            .fontColor($r('app.color.deep'))
            .onClick(() => { if (this.index < 2) this.index++; else this.complete(false) })
        }.width('100%')
      }.enabled(!this.busy).width('100%').constraintSize({ maxWidth: 480 }).padding(28)
        .alignItems(HorizontalAlign.Start)
    }.height('100%').width('100%')
  }
}
