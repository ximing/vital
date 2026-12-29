// A missing preference stays on. An explicit "no", or the legacy empty value, stays off.
export function notificationsPreferred(hasValue: boolean, stored: string): boolean {
  return !hasValue || stored === 'yes'
}

// The OS owns its token. Persist only the account preference and the API's opaque
// registration ID. Serialize logout, foreground checks and provider rotations.
export interface PushPort {
  owner(): string
  enabled(): boolean
  currentId(): string
  saveId(id: string): void
  saveEnabled(enabled: boolean): void
  allowed(): Promise<boolean>
  prompt(): Promise<void>
  acquire(): Promise<string>
  invalidate(): Promise<void>
  attach(token: string): Promise<string>
  detach(id: string): Promise<void>
}

export class PushBinding {
  private port: PushPort
  private activeToken: string = ''
  private pending: Promise<void> = Promise.resolve()
  private revision: number = 0

  constructor(port: PushPort) {
    this.port = port
  }

  private enqueue(action: () => Promise<void>): Promise<void> {
    const outcome = this.pending.then(action)
    this.pending = outcome.catch(() => {})
    return outcome
  }

  private async unlink(owner: string, id: string): Promise<boolean> {
    if (!id || owner !== this.port.owner()) return false
    try {
      await this.port.detach(id)
      if (owner === this.port.owner() && this.port.currentId() === id) this.port.saveId('')
      return true
    } catch {
      return false
    }
  }

  private async invalidate(): Promise<boolean> {
    this.activeToken = ''
    try {
      await this.port.invalidate()
      return true
    } catch {
      return false
    }
  }

  // Called before logout while the previous session can still authenticate.
  detach(): Promise<void> {
    this.revision++
    const owner = this.port.owner()
    return this.enqueue(async () => {
      this.activeToken = ''
      if (owner && owner === this.port.owner()) await this.unlink(owner, this.port.currentId())
    })
  }

  // Also runs on an expired session, for which the API can no longer be called.
  reset(): Promise<void> {
    this.revision++
    return this.enqueue(async () => { await this.invalidate() })
  }

  disable(): Promise<void> {
    const owner = this.port.owner()
    this.revision++
    return this.enqueue(async () => {
      if (!owner || owner !== this.port.owner()) return
      const unlinked = await this.unlink(owner, this.port.currentId())
      const invalidated = await this.invalidate()
      if (owner !== this.port.owner()) return
      if (!unlinked && !invalidated) throw new Error('未能关闭推送，请检查网络后重试')
      this.port.saveEnabled(false)
    })
  }

  enable(ask: boolean, replacement: string = ''): Promise<void> {
    const owner = this.port.owner()
    const revision = this.revision
    const current = (): boolean => owner.length > 0 && owner === this.port.owner() && revision === this.revision
    return this.enqueue(async () => {
      if (!current() || (!ask && !this.port.enabled())) return
      if (!(await this.port.allowed())) {
        if (!current()) return
        if (ask) {
          try { await this.port.prompt() } catch { /* Re-check the effective system permission below. */ }
        }
        if (!current()) return
        if (!(await this.port.allowed())) {
          this.activeToken = ''
          await this.unlink(owner, this.port.currentId())
          if (ask) throw new Error('未获系统通知权限，可在通知设置中允许 Vital 发送通知')
          return
        }
      }
      if (!current()) return
      // A process restart always checks Push Kit again. Within the same launch,
      // tokenUpdate is authoritative and returning from the keyboard is a no-op.
      if (!ask && !replacement && this.activeToken) return
      let token = replacement
      if (!token) {
        try { token = await this.port.acquire() } catch {
          throw new Error('暂时无法连接推送服务，请检查网络和应用签名')
        }
      }
      if (!token) throw new Error('推送服务没有返回令牌')
      if (!current() || token === this.activeToken) return
      const previous = this.port.currentId()
      this.activeToken = ''
      const id = await this.port.attach(token)
      if (!id) throw new Error('设备登记失败，请稍后重试')
      if (!current()) {
        await this.unlink(owner, id)
        return
      }
      try {
        this.port.saveId(id)
        this.port.saveEnabled(true)
        this.activeToken = token
      } catch {
        await this.unlink(owner, id)
        await this.invalidate()
        throw new Error('未能保存推送偏好，请稍后重试')
      }
      if (previous && id !== previous) await this.unlink(owner, previous)
    })
  }
}
