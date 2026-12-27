import { VAction, VSegment } from '../design/Controls'
import { VEntryFrame } from '../design/EntryFrame'
import { VSpace, VType } from '../design/Tokens'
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
    VEntryFrame({ subtitle: '收集想法，安排今天，回顾这一周。' }) {
      Column({ space: VSpace.lg }) {
        VSegment({ labels: ['收集', '待办', '复盘'], selected: this.index,
          select: (i: number) => { this.index = i } })
        Column({ space: VSpace.sm }) {
          Text(['把想法留到稍后', '安排今天的第一件事', '回顾这一周'][this.index])
            .fontSize(VType.title).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          Text(['在收集箱粘贴链接或记下想法，有空时再读。', '在今天页添加任务。点任务左侧的圆圈即可完成，再点一次就能撤销。',
            '打开周报，选几项已经完成的任务钉进报告，记录这一周的进展。'][this.index])
            .fontSize(VType.body).lineHeight('24fp').fontColor($r('app.color.muted'))
        }.width('100%').alignItems(HorizontalAlign.Start).margin({ top: VSpace.sm, bottom: VSpace.sm })
        VAction({ label: ['去收集', '去今天', '去复盘'][this.index], mode: 'primary', fill: true,
          tap: () => {
            if (this.index === 2) api.patch('/auth/onboarding', { openedWeekly: true }).catch(() => {})
            this.finish(['inbox', 'today', 'reports'][this.index])
          } })
        Row() {
          VAction({ label: '跳过引导', mode: 'plain', tap: () => { this.complete(true) } })
          Blank()
          VAction({ label: this.index < 2 ? '下一步' : '开始使用',
            tap: () => { if (this.index < 2) this.index++; else this.complete(false) } })
        }.width('100%')
      }.enabled(!this.busy).width('100%').alignItems(HorizontalAlign.Start)
    }
  }
}
