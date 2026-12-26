// StoreKit owns the update UI. Coalesce cold-start, foreground and manual probes.
export class UpdateGate {
  private pending: Promise<string> | null = null
  private manual: boolean = false
  private lastProbe: number = -1
  private shown: string = ''

  check(manual: boolean, now: number, probe: () => Promise<string>, show: () => Promise<boolean>,
    foreground: () => boolean): Promise<string> {
    if (this.pending) {
      if (manual) this.manual = true
      return this.pending
    }
    const elapsed = now - this.lastProbe
    if (!manual && this.lastProbe >= 0 && elapsed >= 0 && elapsed < 30 * 60000) return Promise.resolve('')
    this.manual = manual
    this.pending = this.run(now, probe, show, foreground).finally(() => {
      this.pending = null
      this.manual = false
    })
    return this.pending
  }

  private async run(now: number, probe: () => Promise<string>, show: () => Promise<boolean>,
    foreground: () => boolean): Promise<string> {
    try {
      const version = await probe()
      if (!foreground()) return ''
      this.lastProbe = now
      if (!version) return this.manual ? '当前已是最新版本' : ''
      if (!this.manual && this.shown === version) return ''
      if (await show()) {
        this.shown = version
        return ''
      }
      return this.manual ? '请前往应用市场更新 Vital' : ''
    } catch {
      return this.manual ? '暂时无法检查更新，请检查网络或应用市场状态' : ''
    }
  }
}
