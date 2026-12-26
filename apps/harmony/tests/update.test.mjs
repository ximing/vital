import test from 'node:test'
import assert from 'node:assert/strict'
import { UpdateGate } from '../entry/src/main/ets/core/UpdateGate.ts'

test('start, foreground and user check share a single check and update prompt', async () => {
  const gate = new UpdateGate()
  let probes = 0
  let prompts = 0
  const run = (manual, time, available = '1.1') => gate.check(manual, time,
    async () => { probes++; return available }, async () => { prompts++; return true }, () => true)
  await Promise.all([run(false, 0), run(false, 1), run(true, 2)])
  assert.equal(probes, 1)
  assert.equal(prompts, 1)
  await run(false, 20)
  assert.equal(probes, 1)
  await run(false, 1800000)
  assert.equal(prompts, 1)
  await run(true, 1800001)
  await run(false, 3600001, '1.2')
  assert.equal(prompts, 3)
  assert.match(await run(true, 3600002, ''), /最新/)
})

test('never present a store prompt in the background, retry later and reserve errors for manual checks', async () => {
  const gate = new UpdateGate()
  let active = false
  let count = 0
  const update = (manual, probe) => gate.check(manual, 0, probe,
    async () => { count++; return true }, () => active)
  await update(false, async () => '2')
  assert.equal(count, 0)
  active = true
  const fail = async () => { throw new Error('offline') }
  assert.equal(await update(false, fail), '')
  assert.match(await update(true, fail), /暂时/)
  await update(false, async () => '2')
  assert.equal(count, 1)
})
