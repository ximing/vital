import test from 'node:test'
import assert from 'node:assert/strict'
import {
  changedFields, configuredModels, inwitSettings, mergeFields, preferencePayload, profileFields,
  providerChanges, invalidRoutes, routeUpdate, validTimezone
} from '../entry/src/main/ets/features/personal/Settings.ts'
import { notificationDraft, notificationChanges, withTime } from '../entry/src/main/ets/features/personal/Models.ts'
import { TIMES } from '../entry/src/main/ets/features/personal/Copy.ts'

test('switching week start only submits that field while a separate text input is incomplete', () => {
  const previous = profileFields({ timezone: 'UTC', weekStartsOn: 0, dailyModelCallLimit: 85 })
  const current = { ...previous, timezone: '', weekStartsOn: 1, dailyModelCallLimit: '' }
  const partial = changedFields(previous, current, 'weekStartsOn')
  assert.deepEqual(preferencePayload(partial), { weekStartsOn: 1 })
  assert.throws(() => preferencePayload(changedFields(previous, current)), /额度/)
  assert.deepEqual(changedFields(previous, current, 'convertArchiveOnComplete'), {})
  assert.equal(previous.dailyModelCallLimit, '85')
})

test('refresh updates untouched settings and retains edited draft values across multiple acknowledgements', () => {
  const before = profileFields({ timezone: 'Europe/London', dailyModelCallLimit: 90 })
  const local = { ...before, weekStartsOn: 0, dailyModelCallLimit: '0050' }
  const submitted = changedFields(before, local, 'weekStartsOn')
  const response = profileFields({ timezone: 'UTC', dailyModelCallLimit: 90, weekStartsOn: 0 })
  const draft = mergeFields(before, local, response, submitted)
  assert.equal(draft.timezone, 'UTC')
  assert.equal(draft.dailyModelCallLimit, '0050')
  const limit = changedFields(response, draft)
  assert.deepEqual(preferencePayload(limit), { dailyModelCallLimit: 50 })
  const next = profileFields({ ...response, dailyModelCallLimit: 50 })
  assert.deepEqual(mergeFields(response, draft, next, limit), next)
  assert.equal(mergeFields(response, { ...draft, dailyModelCallLimit: '90' }, next, limit).dailyModelCallLimit, '90')
  assert.deepEqual(mergeFields({}, {}, before), before)
})

test('limits accept inclusive boundaries, reject malformed and out-of-range values and retain false', () => {
  for (const dailyModelCallLimit of ['1', '10000']) {
    assert.deepEqual(preferencePayload({ dailyModelCallLimit, convertArchiveOnComplete: false }),
      { dailyModelCallLimit: Number(dailyModelCallLimit), convertArchiveOnComplete: false })
  }
  for (const dailyModelCallLimit of ['0', '10001', '5.5', '1e2', '']) {
    assert.throws(() => preferencePayload({ dailyModelCallLimit }))
  }
  assert.throws(() => preferencePayload({ timezone: '   ' }))
  assert.throws(() => preferencePayload({ timezone: 'Invalid/Timezone' }), /无效的时区/)
  assert.equal(validTimezone('Asia/Shanghai'), true)
  assert.equal(validTimezone('UTC'), true)
  assert.equal(validTimezone('Mars/Olympus'), false)
  assert.equal(validTimezone('   '), false)
  assert.deepEqual(preferencePayload({ timezone: ' Asia/Tokyo ' }), { timezone: 'Asia/Tokyo' })
})

test('setting a notification switch is independent of scheduling drafts and sends a minimal patch', () => {
  const before = notificationDraft({ scheduleDayCapMinutes: 430 })
  const draft = { ...before, scheduleDayCapMinutes: '', workHoursEnd: '07:00', taskDue: false }
  const keys = Object.keys(TIMES)
  const patch = changedFields(before, draft, 'taskDue')
  assert.deepEqual(notificationChanges(before, patch, keys), { taskDue: false })
  assert.throws(() => notificationChanges(before, changedFields(before, draft, 'workHoursEnd'), keys))
  assert.throws(() => notificationChanges(before, changedFields(before, draft, 'scheduleDayCapMinutes'), keys))
  assert.deepEqual(notificationChanges(before, { scheduleDayCapMinutes: '300' }, keys), { scheduleDayCapMinutes: 300 })
  assert.equal(before.taskDue, true)
})

test('a quiet-hours edit stays atomic when a concurrent refresh clears the remote pair', () => {
  const before = notificationDraft({ quietHoursStart: '21:00', quietHoursEnd: '06:30' })
  const draft = withTime(before, 'quietHoursStart', '22:45')
  const remote = notificationDraft({ morningBrief: false })
  const merged = mergeFields(before, draft, remote)
  assert.equal(merged.morningBrief, false)
  assert.equal(merged.quietHoursEnd, '06:30')
  const patch = changedFields(before, draft, 'quietHoursStart')
  assert.deepEqual(notificationChanges(before, patch, Object.keys(TIMES)), {
    quietHoursStart: '22:45', quietHoursEnd: '06:30'
  })
  const cleared = changedFields(before, withTime(before, 'quietHoursEnd', ''), 'quietHoursEnd')
  assert.deepEqual(notificationChanges(before, cleared, Object.keys(TIMES)), {
    quietHoursStart: null, quietHoursEnd: null
  })
})

test('catalog reads never become configured providers and removal of the last provider is respected', () => {
  const stored = { providers: [{ id: 'saved', models: ['mine'] }], routing: { default: { providerId: 'saved', model: 'mine' } } }
  const catalog = { providers: [{ id: 'catalog', models: [{ id: 'choice' }] }] }
  assert.deepEqual(configuredModels(catalog), {})
  assert.deepEqual(configuredModels(catalog, stored), stored)
  assert.deepEqual(configuredModels({ ...catalog, routing: null }, stored), stored)
  assert.deepEqual(configuredModels({ providers: [], routing: {} }, stored), { providers: [], routing: {} })
})

test('Inwit rotation on the same host keeps the default topic, cross-host changes require fresh credentials', () => {
  const first = 'https://one.example.test'
  const next = 'https://two.example.test'
  const fixture = 'iwt_' + 'A'.repeat(42)
  assert.deepEqual(inwitSettings(first, first, true, ' ', 'topic'), { baseUrl: first, defaultTopicId: 'topic' })
  assert.equal(inwitSettings(first, first, true, fixture, 'topic').defaultTopicId, 'topic')
  assert.equal(inwitSettings(next, first, true, fixture, 'topic').defaultTopicId, null)
  assert.throws(() => inwitSettings(next, first, true, '', 'topic'))
  assert.throws(() => inwitSettings(first, first, true, 'example-invalid', 'topic'),
    error => !error.message.includes('example-invalid'))
})

test('a price-only change cannot rewrite the provider name, model choices, key or other tuning maps', () => {
  const before = { label: 'Original', models: ['b', 'a'], modelParameters: { a: { top_p: 0.4 }, b: {} } }
  const after = { ...before, modelParameters: { b: {}, a: { top_p: 0.4 } }, modelPricing: {} }
  assert.deepEqual(providerChanges(before, after), {})
  assert.deepEqual(providerChanges(before, { ...after, modelPricing: { b: { input: 2 } } }),
    { modelPricing: { b: { input: 2 } } })
  assert.deepEqual(providerChanges({ ...before, modelPricing: { b: { input: 2 } } }, after), { modelPricing: {} })
  assert.deepEqual(providerChanges(before, { ...after, label: 'Renamed' }), { label: 'Renamed' })
})

test('routing replacement removes confirmed stale references, preserves valid parameters and can restore default', () => {
  const providers = [{ id: 'main', models: ['pro', 'lite'] }]
  const current = {
    default: { providerId: 'main', model: 'pro', parameters: { temperature: 0.2 } },
    'task.parse': { providerId: 'main', model: 'gone' },
    'agent.chat': { providerId: 'removed-provider', model: 'lite' },
    'agent.notify': null
  }
  const removed = invalidRoutes(current, providers)
  assert.deepEqual(removed, ['task.parse', 'agent.chat'])
  const replacement = routeUpdate(current, removed, 'task.parse', 'main', 'lite')
  assert.deepEqual(replacement.default, current.default)
  assert.equal(replacement['task.parse'].model, 'lite')
  assert.equal('agent.chat' in replacement, false)
  assert.equal(current['task.parse'].model, 'gone')
  assert.deepEqual(invalidRoutes(replacement, providers), [])
  assert.equal(routeUpdate(replacement, [], 'task.parse', '', '')['task.parse'], null)
  assert.deepEqual(routeUpdate(current, removed, '', '', ''), { default: current.default, 'agent.notify': null })
})
