import test from 'node:test'
import assert from 'node:assert/strict'
import {
  articleAssetId, articleOpenPatch, articleSpan, renewArticleAssets, mergeReportDraft, reportPatch,
  writeNotes, notesOf, searchPage, heatOpacity, periodCaption
} from '../entry/src/main/ets/features/library/Model.ts'

const base = { id: 'r1', type: 'weekly', revision: 3, title: '周报',
  bodyMd: '## 洞察\n\n旧洞察\n\n## 复盘\n\n原文\n\n## 按目标\n\n旧进度\n' }
const draft = writeNotes(base.bodyMd, base.type, '本机笔记\n\n### 明天\n计划')
const latest = { ...base, revision: 5, title: '另一台设备',
  bodyMd: base.bodyMd.replace('旧洞察', '远端新增洞察').replace('旧进度', '新进度') }

test('weekly notes rebase onto the newest generated sections and patch only the new revision', () => {
  const merged = mergeReportDraft(base, latest, base.title, draft)
  assert.equal(merged.title, latest.title)
  assert.match(merged.body, /远端新增洞察/)
  assert.match(merged.body, /新进度/)
  assert.equal(notesOf(merged.body, 'weekly'), notesOf(draft, 'weekly'))
  assert.deepEqual(merged.overwrites, [])
  assert.deepEqual(reportPatch(latest, merged.title, merged.body), { revision: 5, bodyMd: merged.body })
  const changedAgain = { ...latest, revision: 6, bodyMd: latest.bodyMd.replace('新进度', '再次更新') }
  const second = mergeReportDraft(base, changedAgain, base.title, draft)
  assert.match(second.body, /再次更新/)
  assert.equal(reportPatch(changedAgain, second.title, second.body).revision, 6)
})

test('title conflicts cannot revert remote body edits, and equivalent edits require no PATCH', () => {
  const changed = mergeReportDraft(base, latest, '  标题修改 ', base.bodyMd)
  assert.deepEqual(changed.overwrites, ['标题'])
  assert.deepEqual(reportPatch(latest, changed.title, changed.body), { revision: 5, title: '标题修改' })
  const same = mergeReportDraft(base, latest, latest.title, base.bodyMd)
  assert.equal(reportPatch(latest, same.title, same.body), null)
  const clear = mergeReportDraft(base, latest, '', base.bodyMd)
  assert.equal(clear.title, latest.title)
})

test('overlapping notes require confirmation and keep independent goals even when clearing notes', () => {
  const remote = { ...latest, bodyMd: writeNotes(latest.bodyMd, 'weekly', '远端笔记') }
  const clear = mergeReportDraft(base, remote, base.title, writeNotes(base.bodyMd, 'weekly', ''))
  assert.deepEqual(clear.overwrites, ['复盘段'])
  assert.equal(notesOf(clear.body, 'weekly'), '')
  assert.match(clear.body, /新进度/)
  const merged = mergeReportDraft(base, remote, '本机', '全文全新')
  assert.deepEqual(merged.overwrites, ['标题', '全部正文'])
  assert.equal(merged.body, '全文全新')
  const sameNotes = mergeReportDraft(base, remote, base.title, writeNotes(base.bodyMd, 'weekly', '远端笔记'))
  assert.equal(reportPatch(remote, sameNotes.title, sameNotes.body), null)
})

test('a remote edit limited to notes is retained when the other editor edited only the list', () => {
  const remote = { ...base, revision: 4, bodyMd: writeNotes(base.bodyMd, 'weekly', '远端笔记') }
  const merged = mergeReportDraft(base, remote, base.title, latest.bodyMd)
  assert.equal(notesOf(merged.body, 'weekly'), '远端笔记')
  assert.match(merged.body, /新进度/)
  assert.deepEqual(merged.overwrites, [])
  const erased = mergeReportDraft(base, { ...base, revision: 4 }, base.title, '')
  assert.equal(erased.body, '')
})

test('merging rejects a missing or unrelated report and non-current revisions', () => {
  for (const change of [{ id: 'wrong' }, { type: 'yearly' }, { revision: 2 },
    { revision: 2.1 }, { revision: null }, { bodyMd: null }, { title: null }]) {
    assert.throws(() => mergeReportDraft(base, { ...latest, ...change }, base.title, draft), /远端复盘版本/)
  }
})

test('a live reader never reverses an unread action in the other pane', () => {
  const unread = { id: 'article-1', status: 'unread', readAt: null }
  const stamp = '2026-12-26T02:30:00Z'
  assert.deepEqual(articleOpenPatch(true, unread, stamp), { readAt: stamp })
  assert.equal(articleOpenPatch(true, { ...unread, readAt: stamp }, stamp), null)
  assert.equal(articleOpenPatch(false, unread, stamp), null)
  assert.equal(articleOpenPatch(true, { ...unread, deletedAt: stamp }, stamp), null)
})

test('rich reader spans preserve stacked script, link and emphasis styles', () => {
  const run = articleSpan('2', [{ type: 'link', attrs: { href: 'https://example.test' } },
    { type: 'italic' }, { type: 'underline' }, { type: 'superscript' }, { type: 'highlight' }, { type: 'bold' }])
  assert.equal(run.text, '2')
  assert.equal(run.script, 'superscript')
  assert.equal(run.link, 'https://example.test')
  assert.equal(run.italic && run.underline && run.highlight && run.bold, true)
  const sub = articleSpan('i', [{ type: 'subscript' }, { type: 'code' }, { type: 'strike' },
    { type: 'link', attrs: { href: 'javascript:alert(1)' } }])
  assert.equal(sub.script, 'subscript')
  assert.equal(sub.link, '')
  assert.equal(sub.code && sub.strike, true)
})

test('private image retries use the article asset list, with renewal independent of the update stamp', () => {
  const id = 'ef8d0e7b-79c2-4d0e-8d9b-e301156eb39b'
  const url = '/api/v1/uploads/' + id
  const assets = [{ attachmentId: id }]
  assert.equal(articleAssetId(url, assets), id)
  assert.equal(articleAssetId('https://host.test' + url + '?download=1', assets), id)
  assert.equal(articleAssetId('https://host.test/public.png', assets), '')
  assert.equal(articleAssetId(url, []), '')
  assert.equal(articleAssetId(url + '/unrelated', assets), '')
  const now = Date.now()
  assert.equal(renewArticleAssets(now, now + 4 * 3600000), false)
  assert.equal(renewArticleAssets(now, now + 5 * 3600000), true)
  assert.equal(renewArticleAssets(now, now + 8 * 3600000), true)
})

test('typed search respects the picker type, keeps rank and removes duplicates across cursor pages', () => {
  const results = [{ type: 'task', task: { id: 'same', title: '旧标题' } },
    { type: 'inbox', inbox: { id: 'same', title: '文章' } }]
  const next = [{ type: 'task', task: { id: 'same', title: '新标题' } },
    { type: 'report', report: { id: 'report1' } }, { type: 'unknown' }, { type: 'task' }]
  const merged = searchPage(results, next, '')
  assert.deepEqual(merged.map(x => x.type), ['task', 'inbox', 'report'])
  assert.equal(merged[0].task.title, '新标题')
  assert.deepEqual(searchPage(results, next, 'inbox'), [results[1]])
  assert.deepEqual(searchPage(results, next, 'task'), [next[0]])
  assert.deepEqual(searchPage(merged, [{ type: 'task', task: { id: 'same', deletedAt: 'yesterday' } }], 'task'), [])
})

test('period captions account for exclusive week end, ISO week years and Chinese weekdays', () => {
  assert.equal(periodCaption('daily', '2024-02-29', ''), '2024-02-29 · 周四')
  assert.equal(periodCaption('weekly', '2020-12-28', '2021-01-04'), '12-28 – 01-03 · W53')
  assert.equal(periodCaption('weekly', '2024-12-30', '2025-01-06'), '12-30 – 01-05 · W1')
  assert.equal(periodCaption('weekly', '2026-09-07', ''), '09-07 – 09-13 · W37')
  assert.equal(periodCaption('monthly', '2026-11-01', ''), '2026-11')
  assert.equal(periodCaption('yearly', '2026-01-01', ''), '2026')
})

test('calendar heat has five steps and caps exceptionally busy days', () => {
  assert.equal(heatOpacity(0), 0)
  for (let count = 1; count <= 5; count++) assert.ok(heatOpacity(count) > heatOpacity(count - 1))
  assert.equal(heatOpacity(5), heatOpacity(40))
  assert.equal(heatOpacity(NaN), 0)
})
