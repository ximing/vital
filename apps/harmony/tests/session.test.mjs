import test from 'node:test'
import assert from 'node:assert/strict'
import { ApiError, changeScope, parseResponse, Session } from '../entry/src/main/ets/core/Session.ts'
import { createCoalescedRunner } from '../entry/src/main/ets/core/Coalesce.ts'
import { TaskWritesStore, taskWrites } from '../entry/src/main/ets/core/TaskWrites.ts'
import { rows, str, obj, flag, num } from '../entry/src/main/ets/core/Json.ts'

function vault(refresh = '') {
  return {
    saved: refresh,
    read() { return this.saved },
    write(value) { this.saved = value },
    clear() { this.saved = '' }
  }
}
const response = n => ({ user: { id: 'owner' }, tokens: { accessToken: 'a' + n, refreshToken: 'r' + n } })
const denied = () => new ApiError(401, 'INVALID_TOKEN', 'expired')

test('arrays, sparse fields, 204, error envelopes and revision conflicts match the API', () => {
  assert.deepEqual(parseResponse(204, ''), {})
  const data = parseResponse(200, '[{"title":"日程","n":0,"yes":false},null]')
  const items = rows(data)
  assert.equal(items.length, 1)
  assert.equal(str(items[0], 'title'), '日程')
  assert.equal(flag(items[0], 'yes', true), false)
  assert.equal(num(items[0], 'n', 42), 0)
  assert.deepEqual(obj(data, 'items'), {})
  assert.throws(() => parseResponse(200, 'proxy error'), { code: 'INVALID_RESPONSE' })
  assert.throws(() => parseResponse(500, 'proxy error'), { code: 'HTTP_500' })
  assert.throws(() => parseResponse(409, JSON.stringify({
    error: { code: 'REPORT_REVISION_CONFLICT', message: '变化', details: { revision: 8 } }
  })), { status: 409, code: 'REPORT_REVISION_CONFLICT', details: { revision: 8 } })
})

test('concurrent and late 401 responses share one refresh and replay exactly once', async () => {
  const store = vault()
  let refreshes = 0
  const calls = []
  const client = new Session(async (method, path, access, input) => {
    if (path === '/auth/login') {
      assert.deepEqual(input, { email: 'a@example.test', password: 'example' })
      return response(1)
    }
    if (path === '/auth/refresh') {
      assert.equal(access, '')
      assert.deepEqual(input, { refreshToken: 'r1' })
      refreshes++
      await new Promise(resolve => setTimeout(resolve, 5))
      return response(2)
    }
    calls.push([method, path, access])
    if (access === 'a1') {
      if (path === '/late') await new Promise(resolve => setTimeout(resolve, 20))
      throw denied()
    }
    return { id: path }
  }, store)
  await client.authenticate(' A@Example.test ', 'example', null)
  await Promise.all([client.get('/first'), client.get('/second'), client.get('/late')])
  assert.equal(refreshes, 1)
  assert.equal(calls.length, 6)
  assert.equal(store.saved, 'r2')
  assert.equal(JSON.parse(client.hello()).token, 'a2')
})

test('logout cancels an in-flight refresh and late profile responses', async () => {
  let complete, finish
  const store = vault()
  const client = new Session(async (method, path) => {
    if (path === '/auth/login') return response(1)
    if (path === '/auth/logout') return {}
    if (path === '/auth/refresh') return new Promise(resolve => { complete = resolve })
    if (path === '/auth/me') return new Promise(resolve => { finish = resolve })
    throw denied()
  }, store)
  await client.authenticate('a', 'b', null)
  const a = client.get('/today')
  const b = client.get('/auth/me')
  await new Promise(resolve => setImmediate(resolve))
  await client.logout()
  complete(response(2))
  finish({ id: 'someone' })
  await Promise.all([a, b].map(result => assert.rejects(result, { code: 'SESSION_CHANGED' })))
  assert.deepEqual(client.user, {})
  assert.equal(store.saved, '')
  assert.equal(client.hello(), '')
})

test('boot retains a credential after network failure but clears it on server rejection', async () => {
  const store = vault('saved')
  let offline = true
  let expired = 0
  const client = new Session(async () => { throw offline ? new Error('offline') : denied() }, store)
  client.onExpired = () => { expired++ }
  await assert.rejects(client.restore(), /offline/)
  assert.equal(store.saved, 'saved')
  offline = false
  await assert.rejects(client.restore(), { status: 401 })
  assert.equal(store.saved, '')
  assert.equal(expired, 1)
  assert.equal(await client.restore(), false)
})

test('another 401 on replay terminates the session without recursion', async () => {
  let calls = 0
  const client = new Session(async (_, path) => {
    if (path === '/auth/register') return response(1)
    if (path === '/auth/refresh') return response(2)
    calls++
    throw denied()
  }, vault())
  await client.authenticate('a', 'b', '测试')
  await assert.rejects(client.get('/today'), { status: 401 })
  assert.equal(calls, 2)
  assert.equal(client.hello(), '')
})

test('mutations refresh profile and lists, read-only POST queries do not invalidate editors', async () => {
  const client = new Session(async (_, path) => {
    if (path === '/auth/login') return response(1)
    if (path === '/auth/me') return { id: 'owner', displayName: '测试' }
    return { providers: [], routing: {} }
  }, vault())
  let revisions = 0
  client.onChange = () => { revisions++ }
  await client.authenticate('a', 'b', null)
  await client.patch('/auth/me', { displayName: '测试' })
  await client.put('/llm/routing', {})
  assert.equal(client.user.displayName, '测试')
  assert.deepEqual(client.user.llm.providers, [])
  await client.post('/search', { q: 'word' })
  await client.post('/tasks/device-calendar', {})
  await client.get('/inbox')
  assert.equal(revisions, 2)
})

test('opening the model catalog or testing a connection cannot replace the signed-in provider settings', async () => {
  const configured = { providers: [{ id: 'configured' }], routing: { default: { model: 'm' } } }
  const client = new Session(async (method, path) => {
    if (path === '/auth/login') return { ...response(1), user: { id: 'owner', llm: configured } }
    if (path === '/llm/catalog') return { providers: [{ id: 'catalog' }] }
    if (path.endsWith('/test')) return { providers: [], routing: {}, ok: true }
    if (method === 'PATCH') return { providers: [{ id: 'saved' }], routing: {} }
    return { providers: [] }
  }, vault())
  await client.authenticate('a', 'b', null)
  const catalog = await client.get('/llm/catalog')
  assert.equal(catalog.providers[0].id, 'catalog')
  assert.equal(client.user.llm, configured)
  await client.post('/llm/providers/configured/test', {})
  await client.put('/llm/routing', {})
  assert.equal(client.user.llm, configured)
  await client.patch('/llm/providers/configured', {})
  assert.equal(client.user.llm.providers[0].id, 'saved')
})

test('a failed local logout still revokes the session and clears memory', async () => {
  const store = vault()
  store.clear = () => { throw new Error('locked') }
  const calls = []
  const client = new Session(async (_, path) => {
    calls.push(path)
    return response(1)
  }, store)
  await client.authenticate('a', 'b', null)
  await assert.rejects(client.logout(), /locked/)
  assert.equal(client.hello(), '')
  assert.deepEqual(client.user, {})
  assert.deepEqual(calls, ['/auth/login', '/auth/logout'])
})

test('unified sign-in uses the standard session and stores only the refresh token', async () => {
  const store = vault()
  const session = new Session(async (method,path,bearer,body) => {
    assert.equal(method,'POST')
    assert.equal(path,'/auth/oidc/mobile-exchange')
    assert.equal(bearer,'')
    assert.deepEqual(body,{code:'01234567',verifier:'v'})
    return response(7)
  },store)
  await session.exchangeSignIn('01234567','v')
  assert.equal(store.saved,'r7')
  assert.equal(session.user.id,'owner')
})

test('mutations emit scoped change notifications and distinguish manual logout from expiry', async () => {
  assert.equal(changeScope('/tasks/123?foo=1'), 'tasks')
  assert.equal(changeScope('/lists'), 'tasks')
  assert.equal(changeScope('/tags/1'), 'tasks')
  assert.equal(changeScope('/habits/h1/tick'), 'tasks')
  assert.equal(changeScope('/days'), 'tasks')
  assert.equal(changeScope('/energy-logs'), 'tasks')
  assert.equal(changeScope('/outcomes/o1'), 'tasks')
  assert.equal(changeScope('/agent/threads'), 'tasks')
  assert.equal(changeScope('/agent/memory'), 'personal')
  assert.equal(changeScope('/today'), 'tasks')
  assert.equal(changeScope('/inbox/item-1'), 'inbox')
  assert.equal(changeScope('/inbox/item-1/convert'), 'inbox+tasks')
  assert.equal(changeScope('/inbox/item-1/convert?foo=1'), 'inbox+tasks')
  assert.equal(changeScope('/reports/r1'), 'reports')
  assert.equal(changeScope('/auth/me'), 'personal')
  assert.equal(changeScope('/llm/routing'), 'personal')
  assert.equal(changeScope('/integrations/inwit'), 'personal')
  assert.equal(changeScope('/inwit'), 'personal')
  assert.equal(changeScope('/memories/m1'), 'personal')
  assert.equal(changeScope('/notification-channels'), 'personal')
  assert.equal(changeScope('/other/resource'), 'all')

  const scopes = []
  const expiries = []
  let failRefresh = false
  const client = new Session(async (_, path) => {
    if (path === '/auth/login') return response(1)
    if (path === '/auth/logout') return {}
    if (path === '/auth/refresh') {
      if (failRefresh) throw denied()
      return response(2)
    }
    return {}
  }, vault('saved'))
  client.onChange = scope => scopes.push(scope)
  client.onExpired = manual => expiries.push(manual)

  failRefresh = true
  await assert.rejects(client.restore(), { status: 401 })
  assert.deepEqual(expiries, [false])

  failRefresh = false
  await client.authenticate('a', 'b', null)
  await client.post('/tasks', {})
  await client.patch('/inbox/1', {})
  await client.post('/inbox/1/convert', {})
  await client.put('/reports/1', {})
  await client.patch('/auth/me', {})
  await client.post('/notification-channels', {})
  await client.post('/integrations/inwit/sync', {})
  await client.post('/agent/memory', {})
  await client.post('/other/resource', {})
  assert.deepEqual(scopes, ['tasks', 'inbox', 'inbox+tasks', 'reports', 'personal', 'personal', 'personal', 'personal', 'all'])

  await client.logout()
  assert.deepEqual(expiries, [false, true])
})

test('parseResponse maps common English or empty error codes to Chinese while keeping Chinese server text', () => {
  const cases = [
    [401, 'INVALID_CREDENTIALS', 'Invalid credentials'],
    [409, 'EMAIL_TAKEN', 'Email already exists'],
    [401, 'INVALID_TOKEN', ''],
    [403, 'FORBIDDEN', 'Forbidden'],
    [404, 'NOT_FOUND', 'Not found'],
    [429, 'RATE_LIMITED', 'Too many requests'],
    [400, 'VALIDATION_ERROR', 'Validation failed'],
    [409, 'TASK_VERSION_CONFLICT', 'Version conflict'],
    [409, 'REPORT_REVISION_CONFLICT', 'Revision conflict'],
    [503, 'NETWORK_ERROR', 'Network error']
  ]
  for (const [status, code, raw] of cases) {
    assert.throws(
      () => parseResponse(status, JSON.stringify({ error: { code, message: raw, details: { ok: false } } })),
      err => err instanceof ApiError && err.status === status && err.code === code &&
        /[\u4e00-\u9fff]/.test(err.message) && err.details.ok === false
    )
  }
  assert.throws(
    () => parseResponse(400, JSON.stringify({ error: { code: 'VALIDATION_ERROR', message: '标题不能为空' } })),
    err => err instanceof ApiError && err.code === 'VALIDATION_ERROR' && err.message === '标题不能为空'
  )
})

test('Session multicast change and expired listeners coexist with single-slot callbacks and support unsubscribe', async () => {
  const client = new Session(async (_, path) => {
    if (path === '/auth/login') return response(1)
    if (path === '/auth/logout') return {}
    return {}
  }, vault())
  const slotEvents = []
  const listenerA = []
  const listenerB = []
  const expiredEvents = []
  client.onChange = scope => slotEvents.push(scope)
  const offA = client.addChangeListener(scope => listenerA.push(scope))
  const offB = client.addChangeListener(scope => listenerB.push(scope))
  const offThrow = client.addChangeListener(() => { throw new Error('listener boom') })
  const offExp = client.addExpiredListener(manual => expiredEvents.push(manual))

  await client.authenticate('a', 'b', null)
  await client.post('/tasks', {})
  client.onChange('inbox')
  offA()
  await client.post('/inbox/item-1/convert', {})

  assert.deepEqual(slotEvents, ['tasks', 'inbox', 'inbox+tasks'])
  assert.deepEqual(listenerA, ['tasks', 'inbox'])
  assert.deepEqual(listenerB, ['tasks', 'inbox', 'inbox+tasks'])

  await client.logout()
  assert.deepEqual(expiredEvents, [true])
  offB()
  offThrow()
  offExp()
})

test('createCoalescedRunner coalesces mid-flight calls to run the latest work once and recovers from errors', async () => {
  const run = createCoalescedRunner()
  const seen = []
  let release = () => {}
  const gate = new Promise(resolve => { release = resolve })

  const p1 = run(async () => {
    seen.push('first')
    await gate
  })
  const p2 = run(async () => { seen.push('superseded') })
  const p3 = run(async () => { seen.push('latest') })
  assert.equal(p1, p2)
  assert.equal(p2, p3)
  release()
  await p1
  assert.deepEqual(seen, ['first', 'latest'])

  await assert.rejects(run(async () => { throw new Error('boom') }), /boom/)
  await run(async () => { seen.push('after-error') })
  assert.deepEqual(seen, ['first', 'latest', 'after-error'])
})

test('TaskWritesStore overlays optimistic patches, serializes same-task writes, runs different tasks concurrently and resets cleanly', async () => {
  assert.ok(taskWrites instanceof TaskWritesStore)
  const store = new TaskWritesStore()
  let notifications = 0
  const offA = store.subscribe(() => { notifications++ })
  const offThrow = store.subscribe(() => { throw new Error('subscriber boom') })

  const base = { id: 't1', title: '原标题', status: 'todo', priority: 3 }
  assert.deepEqual(store.overlay(base), base)

  store.applyLocal('t1', { status: 'done' })
  store.applyLocal('t1', { priority: 1 })
  const merged = store.overlay(base)
  assert.notEqual(merged, base)
  assert.equal(base.status, 'todo')
  assert.equal(merged.status, 'done')
  assert.equal(merged.priority, 1)
  assert.equal(merged.title, '原标题')
  assert.equal(notifications, 2)

  store.clearLocal('t1')
  assert.deepEqual(store.overlay(base), base)
  assert.equal(notifications, 3)

  const order = []
  let releaseT1 = () => {}
  const gateT1 = new Promise(resolve => { releaseT1 = resolve })
  const p1 = store.enqueue('t1', async () => {
    order.push('t1:1:start')
    await gateT1
    order.push('t1:1:end')
  })
  const p2 = store.enqueue('t1', async () => {
    order.push('t1:2:fail')
    throw new Error('write failed')
  })
  const p3 = store.enqueue('t1', async () => {
    order.push('t1:3:after-fail')
  })
  const pOther = store.enqueue('t2', async () => {
    order.push('t2:concurrent')
  })

  assert.equal(store.hasPending('t1'), true)
  assert.equal(store.hasPending('t2'), true)
  await pOther
  assert.equal(store.hasPending('t2'), false)
  assert.deepEqual(order, ['t1:1:start', 't2:concurrent'])

  releaseT1()
  await p1
  await assert.rejects(p2, /write failed/)
  await p3
  assert.equal(store.hasPending('t1'), false)
  assert.deepEqual(order, ['t1:1:start', 't2:concurrent', 't1:1:end', 't1:2:fail', 't1:3:after-fail'])

  store.applyLocal('t1', { status: 'doing' })
  let releaseBeforeReset = () => {}
  const gateReset = new Promise(resolve => { releaseBeforeReset = resolve })
  let skippedRan = false
  const r1 = store.enqueue('t1', async () => { await gateReset })
  const r2 = store.enqueue('t1', async () => { skippedRan = true })
  store.reset()
  assert.equal(store.hasPending('t1'), false)
  assert.deepEqual(store.overlay(base), base)
  releaseBeforeReset()
  await Promise.all([r1, r2])
  assert.equal(skippedRan, false)

  offA()
  offThrow()
})
