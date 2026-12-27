import { common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { formBindingData, formProvider } from '@kit.FormKit'
import { api } from '../core/Api'
import { Obj, num, obj, rows, str } from '../core/Json'
import { vLog } from '../core/Log'
import { PRIVACY_VERSION } from '../core/Privacy'
import { calendarDays, calendarPath, listPath, localStamp, todayIn } from '../features/tasks/Model'
import {
  WidgetSnapshot,
  applyOptimisticComplete,
  buildWidgetSnapshot,
  dimensionName,
  emptyWidgetSnapshot,
  toFormPayload
} from './WidgetModel'

const PREF_NAME = 'vital_widget_v1'
const SNAPSHOT_KEY = 'snapshot'
const FORMS_KEY = 'forms'
const DEVICE_PREF = 'vital_device'

function openStore(context: common.Context, name: string): preferences.Preferences | undefined {
  try {
    preferences.removePreferencesFromCacheSync(context, { name: name })
  } catch {}
  try {
    return preferences.getPreferencesSync(context, { name: name })
  } catch (e) {
    vLog.warn('WidgetStore', 'openStore failed for ' + name, e as Error)
    return undefined
  }
}

export function widgetPrivacyAccepted(context: common.Context): boolean {
  const store = openStore(context, DEVICE_PREF)
  if (!store) return false
  try {
    return store.getSync('privacy.version', '') === PRIVACY_VERSION
  } catch {
    return false
  }
}

export function readWidgetSnapshot(context: common.Context): WidgetSnapshot {
  const store = openStore(context, PREF_NAME)
  if (store) {
    try {
      const raw = store.getSync(SNAPSHOT_KEY, '') as string
      if (raw) {
        const parsed = JSON.parse(raw) as WidgetSnapshot
        if (parsed && typeof parsed.today === 'string') return parsed
      }
    } catch {}
  }
  return emptyWidgetSnapshot(false)
}

export function writeWidgetSnapshot(context: common.Context, snapshot: WidgetSnapshot): void {
  const store = openStore(context, PREF_NAME)
  if (!store) return
  try {
    store.putSync(SNAPSHOT_KEY, JSON.stringify(snapshot))
    store.flushSync()
  } catch {}
}

export function readFormDimensions(context: common.Context): Record<string, string> {
  const store = openStore(context, PREF_NAME)
  if (!store) return {}
  try {
    const raw = store.getSync(FORMS_KEY, '{}') as string
    const parsed = JSON.parse(raw) as Record<string, string>
    return parsed && typeof parsed === 'object' ? parsed : {}
  } catch {
    return {}
  }
}

function writeFormDimensions(context: common.Context, map: Record<string, string>): void {
  const store = openStore(context, PREF_NAME)
  if (!store) return
  try {
    store.putSync(FORMS_KEY, JSON.stringify(map))
    store.flushSync()
  } catch {}
}

export function registerForm(context: common.Context, formId: string, dimension: number | string | undefined): string {
  const dim = dimensionName(dimension)
  if (!formId) return dim
  const map = readFormDimensions(context)
  map[formId] = dim
  writeFormDimensions(context, map)
  return dim
}

export function unregisterForm(context: common.Context, formId: string): void {
  if (!formId) return
  const map = readFormDimensions(context)
  const keys = Object.keys(map)
  if (!keys.includes(formId)) return
  const next: Record<string, string> = {}
  for (const key of keys) {
    if (key !== formId) next[key] = map[key]
  }
  writeFormDimensions(context, next)
}

export function createCardBinding(snapshot: WidgetSnapshot, dimension: string): formBindingData.FormBindingData {
  return formBindingData.createFormBindingData(toFormPayload(snapshot, dimension))
}

export async function pushSnapshotToAllForms(context: common.Context, snapshot: WidgetSnapshot): Promise<void> {
  const map = readFormDimensions(context)
  try {
    const running = await formProvider.getPublishedRunningFormInfos()
    let changed = false
    for (const info of running) {
      if (info.formId && !map[info.formId]) {
        map[info.formId] = '2*4'
        changed = true
      }
    }
    if (changed) writeFormDimensions(context, map)
  } catch {}

  const ids = Object.keys(map)
  for (const id of ids) {
    try {
      await formProvider.updateForm(id, createCardBinding(snapshot, map[id]))
    } catch (e) {
      vLog.warn('WidgetStore', 'updateForm failed', e as Error)
      // Form may have been removed while app was inactive; keep registry tidy on next lifecycle event.
    }
  }
}

export async function clearWidgets(context: common.Context): Promise<void> {
  const empty = emptyWidgetSnapshot(false)
  writeWidgetSnapshot(context, empty)
  await pushSnapshotToAllForms(context, empty)
}

async function ensureSession(context: common.Context): Promise<boolean> {
  if (!widgetPrivacyAccepted(context)) return false
  if (api.hello() && str(api.user, 'id')) return true
  try {
    return await api.restore()
  } catch {
    return false
  }
}

async function hasActiveForms(context: common.Context, targetFormId: string): Promise<boolean> {
  if (targetFormId) return true
  const map = readFormDimensions(context)
  if (Object.keys(map).length > 0) return true
  try {
    const running = await formProvider.getPublishedRunningFormInfos()
    if (running.length > 0) {
      let changed = false
      for (const info of running) {
        if (info.formId && !map[info.formId]) {
          map[info.formId] = '2*4'
          changed = true
        }
      }
      if (changed) writeFormDimensions(context, map)
      return true
    }
  } catch {}
  return false
}

let syncing: boolean = false
let queued: boolean = false
let completing: number = 0
let refreshVersion: number = 0

export async function refreshWidgets(context: common.Context, targetFormId: string = ''): Promise<WidgetSnapshot> {
  if (completing > 0 || syncing) {
    queued = true
    return readWidgetSnapshot(context)
  }
  syncing = true
  try {
    if (!(await hasActiveForms(context, targetFormId))) {
      return readWidgetSnapshot(context)
    }
    const version = ++refreshVersion
    const signedIn = await ensureSession(context)
    if (completing > 0 || version !== refreshVersion) return readWidgetSnapshot(context)
    if (!signedIn) {
      const guest = emptyWidgetSnapshot(false)
      writeWidgetSnapshot(context, guest)
      await pushSnapshotToAllForms(context, guest)
      return guest
    }
    const zone = str(api.user, 'timezone', 'Asia/Shanghai') || 'Asia/Shanghai'
    const firstWeekday = num(api.user, 'weekStartsOn', num(obj(api.user, 'preferences'), 'firstWeekday', 1))
    const today = todayIn(zone)
    const monthDays = calendarDays(today, 'month', firstWeekday === 1 ? 1 : 0)

    const results = await Promise.all([
      api.get('/today'),
      api.get(calendarPath(monthDays, zone)).catch((): Obj => ({})),
      api.get('/habits').catch((): Obj => ({})),
      api.get(listPath('smart:done')).catch((): Obj => ({}))
    ])
    if (completing > 0 || version !== refreshVersion) return readWidgetSnapshot(context)

    const todayTasks = rows(results[0], 'tasks')
    const monthTasks = rows(results[1], 'instances').map((inst: Obj): Obj => {
      const mapped: Obj = {}
      for (const k of Object.keys(inst)) mapped[k] = inst[k]
      if (!mapped.id && mapped.taskId) mapped.id = mapped.taskId
      if (!mapped.startAt && typeof mapped.occurrenceAt === 'string' && mapped.occurrenceAt) {
        mapped.startAt = mapped.occurrenceAt
      }
      return mapped
    })
    const habits = rows(results[2])
    const doneToday = rows(results[3]).filter((task: Obj) =>
      !task.habitId && task.status === 'done' && localStamp(str(task, 'completedAt'), zone).slice(0, 10) === today
    ).length

    const snapshot = buildWidgetSnapshot(todayTasks, monthTasks, habits, zone, firstWeekday, doneToday, today)
    writeWidgetSnapshot(context, snapshot)
    await pushSnapshotToAllForms(context, snapshot)
    if (targetFormId) {
      const dims = readFormDimensions(context)
      try {
        await formProvider.updateForm(targetFormId, createCardBinding(snapshot, dims[targetFormId] || '2*4'))
      } catch (e) {
        vLog.warn('WidgetStore', 'target updateForm failed', e as Error)
      }
    }
    return snapshot
  } catch (e) {
    vLog.warn('WidgetStore', 'refreshWidgets failed', e as Error)
    return readWidgetSnapshot(context)
  } finally {
    syncing = false
    if (queued && completing === 0) {
      queued = false
      refreshWidgets(context).catch(() => {})
    }
  }
}

export async function completeTaskFromWidget(context: common.Context, taskId: string): Promise<void> {
  if (!taskId || !widgetPrivacyAccepted(context)) return
  completing++
  refreshVersion++
  const before = readWidgetSnapshot(context)
  const optimistic = applyOptimisticComplete(before, taskId)
  writeWidgetSnapshot(context, optimistic)
  await pushSnapshotToAllForms(context, optimistic)

  let completed = false
  try {
    const signedIn = await ensureSession(context)
    if (!signedIn) {
      writeWidgetSnapshot(context, before)
      await pushSnapshotToAllForms(context, before)
      return
    }
    await api.post('/tasks/' + encodeURIComponent(taskId) + '/complete', {})
    completed = true
  } catch (e) {
    vLog.warn('WidgetStore', 'completeTaskFromWidget failed', e as Error)
    writeWidgetSnapshot(context, before)
    await pushSnapshotToAllForms(context, before)
  } finally {
    completing = Math.max(0, completing - 1)
  }
  if (completed && completing === 0) {
    queued = false
    await refreshWidgets(context)
  } else if (completing === 0 && queued) {
    queued = false
    refreshWidgets(context).catch(() => {})
  }
}
