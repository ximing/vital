import { webSocket } from '@kit.NetworkKit'
import { notificationManager } from '@kit.NotificationKit'
import { api, origin } from './Api'
import { Obj, obj, rows, str, flag, num } from './Json'
import { todayIn } from '../features/tasks/Model'

// A sync delta invalidates list projections. Editors own their draft and never receive
// the shortened sync row in place of a full article or report.
class ForegroundSync {
  private epoch: number = 0
  private timer: number = -1
  private retry: number = -1
  private running: boolean = false
  private queued: boolean = false
  private since: string = ''
  private day: string = ''
  private last: number = 0
  private socket: webSocket.WebSocket | null = null
  onStatus: (offline: boolean) => void = () => {}

  start(): void {
    if (this.timer !== -1 || !api.hello()) return
    this.last = Date.now()
    this.day = todayIn(str(api.user, 'timezone', 'UTC'))
    this.since = new Date().toISOString()
    try { this.connect(this.epoch) } catch { /* Foreground polling remains available. */ }
    this.timer = setInterval(() => { this.pull() }, 15000)
    this.pull()
    this.badge()
  }

  stop(): void {
    this.epoch++
    clearInterval(this.timer)
    clearTimeout(this.retry)
    this.timer = -1
    this.retry = -1
    this.running = false
    this.queued = false
    const socket = this.socket
    this.socket = null
    if (socket) socket.close().catch(() => {})
  }

  private connect(epoch: number): void {
    if (epoch !== this.epoch) return
    const ws = webSocket.createWebSocket()
    this.socket = ws
    const retry = (): void => {
      if (epoch !== this.epoch || this.socket !== ws) return
      this.socket = null
      this.retry = setTimeout(() => {
        try { this.connect(epoch) } catch { /* Poll until foregrounding reconnects. */ }
      }, 5000)
    }
    ws.on('open', () => {
      if (this.socket === ws) ws.send(api.hello()).catch(retry)
    })
    ws.on('message', (err, raw) => {
      if (this.socket !== ws || typeof raw !== 'string') return
      try {
        if (str(JSON.parse(raw) as Obj, 'type') === 'invalidate') this.pull()
      } catch {}
    })
    ws.on('close', retry)
    ws.on('error', () => { ws.close().catch(() => {}); retry() })
    ws.connect(origin.replace('https:', 'wss:') + '/api/v1/sync/events').catch(retry)
  }

  async badge(): Promise<void> {
    const epoch = this.epoch
    try {
      if (!(await notificationManager.isNotificationEnabled())) return
      const counts = obj(await api.get('/tasks/counts'), 'counts')
      if (epoch === this.epoch) await notificationManager.setBadgeNumber(num(counts, 'smart:today'))
    } catch {}
  }

  async pull(): Promise<void> {
    if (this.running) {
      this.queued = true
      return
    }
    if (this.timer === -1) return
    const epoch = this.epoch
    this.running = true
    try {
      let changed = false
      let cursor = this.since
      for (let i = 0; i < 8; i++) {
        const data = await api.get('/sync/changes?since=' + encodeURIComponent(cursor))
        if (epoch !== this.epoch) return
        const next = str(data, 'nextSince') || str(data, 'serverTime')
        if (!next || (flag(data, 'truncated') && cursor === next)) throw new Error('无法更新同步位置')
        cursor = next
        if (rows(data, 'tasks').length || rows(data, 'inbox').length || rows(data, 'reports').length) changed = true
        if (!flag(data, 'truncated')) break
      }
      this.since = cursor
      const now = Date.now()
      const day = todayIn(str(api.user, 'timezone', 'UTC'))
      if (changed || day !== this.day || now - this.last >= 60000) {
        this.day = day
        this.last = now
        api.onChange()
      }
      this.onStatus(false)
    } catch {
      if (epoch === this.epoch) this.onStatus(true)
    } finally {
      if (epoch === this.epoch) {
        this.running = false
        if (this.queued) {
          this.queued = false
          this.pull()
        }
      }
    }
  }
}

export const sync = new ForegroundSync()
