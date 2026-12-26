import test from 'node:test'
import assert from 'node:assert/strict'
import { navigate, Page, FoldGap, PaneLayout, pushTarget, qrTicket, tabs, bottomTabs, quickTabs } from '../entry/src/main/ets/core/Workspace.ts'
import { guard } from '../entry/src/main/ets/core/Guard.ts'

test('phone, inner display, split window and tablet allocate every vp and preserve readable detail width', () => {
  for (let width = 280; width <= 2048; width++) {
    for (const detail of [true, false]) {
      const layout = new PaneLayout(width, detail)
      assert.equal(layout.rail + layout.main + layout.side, width)
      assert.equal(layout.side > 0, width >= 600)
      assert.ok(layout.main >= 280)
      if (detail && layout.side) assert.ok(layout.side >= 320)
      assert.equal(layout.rail, width < 840 ? 0 : width < 1200 ? 80 : 196)
    }
  }
  assert.equal(new PaneLayout(0, true).main, 360)
  assert.equal(new PaneLayout(NaN, false).side, 0)
})

test('a vertical hinge reserves space only when both panes fit the current window', () => {
  for (const detail of [true, false]) {
    for (const width of [680, 720, 840, 1200, 1360]) {
      const layout = new PaneLayout(width, detail, new FoldGap(width / 2 - 6, 12, width))
      assert.equal(layout.gap, 20)
      assert.equal(layout.rail + layout.main, width / 2 - 10)
      assert.equal(layout.side, width / 2 - 10)
      assert.equal(layout.rail + layout.main + layout.gap + layout.side, width)
    }
    for (const crease of [new FoldGap(354, 12, 720), new FoldGap(-2, 2, 840), new FoldGap(830, 15, 840),
      new FoldGap(120, 10, 840), new FoldGap(770, 2, 840)]) {
      assert.deepEqual(new PaneLayout(840, detail, crease), new PaneLayout(840, detail))
    }
  }
  assert.equal(new PaneLayout(840, true, new FoldGap(352, 5, 840)).rail, 0)
  assert.equal(new PaneLayout(360, true, new FoldGap(178, 4, 360)).side, 0)
})

test('fold, rotate and resize keep the top two page identities and their registered draft guard', async () => {
  for (const [root, route] of [['inbox', 'article'], ['reports', 'report'], ['todos', 'task'], ['me', 'thread']]) {
    const list = new Page(root, '', 1)
    const stack = navigate([list], list, route, 'picked', 2)
    const editor = stack[1]
    const draft = { text: '正在编辑', offset: 382 }
    guard.set(route, editor.id, async () => !draft.text)
    for (const width of [360, 600, 680, 712, 840, 1024, 1280, 780, 584, 360]) {
      const layout = new PaneLayout(width, true)
      assert.equal(layout.widthFor(stack, list) > 0, width >= 600)
      assert.equal(layout.widthFor(stack, editor), layout.side || layout.main)
      assert.equal(stack[1], editor)
      assert.equal(stack[0], list)
      assert.equal(await guard.allow(route, editor.id), false)
    }
    draft.text = ''
    assert.equal(await guard.allow(route, editor.id), true)
    guard.clear(route, editor.id)
  }
})

test('selecting a sibling replaces the detail, nested links retain their back path', () => {
  const root = new Page('inbox')
  const article = navigate([root], root, 'article', '1', 1)
  const nested = navigate(article, article[1], 'task', '2', 2)
  assert.deepEqual(nested.map(p => p.route), ['inbox', 'article', 'task'])
  assert.equal(new PaneLayout(825, true).widthFor(nested, root), 0)
  assert.deepEqual(navigate(nested, article[1], 'task', '3', 3).map(p => p.id), ['', '1', '3'])
  assert.deepEqual(navigate(article, root, 'article', '4', 4).map(p => p.id), ['', '4'])
  assert.deepEqual(navigate(nested, nested[2], 'article', '1', 4), article)
  for (const tab of tabs) assert.equal(navigate(nested, root, tab, '', 5).length, 1)
  assert.equal(navigate(nested, new Page('stale', '', 34), 'task', '', 6), nested)
  assert.equal(navigate(nested, root, '__proto__', '', 7), nested)
})

test('only a well-formed Vital push or QR can initiate navigation or login confirmation', () => {
  const id = '8960013b-9046-4b83-9f61-cdc986386e2c'
  assert.equal(pushTarget('vital://task/' + id).id, id)
  assert.equal(pushTarget('vital://day/' + id).route, 'days')
  assert.equal(pushTarget('vital://today').route, 'today')
  for (const bad of ['vital://task/evil', 'vital://task/' + id + '?url=x', 'https://task/' + id, 'vital://settings']) {
    assert.equal(pushTarget(bad), null)
  }
  const secret = 'a'.repeat(24)
  assert.deepEqual(qrTicket('vital-login:1:' + id + ':' + secret), { id, secret })
  assert.equal(qrTicket('vital-login:1:' + id + ':bad'), null)
  assert.equal(qrTicket('vital-login:2:' + id + ':' + secret), null)
})

test('mobile has five primary tabs, a profile shortcut and the same quick entry points', () => {
  assert.deepEqual([...bottomTabs, 'me'], tabs)
  assert.deepEqual(quickTabs, ['inbox', 'reports', 'me'])
  const root = new Page('reports')
  const next = navigate([root], root, 'task', '', 7, '读书')
  assert.equal(next[1].initialTitle, '读书')
  assert.equal(navigate(next, next[1], 'task', '', 8, '另一个标题')[1], next[1])
  assert.equal(navigate(next, root, 'task', 'existing', 9, '不应覆盖')[1].initialTitle, '')
})

test('background saves are isolated from back dialogs and stale editor registrations', async () => {
  guard.reset()
  const seen = []
  guard.set('task', 'one', async () => { throw new Error('must not ask on background') }, async () => {
    seen.push('one')
    throw new Error('offline')
  })
  guard.set('report', 'two', async () => false, async () => { seen.push('two') })
  await guard.flushAll()
  guard.clear('task', 'one')
  await guard.flushAll()
  guard.set('report', 'two', async () => true)
  await guard.flushAll()
  guard.reset()
  await guard.flushAll()
  assert.deepEqual(seen, ['one', 'two', 'two'])
})

test('saving a capture replaces its form so back returns to the previous screen', () => {
  const inbox = new Page('inbox')
  const compose = navigate([inbox], inbox, 'capture', '', 1)
  const article = navigate(compose, compose[1], 'article', 'new', 2)
  assert.deepEqual(article.map(p => p.route), ['inbox', 'article'])
  assert.equal(article[0], inbox)
})

test('new tasks inherit the active list and date without changing an existing draft or editor', () => {
  for (const route of ['todos', 'today', 'schedule', 'reports']) {
    const root = new Page(route, '', 1)
    root.initialList = 'project-list'
    root.initialDay = '2026-12-28'
    const stack = navigate([root], root, 'task', '', 2, 'review')
    const draft = stack.at(-1)
    assert.equal(draft.initialList, route === 'reports' ? '' : 'project-list')
    assert.equal(draft.initialDay, route === 'reports' ? '' : '2026-12-28')
    root.initialDay = '2026-12-30'
    assert.equal(navigate(stack, root, 'task', '', 3).at(-1), draft)
    assert.equal(draft.initialTitle, 'review')
    assert.notEqual(draft.initialDay, root.initialDay)
    const existing = navigate(stack, root, 'task', 'existing', 4).at(-1)
    assert.equal(existing.initialList, '')
    assert.equal(existing.initialDay, '')
  }
})
