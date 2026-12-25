type LeaveCheck = () => Promise<boolean>

class NavigationGuard {
  private checks: Map<string, LeaveCheck> = new Map()

  set(route: string, id: string, check: LeaveCheck): void {
    this.checks.set(route + ':' + id, check)
  }

  clear(route: string, id: string): void {
    this.checks.delete(route + ':' + id)
  }

  async allow(route: string, id: string): Promise<boolean> {
    const check = this.checks.get(route + ':' + id)
    return check ? check() : true
  }

  reset(): void {
    this.checks.clear()
  }
}

export const guard = new NavigationGuard()
