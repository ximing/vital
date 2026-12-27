import test from 'node:test'
import assert from 'node:assert/strict'
import {
  dateAtZone, monthStart, monthEnd, monthCells, lunarDate, toggleScope, notificationPayload,
  HabitDraft, DayDraft, ProviderDraft, PriceTier, rateError
} from '../entry/src/main/ets/features/personal/Models.ts'
import { TIMES } from '../entry/src/main/ets/features/personal/Copy.ts'

test('check-ins use account date, leap years and week start when turning months', () => {
  const utc = new Date('2024-02-29T17:00:00Z')
  assert.equal(dateAtZone('Asia/Shanghai', utc), '2024-03-01')
  assert.equal(dateAtZone('America/New_York', utc), '2024-02-29')
  assert.equal(monthStart('2025-01-01', -1), '2024-12-01')
  assert.equal(monthEnd('2024-02-01'), '2024-02-29')
  assert.equal(monthEnd('2025-02-01'), '2025-02-28')
  assert.deepEqual(monthCells('2024-02-01', 1).slice(0, 5), [0, 0, 0, 1, 2])
  assert.equal(monthCells('2024-02-01', 0).length, 33)
})

test('habit creation omits empty options, editing clears them explicitly without changing kind', () => {
  const draft = new HabitDraft()
  draft.name = ' 散步 '
  assert.deepEqual(draft.payload(), { name: '散步', kind: 'daily' })
  draft.id = 'id'
  draft.kind = 'count'
  assert.deepEqual(draft.payload(), {
    name: '散步', targetCount: 8, windowStart: null, windowEnd: null, outcomeId: null
  })
  draft.start = '24:10'
  assert.throws(() => draft.payload())
  draft.start = '10:30'
  draft.count = '100'
  assert.throws(() => draft.payload())
  draft.count = '3'
  assert.equal(draft.payload().targetCount, 3)
})

test('custom dates have distinct solar and lunar shapes, catalog edits preserve built-in dates', () => {
  assert.equal(lunarDate('2024-02-09', 12, 30), '2023-12-30')
  assert.equal(lunarDate('2024-02-10', 1, 1), '2024-01-01')
  const d = new DayDraft()
  d.name = '生日'
  d.date = '2025-02-29'
  assert.throws(() => d.payload())
  d.date = '2024-02-29'
  assert.equal(d.payload().anchorYmd, '2024-02-29')
  d.lunar = true
  d.date = '2025-06-30'
  d.leap = true
  d.yearly = true
  d.reminders = [0, 7]
  const lunar = d.payload()
  assert.equal(lunar.lunarMonth, 6)
  assert.equal(lunar.lunarDay, 30)
  assert.equal(lunar.lunarLeap, true)
  assert.equal(lunar.repeat, 'yearly')
  assert.equal('anchorYmd' in lunar, false)
  d.date = '2025-06-31'
  assert.throws(() => d.payload())
  d.source = 'statutory'
  assert.equal('calendar' in d.payload(), false)
  assert.deepEqual(d.payload().reminderOffsets, [0, 7])
})

test('memory scopes keep all exclusive and restore it when the last selection is removed', () => {
  assert.deepEqual(toggleScope(['all'], 'draft'), ['draft'])
  assert.deepEqual(toggleScope(['draft', 'report'], 'all'), ['all'])
  assert.deepEqual(toggleScope(['draft'], 'draft'), ['all'])
  assert.deepEqual(toggleScope(['report'], 'draft'), ['report', 'draft'])
})

test('notification draft honors overnight quiet hours, paired blanks and scheduling limits', () => {
  const keys = Object.keys(TIMES)
  const state = {
    taskDue: false, workHoursStart: '09:00', workHoursEnd: '18:00', morningBriefTime: '07:30',
    allDayNotifyTime: '09:00', quietHoursStart: '23:45', quietHoursEnd: '06:30'
  }
  assert.deepEqual(notificationPayload(state, '300', keys), { ...state, scheduleDayCapMinutes: 300 })
  assert.equal('scheduleDayCapMinutes' in state, false)
  state.quietHoursStart = ''
  assert.throws(() => notificationPayload(state, '300', keys))
  state.quietHoursEnd = ''
  assert.equal(notificationPayload(state, '300', keys).quietHoursStart, null)
  assert.throws(() => notificationPayload(state, '0', keys))
})

test('provider updates preserve saved keys, reject non-object tuning and keep scoped price windows', () => {
  const d = new ProviderDraft()
  d.label = '自定义'
  d.base = 'https://example.com/v1'
  d.models = 'alpha，beta\nalpha'
  assert.throws(() => d.payload())
  d.id = 'existing'
  d.pricing = '{"alpha":{"windows":[{"start":"02:00","end":"06:00","input":0.2}]}}'
  d.parameters = '{"beta":{"temperature":0.1}}'
  const body = d.payload()
  assert.equal('apiKey' in body, false)
  assert.equal('providerId' in body, false)
  assert.deepEqual(body.models, ['alpha', 'beta'])
  assert.equal(body.modelPricing.alpha.windows[0].input, 0.2)
  assert.equal(body.modelParameters.beta.temperature, 0.1)
  d.parameters = '[]'
  assert.throws(() => d.payload())
})


test('native provider pricing accepts overnight windows and zero, reset keeps other model rates', () => {
  const draft = Object.assign(new ProviderDraft(), {
    id: 'existing', label: 'fixture', kind: 'catalog', models: 'a,b',
    pricing: '{"b":{"input":1}}'
  })
  const rates = new PriceTier({ input: 0 })
  const window = new PriceTier({ start: '22:00', end: '06:00', output: 1.5 }, true)
  draft.setModel('a', '{"temperature":0.7}', rates, [window])
  assert.deepEqual(draft.payload().modelPricing.a, {
    input: 0, windows: [{ start: '22:00', end: '06:00', output: 1.5 }]
  })
  assert.equal(draft.payload().modelParameters.a.temperature, 0.7)
  window.end = '22:00'
  assert.throws(() => draft.setModel('a', '', rates, [window]))
  window.end = '06:00'
  window.rates.output = '-1'
  assert.throws(() => draft.setModel('a', '', rates, [window]))
  window.rates.output = ''
  assert.throws(() => draft.setModel('a', '', rates, [window]))
  draft.setModel('a', '', new PriceTier(), [])
  assert.deepEqual(draft.payload().modelPricing, { b: { input: 1 } })
  draft.models = 'a'
  assert.deepEqual(draft.payload().modelPricing, {})
})

test('dateAtZone caches formatters and falls back to UTC on invalid timezones without throwing', () => {
  const utc = new Date('2024-02-29T17:00:00Z')
  assert.equal(dateAtZone('Invalid/Zone', utc), '2024-02-29')
  assert.equal(dateAtZone('', utc), '2024-02-29')
  assert.equal(dateAtZone('Asia/Shanghai', utc), '2024-03-01')
})

test('PriceTier immutable helpers preserve uid, avoid in-place mutation and validate decimal rates', () => {
  const tier = new PriceTier({ start: '00:00', end: '08:00', input: 1.2 }, true)
  const updatedRate = tier.withRate('output', '2.5')
  assert.notEqual(updatedRate, tier)
  assert.equal(updatedRate.uid, tier.uid)
  assert.equal(tier.rates.output, '')
  assert.equal(updatedRate.rates.output, '2.5')
  assert.equal(updatedRate.rates.input, '1.2')
  const updatedTime = updatedRate.withTime('end', '06:30')
  assert.equal(updatedTime.uid, tier.uid)
  assert.equal(updatedRate.end, '08:00')
  assert.equal(updatedTime.end, '06:30')
  assert.equal(rateError(''), '')
  assert.equal(rateError('0'), '')
  assert.equal(rateError('12.345'), '')
  assert.match(rateError('-0.5'), /单价/)
  assert.match(rateError('abc'), /单价/)
  assert.match(rateError('1000001'), /单价/)
})
