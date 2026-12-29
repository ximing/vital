import { webSocket } from '@kit.NetworkKit'
import { notificationManager } from '@kit.NotificationKit'
import { ApiError, api, apiOrigin } from './Api'
import { Obj, obj, rows, str, flag, num } from './Json'
import { vLog } from './Log'
import { atZone, shiftDay, todayIn } from '../features/tasks/Model'

export interface SyncDelta {
  tasks: Obj[]
  inbox: Obj[]
  reports: Obj[]
  dayChanged: boolean
  cursor: string
}

// A sync delta invalidates list projections. Editors own their draft and never receive
// the shortened sync row in place of a full article or report.
class ForegroundSync {
  private epoch: number = 0
  private timer: number = -1
  private retry: number = -1
  private ready: boolean = false
  private failed: boolean = false
  private handshake: number = -1
  private retryDelay: number = 1000
  private readonly maxRetryDelay: number = 15000
  private readonly fallbackMs: number = 15000
  private readonly healthyMs: number = 120000
  private running: boolean = false
  private queued: boolean = false
  private since: string = ''
  private owner: string = ''
  private day: string = ''
  private badgeTimer: number = -1
  private badgeSeq: number = 0
  private lastBadge: number = -1
  private socket: webSocket.WebSocket | null = null
  private statusSlot: (offline: boolean) => void = () => {}
  private statusListeners: Set<(offline: boolean) => void> = new Set()
  private deltaListeners: Set<(delta: SyncDelta) => void> = new Set()

  get onStatus(): (offline: boolean) => void {
    return (offline: boolean) => {
      this.notifyStatus(offline)
    }
  }

  set onStatus(fn: (offline: boolean) => void) {
    this.statusSlot = fn
  }

  addStatusListener(fn: (offline: boolean) => void): () => void {
    this.statusListeners.add(fn)
    return () => {
      this.statusListeners.delete(fn)
    }
  }

  addDeltaListener(fn: (delta: SyncDelta) => void): () => void {
    this.deltaListeners.add(fn)
    return () => {
      this.deltaListeners.delete(fn)
    }
  }

  private notifyStatus(offline: boolean): void {
    this.statusSlot(offline)
    this.statusListeners.forEach((listener: (isOffline: boolean) => void) => {
      try { listener(offline) } catch {}
    })
  }

  private notifyDelta(delta: SyncDelta): void {
    this.deltaListeners.forEach((listener: (d: SyncDelta) => void) => {
      try { listener(delta) } catch {}
    })
  }

  private jitteredDelay(baseMs: number): number {
    const factor = 0.8 + Math.random() * 0.4
    return Math.max(200, Math.round(baseMs * factor))
  }

  // NetworkKit handles protocol Ping/Pong. The hub sends no application messages
  // on an idle connection, so JSON silence alone is not evidence of a dead link.
  private armPoll(): void {
    clearTimeout(this.timer)
    let delay = this.ready && !this.failed ? this.healthyMs : this.fallbackMs
    try {
      const zone = str(api.user, 'timezone', 'UTC')
      const midnight = Date.parse(atZone(shiftDay(todayIn(zone), 1), zone))
      delay = Math.min(delay, Math.max(1000, midnight - Date.now() + 250))
    } catch { /* Some time zones skip midnight. Use the normal interval. */ }
    this.timer = setTimeout(() => {
      this.armPoll()
      this.pull()
    }, delay)
  }

  start(): void {
    if (this.timer !== -1 || !api.hello()) return
    const currentOwner = str(api.user, 'id')
    if (!this.since || this.owner !== currentOwner) {
      this.owner = currentOwner
      this.since = new Date().toISOString()
      this.day = todayIn(str(api.user, 'timezone', 'UTC'))
    } else if (!this.day) {
      this.day = todayIn(str(api.user, 'timezone', 'UTC'))
    }
    this.retryDelay = 1000
    this.armPoll()
    try {
      this.connect(this.epoch)
    } catch (e) {
      vLog.warn('Sync', 'WebSocket connect startup failed', e as Error)
    }
    this.pull()
    this.badge()
  }

  stop(reset: boolean = false): void {
    this.epoch++
    clearTimeout(this.timer)
    clearTimeout(this.retry)
    clearTimeout(this.badgeTimer)
    clearTimeout(this.handshake)
    this.ready = false
    this.failed = false
    this.timer = -1
    this.retry = -1
    this.badgeTimer = -1
    this.badgeSeq++
    this.retryDelay = 1000
    this.running = false
    this.queued = false
    if (reset) {
      this.since = ''
      this.owner = ''
      this.day = ''
      this.lastBadge = -1
    }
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
      clearTimeout(this.handshake)
      if (this.ready) {
        this.ready = false
        this.armPoll()
        this.pull()
      }
      const delay = this.jitteredDelay(this.retryDelay)
      this.retryDelay = Math.min(this.maxRetryDelay, this.retryDelay * 2)
      clearTimeout(this.retry)
      this.retry = setTimeout(() => {
        this.retry = -1
        try {
          this.connect(epoch)
        } catch (e) {
          vLog.warn('Sync', 'WebSocket reconnect attempt failed', e as Error)
        }
      }, delay)
    }
    this.handshake = setTimeout(() => {
      if (this.socket !== ws || this.ready) return
      ws.close().catch(() => {})
      retry()
    }, this.fallbackMs)
    ws.on('open', () => {
      if (this.socket !== ws) return
      ws.send(api.hello()).catch(retry)
    })
    ws.on('message', (err, raw) => {
      if (this.socket !== ws || typeof raw !== 'string') return
      try {
        const type = str(JSON.parse(raw) as Obj, 'type')
        if (type === 'ready' && !this.ready) {
          clearTimeout(this.handshake)
          this.retryDelay = 1000
          this.ready = true
          this.armPoll()
          // Cover the gap between the foreground pull and server subscription.
          this.pull()
        } else if (type === 'invalidate') this.pull()
      } catch (e) {
        vLog.warn('Sync', 'WebSocket message parse failed', e as Error)
      }
    })
    ws.on('close', retry)
    ws.on('error', () => {
      vLog.warn('Sync', 'WebSocket transport error')
      ws.close().catch(() => {})
      retry()
    })
    ws.connect(apiOrigin().replace(/^http/, 'ws') + '/api/v1/sync/events').catch(retry)
  }

  badge(): void {
    clearTimeout(this.badgeTimer)
    const epoch = this.epoch
    this.badgeTimer = setTimeout(() => {
      this.badgeTimer = -1
      this.refreshBadge(epoch)
    }, 500)
  }

  private async refreshBadge(epoch: number): Promise<void> {
    const seq = ++this.badgeSeq
    try {
      if (!(await notificationManager.isNotificationEnabled())) return
      const counts = obj(await api.get('/tasks/counts'), 'counts')
      if (epoch !== this.epoch || seq !== this.badgeSeq) return
      const count = num(counts, 'smart:today')
      if (count === this.lastBadge) return
      await notificationManager.setBadgeNumber(count)
      if (epoch === this.epoch && seq === this.badgeSeq) this.lastBadge = count
    } catch (e) {
      vLog.warn('Sync', 'refreshBadge failed', e as Error)
    }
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
      const taskRows: Obj[] = []
      const inboxRows: Obj[] = []
      const reportRows: Obj[] = []
      let cursor = this.since
      for (let i = 0; i < 8; i++) {
        const data = await api.get('/sync/changes?since=' + encodeURIComponent(cursor))
        if (epoch !== this.epoch) return
        const next = str(data, 'nextSince') || str(data, 'serverTime')
        if (!next || (flag(data, 'truncated') && cursor === next)) throw new Error('无法更新同步位置')
        cursor = next
        const tasks = rows(data, 'tasks')
        const inbox = rows(data, 'inbox')
        const reports = rows(data, 'reports')
        for (const item of tasks) taskRows.push(item)
        for (const item of inbox) inboxRows.push(item)
        for (const item of reports) reportRows.push(item)
        if (!flag(data, 'truncated')) break
        if (i === 7) this.queued = true
      }
      this.since = cursor
      const day = todayIn(str(api.user, 'timezone', 'UTC'))
      const dayChanged = Boolean(this.day && day !== this.day)
      this.day = day
      const tasksChanged = taskRows.length > 0
      const inboxChanged = inboxRows.length > 0
      const reportsChanged = reportRows.length > 0
      if (dayChanged || tasksChanged || inboxChanged || reportsChanged) {
        this.notifyDelta({
          tasks: taskRows,
          inbox: inboxRows,
          reports: reportRows,
          dayChanged: dayChanged,
          cursor: cursor
        })
      }
      if (dayChanged) {
        api.onChange('all')
      } else {
        if (tasksChanged) api.onChange('tasks')
        if (inboxChanged) api.onChange('inbox')
        if (reportsChanged) api.onChange('reports')
      }
      if (this.failed) {
        this.failed = false
        this.armPoll()
      }
      this.onStatus(false)
    } catch (e) {
      if (epoch === this.epoch && !this.failed) {
        this.failed = true
        this.armPoll()
      }
      if (epoch === this.epoch && e instanceof ApiError && (e.status === 0 || e.code === 'NETWORK_ERROR')) {
        this.onStatus(true)
      } else if (epoch === this.epoch) {
        vLog.warn('Sync', 'pull failed', e as Error)
      }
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
