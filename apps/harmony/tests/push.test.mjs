import test from 'node:test'
import assert from 'node:assert/strict'
import { notificationsPreferred, PushBinding } from '../entry/src/main/ets/core/PushBinding.ts'

test('push stays on until this device explicitly turns it off', () => {
  assert.equal(notificationsPreferred(false, ''), true)
  assert.equal(notificationsPreferred(true, 'yes'), true)
  assert.equal(notificationsPreferred(true, 'no'), false)
  assert.equal(notificationsPreferred(true, ''), false)
})

function harness(changes = {}) {
  const state = { user: 'a', enabled: true, id: '', permission: true }
  const calls = []
  const port = {
    owner: () => state.user,
    enabled: () => state.enabled,
    currentId: () => state.id,
    saveId: id => { state.id = id },
    saveEnabled: value => { state.enabled = value },
    allowed: async () => state.permission,
    prompt: async () => { calls.push('prompt') },
    acquire: async () => { calls.push('acquire'); return 'first' },
    invalidate: async () => { calls.push('invalidate') },
    attach: async token => { calls.push('attach ' + token); return token + '-id' },
    detach: async id => { calls.push('detach ' + id) },
    ...changes
  }
  return { client: new PushBinding(port), port, calls, state }
}

test('foreground recovery is serialized and only a rotated Push Kit token refreshes the binding', async () => {
  const { client, calls, state } = harness()
  await Promise.all([client.enable(false), client.enable(false), client.enable(false, 'first')])
  assert.deepEqual(calls, ['acquire', 'attach first'])
  await client.enable(false, 'second')
  assert.deepEqual(calls.slice(-2), ['attach second', 'detach first-id'])
  assert.equal(state.id, 'second-id')
  await client.disable()
  assert.deepEqual(calls.slice(-2), ['detach second-id', 'invalidate'])
  assert.equal(state.id, '')
  assert.equal(state.enabled, false)
  await client.enable(false, 'late')
  assert.equal(calls.length, 6)
})

test('notifications are not requested in the background or registered after refusal', async () => {
  const { client, calls, state } = harness()
  state.permission = false
  state.id = 'old'
  await client.enable(false)
  assert.deepEqual(calls, ['detach old'])
  state.enabled = false
  await assert.rejects(client.enable(true), /系统通知权限/)
  assert.deepEqual(calls, ['detach old', 'prompt'])
  assert.equal(state.enabled, false)
})

test('logout detaches by the persisted ID after cold start and preserves the account preference', async () => {
  const { client, calls, state } = harness()
  state.id = 'previous'
  await client.detach()
  state.user = ''
  await client.reset()
  assert.deepEqual(calls, ['detach previous', 'invalidate'])
  assert.equal(state.id, '')
  assert.equal(state.enabled, true)
})

test('disable during permission request prevents a late grant from registering', async () => {
  const entered = Promise.withResolvers()
  const access = Promise.withResolvers()
  const { client, calls, state } = harness({ prompt: async () => {
    entered.resolve()
    await access.promise
    state.permission = true
  } })
  state.permission = false
  const enabled = client.enable(true)
  await entered.promise
  const disabled = client.disable()
  access.resolve()
  await Promise.all([enabled, disabled])
  assert.deepEqual(calls, ['invalidate'])
  assert.equal(state.enabled, false)
})

test('logout during registration removes the late server registration before provider cleanup', async () => {
  const entered = Promise.withResolvers()
  const attached = Promise.withResolvers()
  const { client, calls } = harness({ attach: async () => {
    entered.resolve()
    return attached.promise
  } })
  const login = client.enable(true)
  await entered.promise
  const logout = client.detach()
  attached.resolve('late-id')
  await Promise.all([login, logout])
  await client.reset()
  assert.deepEqual(calls, ['acquire', 'detach late-id', 'invalidate'])
})

test('storage failure revokes both sides and a failed API call can be retried', async () => {
  const { client, calls, port, state } = harness()
  state.enabled = false
  const original = port.attach
  port.attach = async () => { throw Error('offline') }
  await assert.rejects(client.enable(true), /offline/)
  assert.equal(state.enabled, false)
  port.attach = original
  port.saveEnabled = () => { throw Error('full') }
  await assert.rejects(client.enable(true), /推送偏好/)
  assert.deepEqual(calls.slice(-2), ['detach first-id', 'invalidate'])
  assert.equal(state.enabled, false)
  assert.equal(state.id, '')
})

test('an account switch cannot send a late token or unlink with another account', async () => {
  const issued = Promise.withResolvers()
  const entered = Promise.withResolvers()
  const { client, calls, state } = harness({ acquire: async () => {
    entered.resolve()
    return issued.promise
  } })
  const enabling = client.enable(true)
  await entered.promise
  state.user = 'b'
  issued.resolve('a-only')
  await enabling
  assert.deepEqual(calls, [])
  assert.equal(state.id, '')
})
