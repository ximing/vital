// Serialize the editor's writes. The callback snapshots the current form when its turn starts,
// so a newer edit can never use an earlier version once the first PATCH has been acknowledged.
export class SaveQueue {
  private timer: number = -1
  private active: Promise<void> | null = null
  private again: boolean = false
  private stopped: boolean = false
  private write: () => Promise<void>
  private wait: number

  constructor(write: () => Promise<void>, wait: number = 650) {
    this.write = write
    this.wait = wait
  }

  private cancelTimer(): void {
    clearTimeout(this.timer)
    this.timer = -1
  }

  edit(): void {
    if (this.stopped) return
    this.cancelTimer()
    this.timer = setTimeout(() => {
      // The editor retains the draft and presents the failure. Only an explicit retry or
      // an additional edit should submit it again.
      this.flush().catch(() => {})
    }, this.wait)
  }

  flush(): Promise<void> {
    if (this.stopped) return Promise.resolve()
    this.cancelTimer()
    this.again = true
    if (!this.active) {
      this.active = Promise.resolve().then(() => this.drain())
    }
    return this.active
  }

  private async drain(): Promise<void> {
    try {
      while (this.again && !this.stopped) {
        this.again = false
        await this.write()
      }
    } catch (error) {
      this.cancelTimer()
      this.again = false
      throw error as Error
    } finally {
      this.active = null
    }
  }

  stop(): void {
    this.stopped = true
    this.cancelTimer()
    this.again = false
  }
}
