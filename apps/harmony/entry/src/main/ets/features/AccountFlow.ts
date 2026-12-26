import type { Obj } from '../core/Json'
import type { ApiError } from '../core/Session'

// Finishing the slides leaves the five checklist items available in My Vital.
// Only an explicit skip dismisses them. A connectivity error must not trap a user here.
export async function leaveWelcome(skip: boolean, dismiss: () => Promise<Obj>, enter: () => void): Promise<void> {
  if (skip) {
    try { await dismiss() } catch { /* The user can dismiss the checklist later. */ }
  }
  enter()
}

// Keep the ticket in the caller's closure for the lifetime of one native scan.
// Every retry is explicit. A lost confirmation response must never be reported as a cancellation.
export async function confirmWebLogin(send: (path: string) => Promise<string>,
  ask: (step: string) => Promise<boolean>, active: () => boolean): Promise<string> {
  let step = 'scan'
  while (active()) {
    let status: string
    try {
      status = await send('/auth/qr/' + step)
    } catch (e) {
      if (!active()) return ''
      const error = e as ApiError
      if (error.code === 'QR_LOGIN_INVALID') throw new Error('二维码已失效或已使用，请查看网页登录状态')
      if (step === 'cancel') throw new Error('未能确认取消，请查看网页登录状态')
      if (error.status >= 400 && error.status < 500 && error.status !== 408 && error.status !== 429) {
        throw error
      }
      if (!(await ask(step))) step = 'cancel'
      continue
    }
    if (!active()) return ''
    if (status === 'confirmed' && step !== 'cancel') return '已确认网页登录'
    if (status === 'cancelled' && step === 'cancel') return '已取消登录'
    if (step !== 'scan' || status !== 'scanned') throw new Error('无法确认登录结果，请查看网页登录状态')
    step = await ask('authorize') ? 'confirm' : 'cancel'
  }
  return ''
}

// A stored preference is not proof that the OS still permits calendar access.
export class CalendarStatus {
  active: boolean
  blocked: boolean
  paused: boolean

  constructor(enabled: boolean = false, granted: boolean = false, attempted: boolean = false) {
    this.active = enabled && granted
    this.blocked = !granted && (enabled || attempted)
    this.paused = enabled && !granted
  }
}
