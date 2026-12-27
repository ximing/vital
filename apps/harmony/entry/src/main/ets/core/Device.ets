import { abilityAccessCtrl, bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { calendarManager } from '@kit.CalendarKit'
import { notificationManager } from '@kit.NotificationKit'
import { pushService } from '@kit.PushKit'
import { util } from '@kit.ArkTS'
import { api } from './Api'
import { vLog } from './Log'
import { PRIVACY_VERSION } from './Privacy'
import { PushBinding } from './PushBinding'
import { sync } from './Sync'
import { tabs } from './Workspace'
import { Obj, str, num } from './Json'
import { atZone, localStamp, shiftDay, todayIn } from '../features/tasks/Model'

const LAST_TAB_KEY: string = 'nav.lastTab'
const CACHED_USER_KEY: string = 'session.cachedUser'

class Device {
  private timer: number = -1
  private active: boolean = false
  private context?: common.UIAbilityContext
  private store?: preferences.Preferences
  private syncing: boolean = false
  private binding: PushBinding = new PushBinding({
    owner: (): string => str(api.user, 'id'),
    enabled: (): boolean => this.enabled('notifications'),
    currentId: (): string => {
      try { return this.store?.getSync(this.key('pushDevice'), '') as string || '' } catch { return '' }
    },
    saveId: (id: string): void => { this.remember(this.key('pushDevice'), id) },
    saveEnabled: (on: boolean): void => { this.remember(this.key('notifications'), on ? 'yes' : '') },
    allowed: (): Promise<boolean> => this.notificationsAllowed(),
    prompt: async (): Promise<void> => {
      if (this.context) await notificationManager.requestEnableNotification(this.context)
    },
    acquire: (): Promise<string> => pushService.getToken(),
    invalidate: (): Promise<void> => pushService.deleteToken(),
    attach: async (token: string): Promise<string> => {
      const result = await api.post('/push-devices', { provider: 'harmony', token: token })
      return str(result, 'id')
    },
    detach: async (id: string): Promise<void> => {
      await api.del('/push-devices/' + encodeURIComponent(id))
    }
  })
  private lastSnapshot: string = ''
  private lastUpload: number = 0
  private pushInterestSlot: (enabled: boolean) => void = () => {}
  private calendarSlot: (message: string) => void = () => {}
  private pushInterestListeners: Set<(enabled: boolean) => void> = new Set()
  private calendarListeners: Set<(message: string) => void> = new Set()

  get onPushInterest(): (enabled: boolean) => void {
    return (enabled: boolean) => {
      this.notifyPushInterest(enabled)
    }
  }

  set onPushInterest(fn: (enabled: boolean) => void) {
    this.pushInterestSlot = fn
  }

  get onCalendar(): (message: string) => void {
    return (message: string) => {
      this.notifyCalendar(message)
    }
  }

  set onCalendar(fn: (message: string) => void) {
    this.calendarSlot = fn
  }

  addPushInterestListener(fn: (enabled: boolean) => void): () => void {
    this.pushInterestListeners.add(fn)
    return () => {
      this.pushInterestListeners.delete(fn)
    }
  }

  addCalendarListener(fn: (message: string) => void): () => void {
    this.calendarListeners.add(fn)
    return () => {
      this.calendarListeners.delete(fn)
    }
  }

  private notifyPushInterest(enabled: boolean): void {
    try { this.pushInterestSlot(enabled) } catch {}
    this.pushInterestListeners.forEach((listener: (on: boolean) => void) => {
      try { listener(enabled) } catch {}
    })
  }

  private notifyCalendar(message: string): void {
    try { this.calendarSlot(message) } catch {}
    this.calendarListeners.forEach((listener: (msg: string) => void) => {
      try { listener(message) } catch {}
    })
  }

  init(context: common.UIAbilityContext): void {
    this.context = context
    try {
      this.store = preferences.getPreferencesSync(context, { name: 'vital_device' })
    } catch (e) {
      vLog.warn('Device', 'getPreferencesSync failed', e as Error)
      // Start in system mode without opting into device services when preferences are unavailable.
      this.store = undefined
      return
    }
    const preferred = this.mode()
    if (preferred !== 'system') {
      try {
        this.applyMode(preferred)
      } catch (e) {
        vLog.warn('Device', 'applyMode failed on init', e as Error)
      }
    }
  }

  private remember(key: string, value: string): void {
    try {
      if (!this.store) throw new Error('偏好不可用')
      this.store.putSync(key, value)
      this.store.flushSync()
    } catch (e) {
      vLog.warn('Device', 'remember failed for ' + key, e as Error)
      throw new Error('未能保存本机设置，请稍后重试')
    }
  }

  lastTab(): string {
    try {
      const saved = this.store?.getSync(LAST_TAB_KEY, '') as string || ''
      return tabs.includes(saved) ? saved : 'today'
    } catch (e) {
      vLog.warn('Device', 'read lastTab failed', e as Error)
      return 'today'
    }
  }

  saveLastTab(route: string): void {
    if (!tabs.includes(route) || !this.store) return
    try {
      this.store.putSync(LAST_TAB_KEY, route)
      this.store.flushSync()
    } catch (e) {
      vLog.warn('Device', 'saveLastTab failed', e as Error)
    }
  }

  clearLastTab(): void {
    if (!this.store) return
    try {
      this.store.putSync(LAST_TAB_KEY, '')
      this.store.flushSync()
    } catch (e) {
      vLog.warn('Device', 'clearLastTab failed', e as Error)
    }
  }

  // Persist only non-sensitive profile metadata for offline read-only cold start.
  cacheUserProfile(user: Obj): void {
    const id = str(user, 'id')
    if (!id || !this.store) return
    const profile: Obj = {
      id: id,
      displayName: str(user, 'displayName'),
      email: str(user, 'email'),
      timezone: str(user, 'timezone', 'Asia/Shanghai'),
      weekStartsOn: num(user, 'weekStartsOn', 1),
      avatarUrl: str(user, 'avatarUrl')
    }
    try {
      this.store.putSync(CACHED_USER_KEY, JSON.stringify(profile))
      this.store.flushSync()
    } catch (e) {
      vLog.warn('Device', 'cacheUserProfile failed', e as Error)
    }
  }

  readCachedUserProfile(): Obj | null {
    if (!this.store) return null
    try {
      const raw = this.store.getSync(CACHED_USER_KEY, '') as string || ''
      if (!raw) return null
      const parsed = JSON.parse(raw) as Obj
      if (parsed && typeof parsed === 'object' && typeof parsed.id === 'string' && parsed.id.length > 0) {
        return parsed
      }
      return null
    } catch (e) {
      vLog.warn('Device', 'readCachedUserProfile failed', e as Error)
      return null
    }
  }

  clearCachedUserProfile(): void {
    if (!this.store) return
    try {
      this.store.putSync(CACHED_USER_KEY, '')
      this.store.flushSync()
    } catch (e) {
      vLog.warn('Device', 'clearCachedUserProfile failed', e as Error)
    }
  }

  privacyAccepted(): boolean {
    try {
      return this.store?.getSync('privacy.version', '') === PRIVACY_VERSION
    } catch {
      return false
    }
  }

  acceptPrivacy(): void {
    this.remember('privacy.version', PRIVACY_VERSION)
  }

  mode(): string {
    try {
      return this.store?.getSync('mode', 'system') as string || 'system'
    } catch {
      return 'system'
    }
  }

  setMode(mode: string): void {
    this.applyMode(mode)
    this.remember('mode', mode)
  }

  private applyMode(mode: string): void {
    const color = mode === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
    try {
      this.context?.getApplicationContext().setColorMode(color)
    } catch {
      throw new Error('切换外观失败')
    }
  }

  private key(scope: string): string {
    return scope + '.' + str(api.user, 'id')
  }

  enabled(scope: string): boolean {
    try {
      return this.store?.getSync(this.key(scope), '') === 'yes'
    } catch {
      return false
    }
  }

  start(): void {
    if (this.active || !api.hello() || !this.privacyAccepted()) return
    this.active = true
    this.timer = setInterval(() => { this.calendar() }, 30000)
    this.calendar()
    if (this.enabled('notifications')) this.notifications(true, false).catch(() => {})
  }

  stop(): void {
    this.active = false
    clearInterval(this.timer)
    this.timer = -1
    this.lastSnapshot = ''
  }

  async disconnect(): Promise<void> {
    this.stop()
    this.clearCachedUserProfile()
    this.clearLastTab()
    this.onPushInterest(false)
    await this.binding.reset()
    try {
      await notificationManager.setBadgeNumber(0)
    } catch (e) {
      vLog.warn('Device', 'clear badge on disconnect failed', e as Error)
    }
  }

  async notificationsAllowed(): Promise<boolean> {
    try { return await notificationManager.isNotificationEnabled() } catch {
      throw new Error('暂时无法读取通知权限，请稍后重试')
    }
  }

  async openNotificationSettings(): Promise<void> {
    if (!this.context) return
    try { await notificationManager.openNotificationSettings(this.context) } catch {
      throw new Error('请从系统设置中打开 Vital 的通知权限')
    }
  }

  tokenUpdated(token: string): void {
    if (token && this.privacyAccepted() && this.enabled('notifications')) this.binding.enable(false, token).catch(() => {})
  }

  async notifications(on: boolean, ask: boolean = true): Promise<void> {
    if (!this.context || !this.privacyAccepted()) return
    if (on) await this.binding.enable(ask)
    else await this.binding.disable()
    this.onPushInterest(this.enabled('notifications'))
    sync.badge()
  }

  async detachNotifications(): Promise<void> {
    await this.binding.detach().catch(() => {})
  }

  calendarAvailable(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_REQUESTED_PERMISSION)
      return info.reqPermissionDetails.some(permission => permission.name === 'ohos.permission.READ_WHOLE_CALENDAR')
    } catch {
      return false
    }
  }

  async calendarGranted(): Promise<boolean> {
    if (!this.context || !this.calendarAvailable()) return false
    try {
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        this.context.applicationInfo.accessTokenId, 'ohos.permission.READ_WHOLE_CALENDAR') === 0
    } catch {
      return false
    }
  }

  async requestCalendarSettings(): Promise<boolean> {
    if (!this.context || !this.calendarAvailable()) return false
    if (await this.calendarGranted()) return true
    try {
      await abilityAccessCtrl.createAtManager().requestPermissionOnSetting(
        this.context, ['ohos.permission.READ_WHOLE_CALENDAR'])
    } catch {
      return false
    }
    return this.calendarGranted()
  }

  async useCalendar(enabled: boolean): Promise<void> {
    if (!this.context) return
    const key = this.key('calendar')
    if (enabled && !this.calendarAvailable()) throw new Error('当前安装包支持手动导入日程')
    if (enabled && !(await this.calendarGranted())) {
      const manager = abilityAccessCtrl.createAtManager()
      try {
        const request = await manager.requestPermissionsFromUser(this.context, ['ohos.permission.READ_WHOLE_CALENDAR'])
        if (request.authResults[0] !== 0) throw new Error('未授权日历')
      } catch {
        throw new Error('未获日历权限，可在系统设置中允许 Vital 读取日历')
      }
    }
    this.remember(key, enabled ? 'yes' : '')
    this.lastSnapshot = ''
    if (enabled) await this.calendar()
    else this.onCalendar('已停止同步，现有任务保留')
  }

  private async calendar(): Promise<void> {
    if (!this.context || !this.active || !this.enabled('calendar') || this.syncing || !this.calendarAvailable()) return
    this.syncing = true
    const owner = str(api.user, 'id')
    try {
      const tokenId = this.context.applicationInfo.accessTokenId
      if (abilityAccessCtrl.createAtManager().checkAccessTokenSync(tokenId, 'ohos.permission.READ_WHOLE_CALENDAR') !== 0) {
        this.onCalendar('没有日历权限，已暂停同步')
        return
      }
      const zone = str(api.user, 'timezone', 'UTC')
      const day = todayIn(zone)
      const start = atZone(day, zone)
      const end = atZone(shiftDay(day, 8), zone)
      const startMs = Date.parse(start)
      const endMs = Date.parse(end)
      const queryStartMs = Date.parse(atZone(shiftDay(day, -7), zone))
      const calendars = await calendarManager.getCalendarManager(this.context).getAllCalendars()
      if (!calendars.length) throw new Error('未找到可读日历，保留原有任务')
      let installation = this.store?.getSync('calendar.id', '') as string
      if (!installation) {
        installation = util.generateRandomUUID(true)
        this.remember('calendar.id', installation)
      }
      const items: Obj[] = []
      const keys: Set<string> = new Set()
      for (const calendar of calendars) {
        if (items.length >= 200) break
        const events = await calendar.queryEventInstances(queryStartMs, endMs)
        for (const event of events) {
          if (items.length >= 200) break
          if (event.id === undefined || !Number.isFinite(event.startTime)) continue
          const hasEnd = Number.isFinite(event.endTime) && event.endTime > event.startTime
          const eventEnd = hasEnd ? event.endTime : event.startTime + 1
          if (!(eventEnd > startMs && event.startTime < endMs)) continue
          const title = (event.title || '').trim()
          if (!title) continue
          const instant = new Date(event.startTime).toISOString()
          const dayKey = event.recurrenceRule ? ':' + localStamp(instant, zone).slice(0, 10) : ''
          const key = 'harmony:' + installation + ':' + calendar.id + ':' + event.id + dayKey
          if (keys.has(key)) continue
          keys.add(key)
          items.push({ key: key, title: title.slice(0, 500), start: instant,
            end: hasEnd ? new Date(event.endTime).toISOString() : null,
            allDay: event.isAllDay === true })
        }
      }
      // Permission can be revoked while the calendar provider is still enumerating.
      if (!this.active || !this.enabled('calendar') || owner !== str(api.user, 'id') ||
        abilityAccessCtrl.createAtManager().checkAccessTokenSync(tokenId, 'ohos.permission.READ_WHOLE_CALENDAR') !== 0) return
      const input: Obj = { source: 'harmony', installationId: installation, windowStart: start, windowEnd: end, events: items }
      const snapshot = JSON.stringify(input)
      if (this.lastSnapshot === snapshot && Date.now() - this.lastUpload < 300000) return
      const result = await api.post('/tasks/device-calendar', input)
      this.lastSnapshot = snapshot
      this.lastUpload = Date.now()
      this.onCalendar('未来八天已同步，共 ' + items.length + ' 项日程')
      if (num(result, 'created') + num(result, 'updated') + num(result, 'removed') > 0) api.onChange('tasks')
    } catch (e) {
      vLog.warn('Device', 'calendar sync failed', e as Error)
      if (owner === str(api.user, 'id')) this.onCalendar('日历同步暂停 · ' + (e as Error).message)
    } finally {
      this.syncing = false
    }
  }
}

export const device = new Device()
