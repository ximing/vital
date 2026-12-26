import test from 'node:test'
import assert from 'node:assert/strict'
import { ApiError, parseResponse, Session } from '../entry/src/main/ets/core/Session.ts'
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
