import { common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { formBindingData, formProvider } from '@kit.FormKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { api, createFormApi, VitalApi } from '../core/Api'
import { readText, removeFile, replaceText } from '../core/LocalFile'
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
const FORMS_KEY = 'forms'
interface WidgetOwner {
  id: string
  session: string
  privacy: string
}

let uiSession = ''
let formSession = ''
let formApi: VitalApi | undefined = undefined
let syncing = 0
let completionTail: Promise<void> = Promise.resolve()
const pendingCompletions: Map<string, Promise<void>> = new Map()
let queued = false
let completing: number = 0
let refreshVersion = 0
let lastRevision = ''

function marker(context: common.Context): string {
  return context.filesDir + '/widget-owner.json'
}

function cachePath(context: common.Context, session: string): string {
  return context.filesDir + '/widget-' + session + '.json'
}

// The UI and extension share files but not JS globals. Use a stable lock inode:
// never lock a snapshot that replaceText will rename, or hold a lock over HTTP.
async function withWidgetLock(context: common.Context, action: () => void): Promise<boolean> {
  try {
    const lock = await fs.open(context.filesDir + '/widget.lock', fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
    try {
      await lock.lock(true)
      try { action() } finally { lock.unlock() }
    } finally {
      await fs.close(lock)
    }
    return true
  } catch (e) {
    vLog.warn('WidgetStore', 'snapshot lock or write failed', e as Error)
    return false
  }
}

function retireSnapshot(context: common.Context, session: string): void {
  const path = cachePath(context, session)
  removeFile(path + '.latest')
  removeFile(path)
}

function ownerOf(context: common.Context): WidgetOwner | undefined {
  try {
    const raw = readText(marker(context))
    if (!raw) return undefined
    const owner = JSON.parse(raw) as WidgetOwner
    if (owner.privacy === PRIVACY_VERSION && owner.id && /^[a-fA-F0-9-]+$/.test(owner.session)) return owner
  } catch {}
  return undefined
}

// Only the consenting, authenticated UI creates a generation. Never adopt an
// earlier generation, even when the same account signs back in.
export function beginWidgets(context: common.Context): void {
  const id = str(api.user, 'id')
  if (!id || !api.hello()) return
  const prior = ownerOf(context)
  if (prior && prior.id === id && prior.session === uiSession) return
  refreshVersion++
  syncing = 0
  queued = false
  uiSession = ''
  removeFile(marker(context))
  if (prior) retireSnapshot(context, prior.session)
  try {
    const next: WidgetOwner = { id: id, session: util.generateRandomUUID(true), privacy: PRIVACY_VERSION }
    replaceText(marker(context), JSON.stringify(next))
    uiSession = next.session
  } catch (e) {
    vLog.warn('WidgetStore', 'cannot create widget session', e as Error)
  }
}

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

export function readWidgetSnapshot(context: common.Context): WidgetSnapshot {
  const owner = ownerOf(context)
  if (owner) {
    try {
      const raw = readText(cachePath(context, owner.session))
      if (raw) {
        const parsed = JSON.parse(raw) as WidgetSnapshot
        if (parsed && typeof parsed.today === 'string' && ownerOf(context)?.session === owner.session) return parsed
      }
    } catch {}
  }
  return emptyWidgetSnapshot(false)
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
    store.deleteSync('snapshot') // retire the unscoped v1 snapshot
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

// Reconcile an update already in flight when logout, switch or completion overtakes it.
export async function publishCard(context: common.Context, id: string, dimension: string): Promise<void> {
  let session = ownerOf(context)?.session
  let version = refreshVersion
  while (true) {
    const snapshot = readWidgetSnapshot(context)
    try {
      await formProvider.updateForm(id, createCardBinding(snapshot, dimension))
    } catch (e) {
      vLog.warn('WidgetStore', 'updateForm failed', e as Error)
    }
    const latest = ownerOf(context)?.session
    if (session === latest && version === refreshVersion &&
      snapshot.revision === readWidgetSnapshot(context).revision) return
    session = latest
    version = refreshVersion
  }
}

async function activeForms(context: common.Context, target: string): Promise<Record<string, string>> {
  const map = readFormDimensions(context)
  if (target && !map[target]) map[target] = '2*4'
  try {
    const running = await formProvider.getPublishedRunningFormInfos()
    for (const info of running) {
      if (info.formId && !map[info.formId]) map[info.formId] = '2*4'
    }
  } catch {}
  // Only the extension's register/unregister callbacks write the dimension registry.
  return map
}

async function publish(context: common.Context, map: Record<string, string>): Promise<void> {
  await Promise.all(Object.keys(map).map((id: string) => publishCard(context, id, map[id])))
}

export async function clearWidgets(context: common.Context): Promise<void> {
  const owner = ownerOf(context)
  refreshVersion++
  syncing = 0
  queued = false
  uiSession = ''
  formApi = undefined
  formSession = ''
  removeFile(marker(context))
  if (owner) retireSnapshot(context, owner.session)
  await publish(context, await activeForms(context, ''))
}

function clientFor(context: common.Context, owner: WidgetOwner): VitalApi {
  if (owner.session === uiSession) return api
  if (!formApi || formSession !== owner.session) {
    formSession = owner.session
    formApi = createFormApi(() => ownerOf(context)?.session === owner.session)
    formApi.addExpiredListener(() => {
      if (ownerOf(context)?.session !== owner.session) return
      retireSnapshot(context, owner.session)
      activeForms(context, '').then((map: Record<string, string>) => publish(context, map)).catch(() => {})
    })
  }
  return formApi
}

function current(context: common.Context, owner: WidgetOwner, client: VitalApi, version: number): boolean {
  return version === refreshVersion && ownerOf(context)?.session === owner.session &&
    str(client.user, 'id') === owner.id && Boolean(client.hello())
}

async function ensureSession(context: common.Context, owner: WidgetOwner, client: VitalApi,
  map: Record<string, string>): Promise<boolean> {
  if (!client.hello() && client !== api) await client.restore()
  if (client.hello() && str(client.user, 'id') === owner.id) return true
  if (ownerOf(context)?.session === owner.session) {
    retireSnapshot(context, owner.session)
    await publish(context, Object.keys(map).length ? map : await activeForms(context, ''))
  }
  return false
}

async function reserveRefresh(context: common.Context, owner: WidgetOwner, client: VitalApi,
  version: number): Promise<string> {
  let ticket = ''
  const path = cachePath(context, owner.session) + '.latest'
  const locked = await withWidgetLock(context, () => {
    if (!current(context, owner, client, version)) return
    ticket = util.generateRandomUUID(true)
    replaceText(path, ticket)
    if (ownerOf(context)?.session !== owner.session) removeFile(path)
  })
  return locked ? ticket : ''
}

// A confirmed write supersedes any older reads. A refresh can only commit if
// no other process has started a newer read or acknowledged a write since.
async function commit(context: common.Context, owner: WidgetOwner, client: VitalApi, version: number,
  ticket: string, snapshot: WidgetSnapshot | null, completedId: string = ''): Promise<boolean> {
  let written = false
  const path = cachePath(context, owner.session)
  const locked = await withWidgetLock(context, () => {
    if (!current(context, owner, client, version)) return
    if (completedId) replaceText(path + '.latest', ticket)
    else if (readText(path + '.latest') !== ticket) return
    const next = snapshot ?? applyOptimisticComplete(readWidgetSnapshot(context), completedId)
    if (!next.signedIn) return
    next.revision = ticket
    replaceText(path, JSON.stringify(next))
    if (ownerOf(context)?.session !== owner.session) {
      retireSnapshot(context, owner.session)
      return
    }
    lastRevision = ticket
    written = true
  })
  return locked && written
}

export async function refreshWidgets(context: common.Context, targetFormId: string = ''): Promise<WidgetSnapshot> {
  if (completing > 0 || syncing !== 0) {
    queued = true
    return readWidgetSnapshot(context)
  }
  const version = ++refreshVersion
  syncing = version
  const owner = ownerOf(context)
  try {
    const map = await activeForms(context, targetFormId)
    if (!Object.keys(map).length || version !== refreshVersion) return readWidgetSnapshot(context)
    if (!owner) {
      await publish(context, map)
      return readWidgetSnapshot(context)
    }
    if (ownerOf(context)?.session !== owner.session) return readWidgetSnapshot(context)
    const client = clientFor(context, owner)
    if (!(await ensureSession(context, owner, client, map)) || !current(context, owner, client, version)) return readWidgetSnapshot(context)
    const ticket = await reserveRefresh(context, owner, client, version)
    if (!ticket || !current(context, owner, client, version)) return readWidgetSnapshot(context)
    const previous = readWidgetSnapshot(context)
    // A commit from the other process may be newer than this process's HTTP cache.
    if (previous.revision && previous.revision !== lastRevision) client.clearSharedCache()
    const zone = str(client.user, 'timezone', 'Asia/Shanghai') || 'Asia/Shanghai'
    const firstWeekday = num(client.user, 'weekStartsOn', num(obj(client.user, 'preferences'), 'firstWeekday', 1))
    const today = todayIn(zone)
    const monthDays = calendarDays(today, 'month', firstWeekday === 1 ? 1 : 0)

    const sameDay = previous.signedIn && previous.today === today && previous.timezone === zone
    const results = await Promise.all([
      client.getShared('/today'),
      client.getShared(calendarPath(monthDays, zone)).catch((): Obj => ({})),
      client.getShared('/habits').catch((): Obj => ({}))
    ])
    if (!current(context, owner, client, version)) return readWidgetSnapshot(context)
    let doneToday = num(results[0], 'doneTodayCount', -1)
    if (doneToday < 0) {
      // Compatibility with servers predating dashboard totals.
      try {
        const done = await client.getShared(listPath('smart:done'))
        doneToday = rows(done).filter((task: Obj) =>
          !task.habitId && task.status === 'done' && localStamp(str(task, 'completedAt'), zone).slice(0, 10) === today
        ).length
      } catch {
        if (sameDay) doneToday = previous.doneCount
      }
    }
    if (!current(context, owner, client, version) || todayIn(zone) !== today) return readWidgetSnapshot(context)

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
    const snapshot = buildWidgetSnapshot(todayTasks, monthTasks, habits, zone, firstWeekday, doneToday, today,
      num(results[0], 'taskTotal', -1))
    if (sameDay && !Array.isArray(results[2].items)) {
      snapshot.habitDone = previous.habitDone
      snapshot.habitTotal = previous.habitTotal
    }
    if (sameDay && !Array.isArray(results[1].instances)) {
      snapshot.schedule = previous.schedule
      if (previous.weekdays[0] === snapshot.weekdays[0]) snapshot.calendarCells = previous.calendarCells
    }
    if (await commit(context, owner, client, version, ticket, snapshot)) await publish(context, map)
    return readWidgetSnapshot(context)
  } catch (e) {
    vLog.warn('WidgetStore', 'refreshWidgets failed', e as Error)
    return readWidgetSnapshot(context)
  } finally {
    if (syncing === version) syncing = 0
    if (syncing === 0 && queued && completing === 0) {
      queued = false
      refreshWidgets(context).catch(() => {})
    }
  }
}

export async function completeTaskFromWidget(context: common.Context, taskId: string): Promise<void> {
  const owner = ownerOf(context)
  if (!taskId || !owner) return
  const key = owner.session + ':' + taskId
  const pending = pendingCompletions.get(key)
  if (pending) return pending
  // Queue only the writes. Neither updateForm nor the dashboard round-trip
  // may hold up the next tap within the extension's short lifetime.
  completing++
  const operation = completionTail.then(() => completeOne(context, taskId, owner))
  completionTail = operation.catch(() => {})
  pendingCompletions.set(key, operation)
  try {
    await operation
  } finally {
    pendingCompletions.delete(key)
    completing--
    if (completing === 0 && queued) {
      queued = false
      await refreshWidgets(context)
    }
  }
}

async function completeOne(context: common.Context, taskId: string, owner: WidgetOwner): Promise<void> {
  if (ownerOf(context)?.session !== owner.session) return
  const client = clientFor(context, owner)
  const version = ++refreshVersion
  try {
    if (!(await ensureSession(context, owner, client, {})) || !current(context, owner, client, version)) return
    // Never persist a success before the server confirms it. If the extension
    // is killed during the POST the original row remains available for retry.
    await client.post('/tasks/' + encodeURIComponent(taskId) + '/complete', {})
    if (!current(context, owner, client, version)) return
    queued = true
    if (await commit(context, owner, client, version, util.generateRandomUUID(true), null, taskId)) {
      activeForms(context, '').then((map: Record<string, string>) => publish(context, map)).catch(() => {})
    }
  } catch (e) {
    vLog.warn('WidgetStore', 'completeTaskFromWidget failed', e as Error)
  }
}
