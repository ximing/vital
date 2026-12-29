type Flush = () => Promise<void>
type LeaveCheck = () => Promise<boolean>

class NavigationGuard {
  private checks: Map<string, LeaveCheck> = new Map()

  private flushers: Map<string, Flush> = new Map()

  set(route: string, id: string, check: LeaveCheck, flush?: Flush, page: number = 0): void {
    const key = page + ':' + route + ':' + id
    this.checks.set(key, check)
    if (flush) this.flushers.set(key, flush)
    else this.flushers.delete(key)
  }

  clear(route: string, id: string, page: number = 0): void {
    this.checks.delete(page + ':' + route + ':' + id)
    this.flushers.delete(page + ':' + route + ':' + id)
  }

  async allow(route: string, id: string, page: number = 0): Promise<boolean> {
    const check = this.checks.get(page + ':' + route + ':' + id)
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
