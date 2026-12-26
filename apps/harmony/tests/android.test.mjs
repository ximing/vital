import { readdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import assert from 'node:assert/strict'
import test from 'node:test'
import { navigate, Page, tabs, titles } from '../entry/src/main/ets/core/Workspace.ts'

// Android routes are the changing baseline. This catches an unreviewed new screen.
// It does not assert that gestures or native device integrations have been exercised.
const screens = {
  '(tabs)/index': 'today', '(tabs)/todos': 'todos', '(tabs)/schedule': 'schedule',
  '(tabs)/inbox': 'inbox', '(tabs)/reports': 'reports', '(tabs)/me': 'me',
  'inbox/[id]': 'article', 'reports/[id]': 'report', 'threads/[id]': 'thread',
  activity: 'activity', days: 'days', habits: 'habits', memory: 'memory', search: 'search', threads: 'threads',
  login: 'login', register: 'login', onboarding: 'welcome'
}

test('every Android screen has a reviewed native destination, including nested details', () => {
  const root = fileURLToPath(new URL('../../mobile/app/', import.meta.url))
  const android = readdirSync(root, { recursive: true })
    .filter(file => file.endsWith('.tsx') && !file.endsWith('_layout.tsx'))
    .map(file => file.replaceAll('\\', '/').slice(0, -4)).sort()
  assert.deepEqual(android, Object.keys(screens).sort())
  assert.deepEqual(Object.entries(screens).filter(([name]) => name.startsWith('(tabs)/')).map(([, dest]) => dest), tabs)
  for (const target of Object.values(screens)) {
    if (target === 'login' || target === 'welcome') continue
    assert.ok(titles[target])
    const start = new Page('today')
    assert.equal(navigate([start], start, target, '', 2).at(-1).route, target)
  }
})

test('weekly onboarding opens the weekly overview and preserves it on the return from a report', () => {
  const home = new Page('me')
  const weekly = navigate([home], home, 'reports', 'weekly', 1)
  assert.equal(weekly[0].id, 'weekly')
  const report = navigate(weekly, weekly[0], 'report', 'sample', 2)
  assert.equal(report[0], weekly[0])
  assert.equal(report[1].route, 'report')
})
