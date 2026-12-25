import test from 'node:test'
import assert from 'node:assert/strict'
import {
  inboxPage, matchesInbox, mediaUrl, captureInput, webUrl,
  shiftPeriod, heatmapCells, notesOf, writeNotes, weeklyExcerpt,
  markedText, appendToken, reportPatch, previewLines, formatSelection, insertPicture
} from '../entry/src/main/ets/features/library/Model.ts'

test('inbox pagination deduplicates updated items and removes deleted and archived rows', () => {
  const first = [{ id: 'a', createdAt: '2026-12-01', status: 'later' },
    { id: 'b', createdAt: '2026-12-02', status: 'unread', readAt: '2026-12-03' }]
  const next = [{ id: 'b', createdAt: '2026-12-02', status: 'archived' },
    { id: 'a', deletedAt: '2026-12-03' },
    { id: 'c', createdAt: '2026-12-02', status: 'converted' }]
  const all = inboxPage(first, next)
  assert.deepEqual(all.map(x => x.id), ['c', 'b'])
  assert.deepEqual(all.filter(x => matchesInbox(x, 'all')).map(x => x.id), ['c'])
  assert.equal(matchesInbox(first[0], 'later'), true)
  assert.equal(matchesInbox(first[1], 'unread'), true)
  assert.equal(matchesInbox(all[1], 'archived'), true)
})

test('article media never uses protected API refs as image URLs', () => {
  const id = 'bdad7241-1345-4e08-82aa-f0ae97df9600'
  const src = '/api/v1/uploads/' + id
  const url = 'https://img.example/attachment?signed=example'
  const assets = [{ attachmentId: id, url }]
  assert.equal(mediaUrl(src, assets), url)
  assert.equal(mediaUrl('https://api.example' + src, assets), url)
  assert.equal(mediaUrl(src, []), '')
  assert.equal(mediaUrl(src, [{ attachmentId: id }]), '')
  assert.equal(mediaUrl('file:///oops', []), '')
  assert.equal(mediaUrl('//img.example/test.png', []), 'https://img.example/test.png')
  assert.equal(webUrl('javascript:foo'), '')
})

test('manual and extracted capture use distinct API fields and reject an empty title', () => {
  const preview = { title: 'original', contentJson: { type: 'doc', content: [] }, excerpt: 'intro', assets: [{}] }
  assert.deepEqual(captureInput('hello', ' https://example.org ', '', preview), {
    title: 'hello', source: 'mobile', originalUrl: 'https://example.org',
    contentJson: preview.contentJson, excerpt: 'intro'
  })
  assert.deepEqual(captureInput(' hello   ', '', '**manual**', {}), {
    title: 'hello', source: 'manual', originalUrl: null, markdown: '**manual**'
  })
  assert.throws(() => captureInput('', '', 'hi', {}))
  assert.throws(() => captureInput('test', 'file://blocked', '', {}))
})

test('history shifts reliably across year, leap day and week; heatmap starts on Monday', () => {
  assert.equal(shiftPeriod('2026-12-01', 'monthly', 1), '2027-01-01')
  assert.equal(shiftPeriod('2024-03-01', 'daily', -1), '2024-02-29')
  assert.equal(shiftPeriod('2026-12-28', 'weekly', 1), '2027-01-04')
  assert.equal(shiftPeriod('2026-01-01', 'yearly', -1), '2025-01-01')
  assert.equal(heatmapCells([{ date: '2026-12-27' }], 'day').length, 7)
  assert.equal(heatmapCells([{ date: '2026-12-28' }], 'day').length, 1)
  assert.equal(heatmapCells([{ date: '2026-12-27' }], 'month').length, 1)
})

test('notes preserve weekly generated content and omit following H2 sections', () => {
  const body = '# 周报\n\n## 洞察\n\n第一条\n\n## 复盘\n\n旧记录\n\n## 按目标\n\n进度 50%\n'
  const next = writeNotes(body, 'weekly', '新记录\n\n### 明天\n继续')
  assert.equal(notesOf(next, 'weekly'), '新记录\n\n### 明天\n继续')
  assert.equal(weeklyExcerpt(next, '洞察'), '第一条')
  assert.equal(weeklyExcerpt(next, '按目标'), '进度 50%')
  assert.equal(notesOf(writeNotes(next, 'weekly', ''), 'weekly'), '')
  assert.equal(notesOf(writeNotes('# 日报', 'daily', '日志'), 'daily'), '日志')
  assert.equal(notesOf('### 记录片段\n文本', 'daily'), '')
})

test('report patch sends only changed fields with revision, including clearing the whole body', () => {
  const base = { revision: 5, title: '日报', bodyMd: '1' }
  assert.equal(reportPatch(base, ' 日报 ', '1'), null)
  assert.deepEqual(reportPatch(base, '修正', '1'), { revision: 5, title: '修正' })
  assert.deepEqual(reportPatch(base, '', ''), { revision: 5, bodyMd: '' })
  assert.deepEqual(reportPatch({ ...base, revision: 6 }, '修正', '2'), { revision: 6, title: '修正', bodyMd: '2' })
})

test('inserted links are idempotent and distinguish task, inbox, and protected image references', () => {
  const id = 'ed23ca4a-0d1b-4107-9f3f-5d9ce1cf228e'
  const first = appendToken('# 回顾', 'task', id)
  assert.equal(appendToken(first, 'task', id), first)
  const full = appendToken(first, 'inbox', id)
  const result = insertPicture(full, full.length, full.length, id)
  assert.equal(result.end, result.value.length)
  const preview = previewLines(result.value, {
    tasks: { [id]: { title: '$&', status: 'done' } },
    inbox: { [id]: { title: '已删', deletedAt: '2026-12-24' } }
  })
  assert.equal(preview[0].level, 1)
  assert.equal(preview[1].done, true)
  assert.equal(preview[1].text, '$&')
  assert.equal(preview[2].gone, true)
  assert.equal(preview[3].kind, 'image')
  assert.equal(preview[3].id, id)
})

test('formatting toggles without changing adjacent text or losing native UTF-16 offsets', () => {
  const bold = formatSelection('晴 ☀️', 2, 4, 0)
  assert.deepEqual(bold, { value: '晴 **☀️**', start: 4, end: 6 })
  assert.equal(formatSelection(bold.value, bold.start, bold.end, 0).value, '晴 ☀️')
  assert.equal(formatSelection('一\n二\n三', 0, 3, 6).value, '1. 一\n2. 二\n三')
  assert.equal(formatSelection('链接', 0, 2, 9, 'https://example.com').value, '[链接](https://example.com)')
  assert.equal(formatSelection('链接', 0, 2, 9, 'file://blocked').value, '链接')
})


test('native preview handles mixed formatting, multiple references and literal code blocks', () => {
  const runs = markedText('**A** _B_ ~~C~~ [D](https://example.org)')
  assert.equal(runs[0].bold, true)
  assert.equal(runs[2].italic, true)
  assert.equal(runs[4].strike, true)
  assert.equal(runs[6].link, 'https://example.org')
  const fence = String.fromCharCode(96).repeat(3)
  const body = '> 引用\n[[task:a]] + [[inbox:b]]\n' + fence + '\n[[task:abc]]\n' + fence + '\n![img](https://img.example/one)'
  const lines = previewLines(body, {})
  assert.deepEqual(lines.map(line => line.kind), ['quote', 'task', '', 'inbox', 'codeBlock', 'image'])
  assert.equal(lines[4].text, '[[task:abc]]')
  assert.equal(lines[5].id, 'https://img.example/one')
  assert.equal(previewLines('![img](https://host.example/api/v1/uploads/aa)', {})[0].kind, '')
})
