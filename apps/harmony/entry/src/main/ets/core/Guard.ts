type Flush = () => Promise<void>
type LeaveCheck = () => Promise<boolean>

class NavigationGuard {
  private checks: Map<string, LeaveCheck> = new Map()

  private flushers: Map<string, Flush> = new Map()

  set(route: string, id: string, check: LeaveCheck, flush?: Flush): void {
    const key = route + ':' + id
    this.checks.set(key, check)
    if (flush) this.flushers.set(key, flush)
    else this.flushers.delete(key)
  }

  clear(route: string, id: string): void {
    this.checks.delete(route + ':' + id)
    this.flushers.delete(route + ':' + id)
  }

  async allow(route: string, id: string): Promise<boolean> {
    const check = this.checks.get(route + ':' + id)
    return check ? check() : true
  }

  // A lifecycle change is not a back gesture. Never open confirmation dialogs here.
  async flushAll(): Promise<void> {
    const pending: Promise<void>[] = []
    this.flushers.forEach((flush: Flush) => {
      try {
        pending.push(flush().catch(() => {}))
      } catch { /* Errors are presented by the editor. Other drafts still need saving. */ }
    })
    await Promise.all(pending)
  }

  reset(): void {
    this.checks.clear()
    this.flushers.clear()
  }
}

export const guard = new NavigationGuard()
