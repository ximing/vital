import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { randomUUID } from 'node:crypto'
import * as json from '../entry/src/main/ets/core/Json.ts'
import * as model from '../entry/src/main/ets/features/tasks/Model.ts'
import * as library from '../entry/src/main/ets/features/library/Model.ts'
import * as widget from '../entry/src/main/ets/widgets/WidgetModel.ts'
import { guard } from '../entry/src/main/ets/core/Guard.ts'
import { ApiError } from '../entry/src/main/ets/core/Session.ts'
import { TaskWritesStore } from '../entry/src/main/ets/core/TaskWrites.ts'

// Execute the application's actual ArkTS logic with deterministic platform ports.
// No device, credentials, real files, system calendar or network access.
const read = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8')
function part(source, start, end) {
  const i = source.indexOf(start)
  const j = source.indexOf(end, i + 1)
  assert.ok(i >= 0 && j > i, start + ' … ' + end)
  return source.slice(i, j)
}
function load(source, result, bindings) {
  const code = source.replace(/^import [^']+from '[^']+'\s*$/gm, '').replaceAll('export ', '')
  const js = stripTypeScriptTypes(code + '\nfunction resultValue() { return ' + result + ' }')
  const ports = { ...json, ...model, vLog: { warn() {}, info() {} }, ...bindings }
  return new Function(...Object.keys(ports), js + '\nreturn resultValue()')(...Object.values(ports))
}

const zone = 'Asia/Shanghai'
const day = '2026-12-29'
const start = Date.parse(model.atZone(day, zone))
const row = id => ({ id, title: 'Meeting', startTime: start + 1000, endTime: start + 60000 })
async function calendar(groups, revoke = false) {
  const posts = []
  const messages = []
  let permission = 0
  const source = read('core/Device.ets')
  const Device = load('class Device {\n' + part(source, 'private async calendar()', '\n}\n\nexport const device') + '\n}',
    'Device', {
      api: { user: { id: 'a', timezone: zone }, async post(path, input) { posts.push(input); return {} } },
      todayIn: () => day,
      abilityAccessCtrl: { createAtManager: () => ({ checkAccessTokenSync: () => permission }) },
      calendarManager: { getCalendarManager: () => ({ getAllCalendars: async () => groups.map((items, id) => ({
        id, async queryEventInstances(from, to, ids, columns) {
          assert.ok(from < start && to > start && columns.includes('instanceStartTime'))
          if (revoke) permission = -1
          if (items instanceof Error) throw items
          return items
        }
      })) }) }
    })
  await Object.assign(new Device(), {
    context: { applicationInfo: {} }, active: true, calendarEpoch: 1,
    enabled: () => true, calendarAvailable: () => true,
    store: { getSync: () => 'phone' }, onCalendar: message => messages.push(message)
  }).calendar()
  return { posts, messages }
}
test('calendar never uploads a partial deletion window, even if the 201st event is in another calendar', async () => {
  const items = Array.from({ length: 200 }, (_, i) => row(i))
  for (const count of [199, 200]) {
    const { posts } = await calendar([[...items.slice(0, count), row(1)]])
    assert.equal(posts[0].events.length, count)
  }
  const overflow = await calendar([items, [row(201)]])
  assert.equal(overflow.posts.length, 0)
  assert.match(overflow.messages.at(-1), /200/)
  assert.equal((await calendar([items, new Error('read failed')])).posts.length, 0)
  assert.equal((await calendar([items], true)).posts.length, 0)
  assert.equal((await calendar([[row(1), { ...row(2), id: undefined }]])).posts.length, 0)
})

test('calendar uses instance times, exclusive ends and distinct recurring keys', async () => {
  const repeat = { ...row(9), startTime: 0, endTime: 60000, recurrenceRule: {} }
  const occurrence = offset => ({ ...repeat, instanceStartTime: start + offset, instanceEndTime: start + offset + 60000 })
  const { posts } = await calendar([[occurrence(0), occurrence(86400000),
    { ...row(2), startTime: start - 60000, endTime: start }, { ...row(3), startTime: start - 10 }]])
  assert.equal(posts[0].events.length, 3)
  assert.deepEqual(posts[0].events.slice(0, 2).map(e => e.key), ['harmony:phone:0:9:2026-12-29', 'harmony:phone:0:9:2026-12-30'])
  assert.equal(Date.parse(posts[0].events[0].end), start + 60000)
  assert.equal((await calendar([[repeat]])).posts.length, 0)
  assert.equal((await calendar([[occurrence(0), occurrence(1000)]])).posts.length, 0)
})

function localFiles() {
  const files = new Map()
  let lockTail = Promise.resolve()
  return {
    files, readText: path => files.get(path) || '', replaceText: (path, value) => files.set(path, value),
    removeFile: path => files.delete(path),
    fs: { OpenMode: { READ_WRITE: 1, CREATE: 2 }, close: async () => {},
      async open() {
        const release = Promise.withResolvers()
        return {
          lock(exclusive) {
            assert.equal(exclusive, true)
            const prior = lockTail
            lockTail = release.promise
            return prior
          },
          unlock: () => release.resolve()
        }
      },
      accessSync: () => true, rmdirSync: dir => {
      for (const path of files.keys()) if (path.startsWith(dir + '/')) files.delete(path)
    } }
  }
}
const ctx = { filesDir: '/private' }
const client = id => ({
  clearSharedCache() {}, addExpiredListener() {}, hello: () => 'ok', user: { id, timezone: zone }, restore: async () => true,
  getShared: async path => path === '/today' ? { tasks: [{ id: 'one', status: 'todo', title: id, dueAt: new Date().toISOString() }] } : {},
  post: async () => ({})
})
function widgetProcess(api, files, updates, update, dims = { card: '2*4' }) {
  return load(read('widgets/WidgetStore.ets'),
    '{beginWidgets, refreshWidgets, clearWidgets, readWidgetSnapshot, completeTaskFromWidget}', {
      ...widget, ...files, api, createFormApi: () => api, util: { generateRandomUUID: () => randomUUID() },
      PRIVACY_VERSION: 'v', preferences: {
        removePreferencesFromCacheSync() {}, getPreferencesSync: () => ({ getSync: () => JSON.stringify(dims) })
      },
      formBindingData: { createFormBindingData: data => data },
      formProvider: {
        getPublishedRunningFormInfos: async () => [],
        updateForm: async (id, data) => {
          if (update) await update(data)
          updates.push(data.signedIn)
        }
      }
    })
}
test('two processes, logout during refresh and same-account login cannot publish stale tasks', async () => {
  const files = localFiles()
  const updates = []
  const ui = widgetProcess(client('a'), files, updates)
  ui.beginWidgets(ctx)
  const slow = client('a')
  const started = Promise.withResolvers()
  const deferred = Promise.withResolvers()
  const get = slow.getShared
  slow.getShared = path => {
    if (path !== '/habits') return get(path)
    started.resolve()
    return deferred.promise
  }
  const extension = widgetProcess(slow, files, updates)
  const old = extension.refreshWidgets(ctx, 'card')
  await Promise.race([started.promise, new Promise((_, reject) => setImmediate(() => reject(new Error('request did not start'))))])
  await ui.clearWidgets(ctx)
  ui.beginWidgets(ctx)
  deferred.reject(new Error('session ended'))
  await old
  assert.deepEqual(updates, [false])
  assert.equal(ui.readWidgetSnapshot(ctx).signedIn, false)
  await ui.refreshWidgets(ctx, 'card')
  assert.deepEqual(updates, [false, true])
})
test('widget rollback after logout cannot restore the old snapshot', async () => {
  const files = localFiles()
  const updates = []
  const api = client('a')
  const ui = widgetProcess(api, files, updates)
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  assert.equal(ui.readWidgetSnapshot(ctx).tasks.length, 1)
  const pending = Promise.withResolvers()
  const started = Promise.withResolvers()
  api.post = () => { started.resolve(); return pending.promise }
  const request = ui.completeTaskFromWidget(ctx, 'one')
  await Promise.race([started.promise, new Promise((_, reject) => setImmediate(() => reject(new Error('request did not start'))))])
  await ui.clearWidgets(ctx)
  pending.reject(new Error('late'))
  await request
  assert.equal(updates.at(-1), false)
  assert.equal(files.files.size, 0)
})
test('a card update already in flight is reconciled after logout', async () => {
  const files = localFiles()
  const updates = []
  const pending = Promise.withResolvers()
  const started = Promise.withResolvers()
  const ui = widgetProcess(client('a'), files, updates, data => {
    if (data.signedIn) { started.resolve(); return pending.promise }
  })
  ui.beginWidgets(ctx)
  const request = ui.refreshWidgets(ctx, 'card')
  await Promise.race([started.promise, new Promise((_, reject) => setImmediate(() => reject(new Error('request did not start'))))])
  await ui.clearWidgets(ctx)
  pending.resolve()
  await request
  assert.equal(updates.at(-1), false)
})
test('no installed cards means zero widget requests', async () => {
  let calls = 0
  const api = client('a')
  api.getShared = async () => { calls++; return {} }
  const ui = widgetProcess(api, localFiles(), [], null, {})
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  assert.equal(calls, 0)
})

test('same route and id on two tabs keep distinct guards, including untitled tasks', async () => {
  for (const id of ['', 'same']) {
    const saved = []
    guard.set('task', id, async () => false, async () => saved.push(1), 1)
    guard.set('task', id, async () => true, async () => saved.push(2), 2)
    await guard.flushAll()
    guard.clear('task', id, 2)
    assert.equal(await guard.allow('task', id, 1), false)
    await guard.flushAll()
    assert.deepEqual(saved, [1, 2, 1])
    guard.reset()
  }
})

test('drafts survive a process restart, require a choice, isolate tabs and owners and expire on logout', () => {
  const files = localFiles()
  const boot = () => load(read('core/Drafts.ets'), '{openDrafts, closeDrafts, DraftFile}', files)
  let store = boot()
  store.openDrafts('/files', 'a')
  const first = new store.DraftFile()
  first.open('todos', 'task')
  first.edit(() => ({ title: 'edited', version: 9 }))
  first.flush()
  const restored = []
  let prompt
  const offer = (owner, tab) => {
    store.openDrafts('/files', owner)
    const editor = new store.DraftFile()
    editor.open(tab, 'task')
    editor.offer({ showAlertDialog: options => { prompt = options } }, draft => restored.push(draft))
    return editor
  }
  store = boot()
  offer('b', 'todos')
  offer('a', 'today')
  assert.equal(prompt, undefined)
  const last = offer('a', 'todos')
  assert.deepEqual(restored, [])
  prompt.primaryButton.action()
  assert.deepEqual(restored, [{ title: 'edited', version: 9 }])
  last.edit(() => ({ title: 'late' }))
  store.closeDrafts(true)
  last.flush()
  assert.equal(files.files.size, 0)
})

test('healthy connection slows fallback, invalidations are immediate and disconnect restores fast polling', async () => {
  const listeners = {}
  const timers = new Map()
  let serial = 0
  let pulls = 0
  const socket = { on: (name, handler) => { listeners[name] = handler }, async send() {}, async close() {}, async connect() {} }
  const sync = load(read('core/Sync.ets'), 'sync', {
    api: client('a'), apiOrigin: () => 'https://localhost', webSocket: { createWebSocket: () => socket },
    setTimeout: (fn, delay) => { timers.set(++serial, delay); return serial }, clearTimeout: id => timers.delete(id),
    todayIn: () => day, atZone: () => new Date(Date.now() + 86400000).toISOString()
  })
  sync.pull = () => { pulls++ }
  sync.badge = () => {}
  sync.start()
  assert.equal(timers.get(sync.timer), 15000)
  listeners.open()
  assert.equal(timers.get(sync.timer), 15000)
  listeners.message(null, '{"type":"ready"}')
  assert.equal(timers.get(sync.timer), 120000)
  const count = pulls
  listeners.message(null, '{"type":"invalidate"}')
  assert.equal(pulls, count + 1)
  listeners.close()
  assert.equal(timers.get(sync.timer), 15000)
  sync.stop()
  assert.equal(timers.size, 0)
  listeners.message(null, '{"type":"ready"}')
  assert.equal(timers.size, 0)
})

test('one task check rebuilds at most twice, preserves rollback and defers hidden panes', async t => {
  const source = read('features/Tasks.ets')
  const taskWrites = new TaskWritesStore()
  const logic = [
    part(source, 'function rowStamp', '@Component'), 'class Logic {',
    part(source, 'private isPending(', 'private async mutate('),
    part(source, 'private applyTask(', 'private async shortcut('),
    part(source, 'private week():', 'private weekDot('),
    part(source, 'private sourceForSection(', 'private taskById('),
    part(source, 'private onPaneActive()', 'private onRevision()'),
    'subscribe() {', part(source, 'this.unsubWrites = taskWrites.subscribe(', '    this.refresh()'), '}',
    '}'
  ].join('\n')
  let sorts = 0
  let fail = false
  const [Logic, Source] = load(logic, '[Logic, TaskRowSource]', {
    taskWrites, api: { user: {} }, vToast: { success() {}, error() {} },
    ordered(...args) { sorts++; return model.ordered(...args) },
    toggleTask: async row => {
      if (fail) throw new Error('write failed')
      return { task: { ...row, status: 'done', completedAt: new Date().toISOString() } }
    }
  })
  const today = model.todayIn(zone)
  const makeList = n => {
    const ui = Object.assign(new Logic(), {
      route: 'todos', paneActive: true, closed: false, instances: [], zone, today, day: today, listId: 'smart:today',
      items: Array.from({ length: n }, (_, i) => ({
        id: 't' + i, title: 'T' + i, dueAt: today + 'T04:00:00.000Z',
        updatedAt: new Date(1700000000000 + i * 1000).toISOString(), status: 'todo'
      })),
      sort: 'updatedAt', asc: false, view: 0, done: false, lists: [], selectedId: '',
      pendingIds: [], pendingChecks: new Map(), generation: 0, visibleSource: new Source(), todoSource: new Source(),
      doingSource: new Source(), doneSource: new Source(), sectionSources: new Map(), scheduleUndoHide() {}
    })
    ui.rebuildView()
    ui.subscribe()
    return ui
  }
  const format = Intl.DateTimeFormat.prototype.formatToParts
  let formats = 0
  try {
    Intl.DateTimeFormat.prototype.formatToParts = function (...args) {
      formats++
      return format.apply(this, args)
    }
    for (const n of [20, 100, 500]) {
      const ui = makeList(n)
      const hidden = makeList(n)
      const previous = hidden.cachedVisible
      hidden.paneActive = false
      let rebuilds = 0
      const rebuild = ui.rebuildView.bind(ui)
      ui.rebuildView = () => { rebuilds++; rebuild() }
      sorts = formats = 0
      assert.equal(await ui.check(ui.items[0]), true)
      assert.equal(ui.cachedVisible.length, n - 1)
      assert.equal(ui.cachedDone.length, 1)
      assert.equal(rebuilds, 2)
      assert.ok(sorts <= 4)
      assert.ok(formats <= 10)
      assert.equal(hidden.cachedVisible, previous)
      t.diagnostic(JSON.stringify({ n, rebuilds, sorts, formats }))
      hidden.paneActive = true
      hidden.onPaneActive()
      assert.notEqual(hidden.cachedVisible, previous)
      fail = true
      assert.equal(await ui.check(ui.items[1]), false)
      assert.equal(ui.cachedVisible.length, n - 1)
      assert.equal(ui.cachedDone.length, 1)
      fail = false
      ui.unsubWrites()
      hidden.unsubWrites()
    }
  } finally {
    Intl.DateTimeFormat.prototype.formatToParts = format
  }
})

test('today and board use independent bounded lazy lists and keep the grouped data source', () => {
  const source = read('features/Tasks.ets')
  assert.match(source, /LazyForEach\(source,[\s\S]+height\(480\)\.cachedCount\(3\)/)
  assert.match(source, /this\.taskRows\(\(\) => this\.cachedVisible, this\.visibleSource\)/)
  assert.match(source, /this\.todoSource : index === 1 \? this\.doingSource : this\.doneSource/)
  assert.match(source, /LazyForEach\(this\.sourceForSection/)
})

test('event watcher is idempotent and logs only event name and count until unsubscribe', () => {
  let registered
  let subscriptions = 0
  const messages = []
  const names = ['APP_CRASH', 'APP_FREEZE', 'APP_LAUNCH', 'SCROLL_JANK', 'MAIN_THREAD_JANK']
  const service = load(read('core/Diagnostics.ets'), '{startDiagnostics,stopDiagnostics}', {
    hiAppEvent: {
      event: Object.fromEntries(names.map(name => [name, name])), domain: { OS: 'OS' },
      addWatcher(watcher) { registered = watcher; subscriptions++ },
      removeWatcher(watcher) { assert.equal(watcher, registered); subscriptions-- }
    },
    vLog: { info: (...args) => messages.push(args) }
  })
  service.startDiagnostics()
  service.startDiagnostics()
  assert.equal(subscriptions, 1)
  assert.deepEqual(registered.appEventFilters[0].names, names)
  const payload = [{ name: 'APP_CRASH', appEventInfos: [{ params: 'private data' }] }]
  registered.onReceive('OS', payload)
  service.stopDiagnostics()
  service.stopDiagnostics()
  registered.onReceive('OS', payload)
  assert.equal(subscriptions, 0)
  assert.deepEqual(messages, [['Health', 'APP_CRASH count=1']])
})

test('avatar decodes a centered region, caps resolution and releases resources on failure', async () => {
  for (const [width, height, edge, fail] of [[8000, 6000, 1024, false], [350, 750, 350, false], [900, 400, 400, true]]) {
    let options
    let released = 0
    const release = async () => { released++ }
    const source = {
      getImageInfo: async () => ({ size: { width, height } }),
      async createPixelMap(opts) { options = opts; return { release } }, release
    }
    const packer = { release, async packToData() {
      if (fail) throw new Error('codec')
      return new ArrayBuffer(8)
    } }
    const compress = load(part(read('core/Api.ets'), 'async function compressImage(', '// Presigned PUTs'),
      'compressImage', { image: { createImageSource: () => source, createImagePacker: () => packer,
        CropAndScaleStrategy: { CROP_FIRST: 1 } } })
    const call = compress(4, 'image/jpeg', 1024, true)
    if (fail) await assert.rejects(call, /头像/)
    else assert.equal((await call).byteLength, 8)
    assert.equal(released, 3)
    const side = Math.min(width, height)
    assert.deepEqual(options.desiredRegion, {
      x: Math.floor((width - side) / 2), y: Math.floor((height - side) / 2), size: { width: side, height: side }
    })
    assert.deepEqual(options.desiredSize, { width: edge, height: edge })
  }
})

test('immediate account switch can refresh without waiting for the previous request', async () => {
  const files = localFiles()
  const updates = []
  const api = client('a')
  const ui = widgetProcess(api, files, updates)
  ui.beginWidgets(ctx)
  const pending = Promise.withResolvers()
  api.getShared = async path => path === '/today' ? pending.promise : {}
  const old = ui.refreshWidgets(ctx)
  await new Promise(resolve => setImmediate(resolve))
  await ui.clearWidgets(ctx)
  Object.assign(api, client('b'))
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  assert.equal(ui.readWidgetSnapshot(ctx).tasks[0].title, 'b')
  pending.resolve({ tasks: [{ id: 'first', title: 'a', status: 'todo', dueAt: new Date().toISOString() }] })
  await old
  assert.equal(ui.readWidgetSnapshot(ctx).tasks[0].title, 'b')
  assert.deepEqual(updates, [false, true])
})

test('two rapid card actions serialize distinct ids and coalesce a repeated tap', async () => {
  const api = client('a')
  const completed = []
  api.post = async path => { completed.push(path) }
  const ui = widgetProcess(api, localFiles(), [])
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  await Promise.all(['one', 'one', 'two'].map(id => ui.completeTaskFromWidget(ctx, id)))
  assert.deepEqual(completed, ['/tasks/one/complete', '/tasks/two/complete'])
})

test('a failed HTTP pull keeps the fast timer until recovery, and midnight caps the next wait', async () => {
  class ApiError extends Error { status = 0 }
  let delay
  let failing = true
  const api = { ...client('a'), get: async () => {
    if (failing) throw new ApiError()
    return { serverTime: new Date().toISOString() }
  } }
  let until = 86400000
  const sync = load(read('core/Sync.ets'), 'sync', {
    api, ApiError, setTimeout: (fn, ms) => { delay = ms; return 1 }, clearTimeout() {},
    todayIn: () => day, atZone: () => new Date(Date.now() + until).toISOString()
  })
  sync.ready = true
  sync.armPoll()
  await sync.pull()
  assert.equal(delay, 15000)
  failing = false
  await sync.pull()
  assert.equal(delay, 120000)
  until = 4000
  sync.armPoll()
  assert.ok(delay >= 4000 && delay <= 4250)
  sync.stop()
})

test('native recovery carries only route metadata and never capture text', () => {
  const index = read('pages/Index.ets')
  const saved = []
  const PageLogic = load('class PageLogic {' + part(index, 'private saveRecoverySnapshot()', 'private consumeRecoveredStack()') + '}',
    'PageLogic', { tabs: ['inbox'], titles: { inbox: '', capture: '' }, AppStorage: { setOrCreate: (_, data) => saved.push(data) } })
  Object.assign(new PageLogic(), {
    state: 'ready', stack: [{ route: 'inbox', id: '' }, { route: 'capture', id: 'personal notes' }]
  }).saveRecoverySnapshot()
  assert.equal(saved.length, 1)
  assert.doesNotMatch(saved[0], /personal notes/)
  assert.deepEqual(JSON.parse(saved[0]).stack[1], { route: 'capture', id: '' })
})

test('a retained inbox merges hidden changes once, including a deletion beyond the first page', () => {
  const source = read('features/library/Inbox.ets')
  const Inbox = load('class Inbox {' + part(source, 'private resumeInbox()', 'aboutToAppear():') +
    part(source, 'private mergeDelta(', 'private async refreshHead(') + '}',
    'Inbox', { ...library, filters: ['all'] })
  let merges = 0
  const inbox = Object.assign(new Inbox(), {
    paneActive: false, selected: 0, deferredChanges: new Map(), loadedIds: new Set(['first', 'old']),
    items: [{ id: 'first' }, { id: 'old' }], applyVisible(rows) { this.items = rows; merges++ }
  })
  const events = Array.from({ length: 70 }, (_, i) => ({ id: 'new-' + i }))
  inbox.onSyncDelta({ inbox: events, dayChanged: false })
  inbox.onSyncDelta({ inbox: [{ id: 'old', deletedAt: 'now' }, { id: 'first', title: 'draft' }] })
  inbox.onSyncDelta({ inbox: [{ id: 'first', title: 'final' }] })
  assert.equal(merges, 0)
  assert.ok(inbox.deferredChanges.size <= 52)
  inbox.paneActive = true
  inbox.resumeInbox()
  inbox.resumeInbox()
  assert.equal(merges, 1)
  assert.equal(inbox.items.some(row => row.id === 'old'), false)
  assert.equal(inbox.items.find(row => row.id === 'first').title, 'final')
})

test('restored task drafts respect the original version and never auto-create a new task', () => {
  const source = read('features/tasks/Editor.ets')
  const Editor = load('class Editor {' + part(source, 'private offerDraft()', 'private onPaneActive()') +
    part(source, 'private changed()', 'private async writeDraft()') + '}', 'Editor', {})
  for (const [entityId, version, expectedWrites] of [['t', 'v2', 0], ['t', 'v1', 1], ['', '', 0]]) {
    const baseline = new model.TaskFields({ title: 'base', listId: 'list' }, zone)
    const form = model.cloneTaskFields(baseline)
    form.title = 'local'
    let queued = 0
    const editor = Object.assign(new Editor(), {
      entityId, paneActive: true, ready: true, conflict: false, form: baseline, baselineFields: baseline,
      task: { updatedAt: version }, getUIContext() {}, stageDraft() {}, queue: { edit() { queued++ } },
      draft: { offer(_, restore) { restore({ version: 'v1', baseline, form }) } }
    })
    editor.offerDraft()
    assert.equal(editor.form.title, 'local')
    assert.equal(editor.conflict, version === 'v2')
    assert.equal(queued, expectedWrites)
  }
})

test('restored reports keep the pre-edit base for merge and pause autosave on revision mismatch', () => {
  const source = read('features/library/ReportEditor.ets')
  const Editor = load('class Editor {' + part(source, 'private onPaneActive()', 'aboutToAppear():') +
    part(source, 'private dirty()', 'private async inspectOrigin(') +
    part(source, 'private changed()', 'private failed(') + '}', 'Editor', {
    ...library, setTimeout() { assert.fail('conflict must not autosave') }
  })
  const base = { id: 'r', type: 'daily', revision: 1, title: 'initial', bodyMd: 'original' }
  const report = { ...base, title: 'remote', revision: 2 }
  const editor = Object.assign(new Editor(), {
    reportId: 'r', paneActive: true, mounted: true, report, getUIContext() {}, updateOrigin() {}, stageDraft() {},
    draft: { offer(_, restore) { restore({ title: 'initial', body: 'local', base }) } }
  })
  editor.onPaneActive()
  assert.equal(editor.conflict, true)
  assert.equal(editor.body, 'local')
  assert.equal(library.mergeReportDraft(editor.recoveredBase, report, editor.title, editor.body).title, 'remote')
})

function startedInTurn(signal) {
  return Promise.race([signal.promise, new Promise((_, reject) =>
    setImmediate(() => reject(new Error('request did not start'))))])
}

function inboxRace() {
  const source = read('features/library/Inbox.ets')
  const calls = []
  const api = { get(path) {
    const req = Promise.withResolvers()
    calls.push({ ...req, path })
    return req.promise
  } }
  const Inbox = load([part(source, 'const filters:', 'const names:'), 'class Inbox {',
    part(source, 'private refresh(): void', 'private applyVisible('),
    part(source, 'private async refreshHead()', 'private buildRows('),
    part(source, 'private async load(more:', 'private select('), '}'].join('\n'), 'Inbox', { ...library, api })
  const inbox = Object.assign(new Inbox(), {
    paneActive: true, selected: 0, pages: 2, generation: 2, headSequence: 0, next: 'page3',
    loading: false, deltaHandledUntil: 0, items: Array.from({ length: 100 }, (_, i) => ({ id: String(i + 1), status: 'unread' })),
    applyVisible(items) { this.items = items }
  })
  return { inbox, calls }
}

test('inbox page three and a head refresh finish in either order and release loading', async () => {
  for (const headFirst of [true, false]) {
    const { inbox, calls } = inboxRace()
    const more = inbox.load(true)
    inbox.onRevision()
    assert.equal(calls.length, 2)
    const head = () => calls[1].resolve({ items: [{ id: '1', status: 'unread', title: 'latest' }] })
    if (headFirst) head()
    calls[0].resolve({ items: [{ id: '101', status: 'unread' }], nextCursor: 'p4' })
    await more
    if (!headFirst) head()
    await Promise.resolve()
    assert.equal(inbox.items.length, 101)
    assert.equal(inbox.items.find(i => i.id === '1').title, 'latest')
    assert.equal(inbox.loading, false)
    const retry = inbox.load(true)
    assert.match(calls[2].path, /cursor=p4/)
    calls[2].reject(new Error('timeout'))
    await retry
    assert.equal(inbox.loading, false)
    assert.equal(inbox.next, 'p4')
  }
})

test('full inbox reload invalidates both the old head and the old cursor', async () => {
  const { inbox, calls } = inboxRace()
  const head = inbox.refreshHead()
  const page = inbox.load(true)
  inbox.selected = 1
  const reset = inbox.load(false)
  calls[2].resolve({ items: [] })
  await reset
  for (const request of calls.slice(0, 2)) request.resolve({ items: [{ id: 'old', status: 'unread' }] })
  await Promise.all([head, page])
  assert.deepEqual(inbox.items, [])
  assert.equal(inbox.loading, false)
})

const taskRow = i => ({ id: 't' + i, listId: 'list', title: 'Task ' + i, sortOrder: i,
  status: 'todo', dueAt: new Date(start + 60000).toISOString(), updatedAt: new Date(start + i).toISOString() })

function pagedTasks(api, count = 100) {
  const source = read('features/Tasks.ets')
  const [Tasks, Source, stamp] = load([part(source, 'function rowStamp', '@Component'), 'class Tasks {',
    part(source, 'private onPaneActive()', 'private scheduleUndoHide('),
    part(source, 'private async runRefresh()', 'private isPending('),
    part(source, 'private cloneObj(', 'private async mutate('),
    part(source, 'private sourceForSection(', 'private taskById('), '}'].join('\n'),
  '[Tasks, TaskRowSource, rowStamp]', { api, ApiError, taskWrites: { overlay: task => task }, todayIn: () => day })
  const list = Object.assign(new Tasks(), {
    route: 'todos', paneActive: true, closed: false, loaded: true, loading: false, generation: 1,
    pageCount: count / 100, cursor: 'next', dashboard: {}, todayVersion: 0,
    zone, today: day, day, listId: 'list', lists: [], view: 0, sort: 'sortOrder', asc: true, done: false,
    removedVersions: new Map(), changedDuringLoad: new Set(), shareContext() {},
    items: Array.from({ length: count }, (_, i) => taskRow(i + 1)), sectionSources: new Map(),
    visibleSource: new Source(), todoSource: new Source(), doingSource: new Source(), doneSource: new Source()
  })
  list.rebuildView()
  return { list, stamp }
}

test('paged task rows take the latest delta once and never revive a moved or deleted id', async () => {
  const pending = Promise.withResolvers()
  const { list, stamp } = pagedTasks({ get: () => pending.promise })
  const newer = i => ({ ...taskRow(i), title: 'latest', updatedAt: new Date(start + 12000).toISOString() })
  list.onDelta({ tasks: [newer(101)] })
  const page = list.more()
  list.onDelta({ tasks: [{ ...newer(102), deletedAt: 'gone' }, { ...newer(103), listId: 'other' }] })
  pending.resolve({ items: [101, 102, 103, 101].map(taskRow) })
  await page
  const data = list.sourceForSection(list.cachedSections[0].key)
  const keys = Array.from({ length: data.totalCount() }, (_, i) => stamp(data.getData(i)))
  assert.equal(keys.length, 101)
  assert.equal(new Set(keys).size, 101)
  assert.equal(list.items.find(row => row.id === 't101').title, 'latest')
  assert.equal(list.error, '')
})

test('five-page smart today refresh reads one head, keeps the tail and defers work when hidden', async () => {
  const paths = []
  const get = async path => {
    paths.push(path)
    return path === model.listPath('smart:today') ?
      { items: Array.from({ length: 100 }, (_, i) => taskRow(i + 1)), nextCursor: 'page2' } : {}
  }
  const api = { user: { timezone: zone }, get, getShared: get }
  const { list } = pagedTasks(api, 500)
  list.listId = 'smart:today'
  list.onDelta({ tasks: [{ ...taskRow(450), deletedAt: 'now' }] })
  await list.runRefresh()
  assert.equal(paths.length, 5)
  assert.equal(list.items.length, 499)
  assert.equal(list.cursor, 'next')
  assert.equal(list.items.at(-1).id, 't500')
  const pending = Promise.withResolvers()
  api.get = () => pending.promise
  const more = list.more()
  list.paneActive = false
  list.onPaneActive()
  pending.resolve({ items: [taskRow(501)] })
  await more
  await list.runRefresh()
  assert.equal(list.items.length, 499)
  assert.equal(list.deferredLoad, true)
  assert.equal(list.loading, false)
  assert.equal(paths.length, 5)
  list.paneActive = list.pulling = true
  api.get = get
  await list.runRefresh()
  assert.equal(list.items.length, 100)
  assert.equal(list.cursor, 'page2')
})

test('today dashboard continues through /tasks, omits habits and supports an older dashboard', async () => {
  for (const legacy of [false, true]) {
    const paths = []
    const head = Array.from({ length: 100 }, (_, i) => taskRow(i + 1))
    head[0].habitId = 'h'
    const get = async path => {
      paths.push(path)
      if (path === '/today') return legacy ? { tasks: head } : { tasks: head, taskTotal: 101, nextCursor: 'next' }
      if (path === model.listPath('smart:today')) return { items: head, nextCursor: 'next' }
      if (path === model.listPath('smart:today', 'next')) return { items: [taskRow(101), taskRow(102)] }
      return {}
    }
    const { list } = pagedTasks({ user: { timezone: zone }, get, getShared: get })
    list.route = 'today'
    list.listId = 'smart:today'
    await list.runRefresh()
    assert.equal(list.cursor, 'next')
    assert.equal(list.items.length, 99)
    if (!legacy) assert.equal(list.dashboard.taskTotal, 101)
    await list.more()
    assert.equal(list.items.length, 101)
    assert.equal(list.dashboard.tasks.length, 102)
    assert.equal(list.todayVersion, 1) // Paging must not reload energy, habits and the rest of the dashboard.
    assert.equal(list.cursor, '')
    assert.equal(paths.length, legacy ? 5 : 4)
  }
})

test('two processes in one session cannot overwrite a newer card with a slow refresh', async () => {
  const files = localFiles()
  const gate = Promise.withResolvers()
  const started = Promise.withResolvers()
  const published = []
  const main = client('a')
  const slow = client('a')
  const ui = widgetProcess(main, files, [], data => published.push(data.todoCount))
  const extension = widgetProcess(slow, files, [], data => published.push(data.todoCount))
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  const get = slow.getShared
  slow.getShared = path => {
    if (path !== '/habits') return get(path)
    started.resolve()
    return gate.promise
  }
  const old = extension.refreshWidgets(ctx)
  await startedInTurn(started)
  main.getShared = async path => path === '/today' ? { tasks: [], doneTodayCount: 1, taskTotal: 0 } : {}
  await ui.refreshWidgets(ctx)
  gate.resolve({ items: [] })
  await old
  assert.deepEqual(published, [1, 0])
  assert.equal(extension.readWidgetSnapshot(ctx).todoCount, 0)
  assert.equal(extension.readWidgetSnapshot(ctx).doneCount, 1)
})

test('a slow updateForm is republished after a different process commits in the same session', async () => {
  const files = localFiles()
  const gate = Promise.withResolvers()
  const started = Promise.withResolvers()
  const published = []
  const main = client('a')
  const ui = widgetProcess(main, files, [], data => published.push(data.todoCount))
  const extension = widgetProcess(client('a'), files, [], async data => {
    if (data.todoCount) { started.resolve(); await gate.promise }
    published.push(data.todoCount)
  })
  ui.beginWidgets(ctx)
  const old = extension.refreshWidgets(ctx)
  await startedInTurn(started)
  main.getShared = async path => path === '/today' ? { tasks: [], doneTodayCount: 1, taskTotal: 0 } : {}
  await ui.refreshWidgets(ctx)
  gate.resolve()
  await old
  assert.deepEqual(published, [0, 1, 0])
})

test('widget aggregates ignore the 100-row limit, distinguish empty and failed data and expire across days', async () => {
  const api = client('a')
  const files = localFiles()
  const ui = widgetProcess(api, files, [])
  ui.beginWidgets(ctx)
  const paths = []
  const current = { id: 'event', title: 'sample', status: 'doing', dueAt: new Date().toISOString() }
  let failed = false
  let empty = false
  let legacy = false
  api.getShared = async path => {
    paths.push(path)
    if (path === '/today') return legacy ? { tasks: [] } : { tasks: [current], taskTotal: 101, doneTodayCount: 103 }
    if (failed) throw new Error('offline')
    if (path === '/habits') return { items: empty ? [] : [
      { id: 'one', active: true, todayDone: 1 }, { id: 'two', active: true, kind: 'count', targetCount: 8, todayDone: 1 }
    ] }
    return { instances: [{ ...current, id: 'schedule' }] }
  }
  const before = await ui.refreshWidgets(ctx)
  assert.equal(paths.length, 3)
  assert.deepEqual([before.todoCount, before.doneCount, before.totalCount], [101, 103, 204])
  assert.deepEqual([before.habitDone, before.habitTotal], [1, 2])
  assert.equal(before.tasks[0].inProgress, true)
  failed = legacy = true
  const after = await ui.refreshWidgets(ctx)
  assert.deepEqual([after.doneCount, after.habitDone, after.habitTotal], [103, 1, 2])
  assert.deepEqual(after.calendarCells, before.calendarCells)
  assert.deepEqual(after.schedule, before.schedule)
  const cache = [...files.files.keys()].find(name => name.endsWith('.json') && !name.endsWith('owner.json'))
  files.files.set(cache, JSON.stringify({ ...after, today: '2020-01-01' }))
  const tomorrow = await ui.refreshWidgets(ctx)
  assert.deepEqual([tomorrow.doneCount, tomorrow.habitTotal, tomorrow.schedule.length], [0, 0, 0])
  failed = legacy = false
  await ui.refreshWidgets(ctx)
  empty = true
  assert.equal((await ui.refreshWidgets(ctx)).habitTotal, 0)
})

test('queued card writes precede a single read-back, and a timed out write never publishes success', async () => {
  const api = client('a')
  const events = []
  const published = []
  const ui = widgetProcess(api, localFiles(), [], data => published.push(data.todoCount))
  ui.beginWidgets(ctx)
  await ui.refreshWidgets(ctx)
  const pending = Promise.withResolvers()
  const started = Promise.withResolvers()
  api.post = async path => { events.push(path); started.resolve(); await pending.promise }
  const one = ui.completeTaskFromWidget(ctx, 'one')
  await startedInTurn(started)
  assert.deepEqual(published, [1])
  pending.reject(new Error('timeout'))
  await one
  assert.equal(ui.readWidgetSnapshot(ctx).todoCount, 1)
  assert.deepEqual(published, [1])
  events.length = 0
  api.post = async path => { events.push(path) }
  api.getShared = async path => {
    events.push(path)
    return path === '/today' ? { tasks: [], doneTodayCount: 2, taskTotal: 0 } : {}
  }
  await Promise.all(['one', 'one', 'two'].map(id => ui.completeTaskFromWidget(ctx, id)))
  assert.deepEqual(events.slice(0, 2), ['/tasks/one/complete', '/tasks/two/complete'])
  assert.equal(events.filter(p => p === '/today').length, 1)
  assert.equal(events.length, 5)
  assert.equal(ui.readWidgetSnapshot(ctx).doneCount, 2)
})

function draftFixture() {
  const ports = localFiles()
  const timers = new Map()
  let index = 0
  let baseEncodes = 0
  let writes = 0
  let gate
  const util = {
    generateRandomUUID: () => randomUUID(),
    TextEncoder: class {
      encodeInto(text) {
        if (text.startsWith('"base":')) baseEncodes++
        return new TextEncoder().encode(text)
      }
    }
  }
  const fs = {
    ...ports.fs,
    async open(path) {
      ports.files.set(path, '')
      return { fd: path }
    },
    async write(path, buffer) {
      writes++
      if (gate) {
        const locked = gate
        gate = null
        locked.started.resolve()
        if (await locked.resume.promise === 'short') return 1
      }
      if (ports.files.has(path)) ports.files.set(path, ports.files.get(path) + Buffer.from(buffer).toString('utf8'))
      return buffer.byteLength
    },
    unlinkSync: ports.removeFile,
    renameSync(path, to) { ports.files.set(to, ports.files.get(path)); ports.files.delete(path) }
  }
  const replaceDraft = load(read('core/LocalFile.ets'), 'replaceDraft', { fs, util })
  const store = load(read('core/Drafts.ets'), '{openDrafts, closeDrafts, DraftFile, flushDrafts}', {
    ...ports, fs, util, replaceDraft,
    setTimeout(fn) { timers.set(++index, fn); return index }, clearTimeout(i) { timers.delete(i) }
  })
  store.openDrafts('/files', 'person')
  const doc = new store.DraftFile()
  doc.open('reports', 'report', 'weekly')
  return {
    doc, store, files: ports.files, get writes() { return writes }, get baseEncodes() { return baseEncodes },
    pause() { gate = { started: Promise.withResolvers(), resume: Promise.withResolvers() }; return gate },
    tick() { for (const [key, fn] of timers) { timers.delete(key); fn() } },
    saved() { return JSON.parse(ports.readText('/files/drafts-v1-person/reports-report-weekly.json') || 'null') }
  }
}

const settled = () => new Promise(resolve => setImmediate(resolve))

test('long draft writes serialize, reuse their encoded base and preserve the original recovery schema', async () => {
  const f = draftFixture()
  const base = { id: 'weekly', revision: 3, bodyMd: '报告'.repeat(50000) + '"\n' }
  let body = 'first'
  const snapshot = () => ({ title: '本周', body })
  const pause = f.pause()
  f.doc.edit(snapshot, base)
  f.tick()
  await startedInTurn(pause.started)
  body = '第二版🙂'
  f.doc.edit(snapshot, base)
  f.tick()
  assert.equal(f.writes, 1)
  pause.resume.resolve()
  await settled()
  assert.equal(f.files.size, 1)
  assert.deepEqual(f.saved(), { title: '本周', body, base })
  assert.equal(f.baseEncodes, 1)
  const second = { ...base, revision: 4, bodyMd: '新底稿' }
  f.doc.edit(snapshot, second)
  f.tick()
  await settled()
  assert.deepEqual(f.saved().base, second)
  assert.equal(f.baseEncodes, 2)
})

test('late drafts cannot overwrite a suspension flush, undo a discard, or survive logout', async () => {
  for (const action of ['flush', 'discard', 'logout', 'short']) {
    const f = draftFixture()
    f.doc.edit(() => ({ body: 'original' }))
    f.doc.flush()
    const pause = f.pause()
    f.doc.edit(() => ({ body: 'slow' }))
    f.tick()
    await startedInTurn(pause.started)
    if (action === 'flush') {
      f.doc.edit(() => ({ body: 'latest' }))
      f.store.flushDrafts()
    } else if (action === 'discard') f.doc.discard()
    else if (action === 'logout') f.store.closeDrafts(true)
    pause.resume.resolve(action)
    await settled()
    if (action === 'flush') assert.deepEqual(f.saved(), { body: 'latest' })
    else if (action === 'short') {
      assert.deepEqual(f.saved(), { body: 'original' })
      f.store.flushDrafts()
      assert.deepEqual(f.saved(), { body: 'slow' })
    } else assert.equal(f.files.size, 0)
  }
})

test('100k full-text edits defer derived sections, preserve disclosure on copy and split only on preview', () => {
  const src = read('features/library/ReportEditor.ets')
  let previews = 0
  let excerpts = 0
  let copied = ''
  let timer
  const Editor = load(['class Editor {',
    part(src, 'private daily():', 'private toast('),
    part(src, 'private updateOrigin()', 'private async confirmGeneration('),
    part(src, 'private switchMode(', 'private replaceSelection('),
    part(src, 'private copyDraft()', 'private async merge('), '}'].join('\n'), 'Editor', {
    ...library, setTimeout(fn) { timer = fn; return 1 }, clearTimeout() { timer = null },
    reportPreviewParts(...args) { previews++; return library.reportPreviewParts(...args) },
    weeklyExcerpt(...args) { excerpts++; return library.weeklyExcerpt(...args) }
  })
  const editor = Object.assign(new Editor(), {
    mode: 1, report: { type: 'weekly' }, title: '周报', body: '', origin: '', generatedNotes: [], previewParts: [],
    changed() {}, cancelInsert() {}, copyText(value) { copied = value },
    getUIContext: () => ({ getFocusController: () => ({ clearFocus() {} }) })
  })
  const body = '## 洞察\n\n建议\n\n## 按目标\n\n' + '文'.repeat(100000) + '\n\n## 复盘\n\n输入'
  for (let i = 0; i < 20; i++) editor.onText(body + i)
  assert.equal(previews, 0)
  assert.equal(excerpts, 0)
  assert.equal(editor.originPending, true)
  editor.copyDraft()
  assert.equal(timer, null)
  assert.ok(copied.includes(library.reportNotice('weekly')))
  assert.equal(excerpts, 2)
  editor.onText(body + '最新')
  timer()
  assert.equal(previews, 0)
  editor.switchMode(2)
  assert.equal(previews, 1)
  assert.ok(editor.previewParts.some(part => part.attributed && part.text.includes('建议')))
  assert.ok(editor.previewParts.at(-1).text.endsWith('最新'))
  editor.switchMode(0)
  assert.equal(editor.previewParts.length, 0)
  assert.ok(editor.notes.endsWith('最新'))
})

test('additional smart list tails obey the same local dates and membership as the server', () => {
  const inbox = [{ id: 'list', kind: 'inbox' }]
  const belongs = (key, values) => model.inTaskList({ ...taskRow(1), ...values }, 'smart:' + key, day, zone, inbox)
  assert.equal(belongs('inbox', {}), true)
  assert.equal(belongs('inbox', { listId: 'other' }), false)
  assert.equal(belongs('inbox', { listId: 'other', dueAt: null }), true)
  assert.equal(belongs('someday', { dueAt: null }), true)
  assert.equal(belongs('someday', { dueAt: null, status: 'done' }), false)
  assert.equal(belongs('upcoming', { dueAt: model.atZone(model.shiftDay(day, 7), zone) }), true)
  assert.equal(belongs('upcoming', { dueAt: model.atZone(model.shiftDay(day, 8), zone) }), false)
  assert.equal(belongs('done', { status: 'done', completedAt: new Date().toISOString() }), true)
  assert.equal(belongs('done', { status: 'done', completedAt: new Date(0).toISOString() }), false)
})

test('invalid cursor restarts from the head once, transient errors leave the cursor retryable', async () => {
  for (const status of [400, 503]) {
    const { list } = pagedTasks({ async get() { throw new ApiError(status, 'VALIDATION_ERROR', 'retry') } })
    let resets = 0
    list.refresh = async () => { resets++ }
    await list.more()
    assert.equal(resets, status === 400 ? 1 : 0)
    assert.equal(list.cursor, status === 400 ? '' : 'next')
    assert.equal(list.loading, false)
  }
})
