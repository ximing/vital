import test from 'node:test'
import assert from 'node:assert/strict'
import {
  captureInput, captureSource, reportRefreshMode, draftEmbeds, eventTime, insertEntity, markedText, previewLines,
  formatSelection, notesOf, writeNotes, weeklyExcerpt
} from '../entry/src/main/ets/features/library/Model.ts'

test('nested marks and link captions keep their styles without activating escaped text', () => {
  const parts = markedText('**完成 _下周_** ~~[**链接**](https://example.org)~~ \\*原样\\* \x60_代码_\x60')
  assert.equal(parts.map(x => x.text).join(''), '完成 下周 链接 *原样* _代码_')
  const nested = parts.find(x => x.text === '下周')
  assert.equal(nested.bold && nested.italic, true)
  const linked = parts.find(x => x.text === '链接')
  assert.equal(linked.bold && linked.strike, true)
  assert.equal(linked.link, 'https://example.org')
  assert.equal(parts.at(-1).code, true)
  assert.equal(parts.at(-1).italic, false)
  assert.equal(markedText('[link](javascript:alert)').some(x => x.link), false)
  assert.equal(markedText('snake_case_key').map(x => x.text).join(''), 'snake_case_key')
})

test('tables preserve inline code and escaped pipes, support per-column alignment and terminate at paragraphs', () => {
  const lines = previewLines([
    '| 左 | 中 | 右 |', '|:---|:---:|---:|', '| a\\|b | \x60x|y\x60 | **4** |', '续文'
  ].join('\n'), {})
  assert.equal(lines.length, 2)
  assert.equal(lines[0].kind, 'table')
  assert.deepEqual(lines[0].align, ['left', 'center', 'right'])
  const cells = lines[0].cells[1].map(markedText)
  assert.equal(cells[0].map(x => x.text).join(''), 'a|b')
  assert.equal(cells[1][0].text, 'x|y')
  assert.equal(cells[1][0].code, true)
  assert.equal(cells[2][0].bold, true)
  assert.equal(lines[1].text, '续文')
  assert.notEqual(previewLines('a|b\n---|---|---', {})[0].kind, 'table')
})

test('report tables resolve live references, leaving escaped, deleted and code examples inactive', () => {
  const [table] = previewLines([
    '| 计划 | 来源 |', '| --- | --- |', '| [[task:abc]] | [[inbox:123]] |',
    '| \x60[[task:abc]]\x60 | \\[[inbox:123]] |', '| [[task:def]] | **文字** |'
  ].join('\n'), { tasks: { abc: { title: '登山', status: 'done' }, def: { title: '原计划', deletedAt: 'gone' } },
    inbox: { '123': { title: '游记' } } })
  const [, active, literal, deleted] = table.cellRuns
  assert.equal(active[0][0].reference.text, '登山')
  assert.equal(active[0][0].strike, true)
  assert.equal(active[1][0].reference.kind, 'inbox')
  assert.equal(literal.flat().some(run => run.reference), false)
  assert.equal(literal[0][0].code, true)
  assert.equal(deleted[0][0].reference, undefined)
  assert.equal(deleted[0][0].strike, true)
  assert.equal(deleted[1][0].bold, true)
})

test('Markdown keeps list and quotation levels and avoids live links in code', () => {
  const lines = previewLines([
    '#### 本周 ###', '> > 两层', '    - [x] 已办', '  + [ ] 待办', '---',
    '\x60[[task:abc]]\x60', '\\[[task:def]]', '~~~md', '[[task:abc]]', '~~~',
    '  - [[task:123]]', '[[inbox:456]]'
  ].join('\n'), { tasks: { '123': { status: 'done', title: '整理' } }, inbox: { '456': { deletedAt: 'gone' } } })
  assert.equal(lines[0].level, 4)
  assert.equal(lines[0].text, '本周')
  assert.equal(lines[1].kind, 'quote')
  assert.equal(lines[1].indent, 2)
  assert.equal(lines[2].indent, 2)
  assert.match(lines[2].text, /^☑/)
  assert.match(lines[3].text, /^☐/)
  assert.equal(lines[4].kind, 'horizontalRule')
  assert.equal(lines[7].kind, 'codeBlock')
  assert.deepEqual(lines.filter(x => x.id).map(x => x.id), ['123', '456'])
  assert.equal(lines[8].done, true)
  assert.equal(lines[8].text, '整理')
  assert.equal(lines[9].gone, true)
})

test('report notes and weekly excerpts skip heading-like text in fenced examples', () => {
  const before = ['# 周报', '\x60\x60\x60txt', '## 复盘', '示例', '\x60\x60\x60', '## 洞察', '保留洞察'].join('\n')
  const notes = '前文\n~~~~\n## 按目标\n~~~\n## 复盘\n~~~~\n后文'
  const body = before + '\n\n## 复盘\n\n' + notes + '\n\n## 按目标\n原目标\n'
  assert.equal(notesOf(body, 'weekly'), notes)
  assert.equal(weeklyExcerpt(body, '按目标'), '原目标')
  const next = writeNotes(body, 'weekly', '新记录')
  assert.equal(next.startsWith(before), true)
  assert.equal(notesOf(next, 'weekly'), '新记录')
  assert.equal(weeklyExcerpt(next, '洞察'), '保留洞察')
  assert.equal(weeklyExcerpt(next, '按目标'), '原目标')
  assert.equal(writeNotes(next, 'weekly', '新记录'), next)
})

test('task and article insertions replace the selection in UTF-16 and avoid duplicate references', () => {
  const text = '🌱第一行\n下一行'
  const edit = insertEntity(text, 5, 2, 'task', 'a-b')
  assert.equal(edit.value, '🌱\n[[task:a-b]]\n下一行')
  assert.equal(edit.start, edit.end)
  const duplicate = insertEntity(edit.value, 0, 0, 'task', 'a-b')
  assert.equal(duplicate.value, edit.value)
  assert.equal(duplicate.value.slice(duplicate.start, duplicate.end), '[[task:a-b]]')
  assert.equal(insertEntity('', 8, 8, 'inbox', '42').value, '[[inbox:42]]\n')
  assert.equal(insertEntity(text, 6, 0, 'unknown', '42').value, text)
  assert.equal(insertEntity(text, -1, 0, 'task', 'bad]]').value, text)
})

test('heading levels replace each other and toggling code fences restores the selection', () => {
  const heading = formatSelection('### 标题', 4, 6, 10)
  assert.equal(heading.value, '## 标题')
  assert.equal(formatSelection(heading.value, heading.start, heading.end, 10).value, '标题')
  const fenced = formatSelection('内容', 0, 2, 8)
  assert.equal(fenced.value.slice(fenced.start, fenced.end), '内容')
  assert.equal(formatSelection(fenced.value, fenced.start, fenced.end, 8).value, '内容')
  assert.equal(formatSelection(fenced.value, 0, fenced.value.length, 8).value, '内容')
})

test('synchronization loads drafts safely and refreshes embeds without replacing local edits', () => {
  const head = { tasksMaxUpdatedAt: 'a', inboxMaxUpdatedAt: 'b', reportsMaxUpdatedAt: 'c' }
  assert.equal(reportRefreshMode(null, null, false, false), 'full')
  assert.equal(reportRefreshMode(null, head, true, false), 'full')
  assert.equal(reportRefreshMode(head, null, true, true), 'hold')
  assert.equal(reportRefreshMode(head, { ...head }, true, true), 'hold')
  for (const key of Object.keys(head)) {
    const newHead = { ...head, [key]: 'd' }
    assert.equal(reportRefreshMode(head, newHead, true, true), 'embeds')
    assert.equal(reportRefreshMode(head, newHead, true, false), 'full')
  }
})

test('embeds from a stale GET or PATCH keep only referenced unsaved labels and prefer fresh statuses', () => {
  const current = { tasks: { a: { title: '任务', status: 'todo' }, b: { title: '已移除' } },
    inbox: { c: { title: '刚刚插入' } } }
  const remote = { tasks: { a: { title: '任务', status: 'done' } }, inbox: {} }
  const result = draftEmbeds(remote, current, '[[task:a]]\n[[inbox:c]]')
  assert.equal(result.tasks.a.status, 'done')
  assert.equal(result.inbox.c.title, '刚刚插入')
  assert.equal(result.tasks.b, undefined)
  assert.deepEqual(remote.inbox, {})
  assert.equal(current.tasks.a.status, 'todo')
})

test('capture falls back to an extracted title and labels the original channel', () => {
  const input = captureInput('   ', 'https://example.org', '', { title: '  原文标题 ' })
  assert.equal(input.title, '原文标题')
  assert.equal(captureSource(input.source), '手机收藏')
  assert.equal(captureSource('manual'), '手动记录')
  assert.equal(captureSource('extension'), '插件收藏')
  assert.equal(captureSource('wechat'), '微信收藏')
  assert.equal(captureSource('web'), '网页收藏')
})

test('capture and report event timestamps respect day boundaries in the user time zone', () => {
  const now = Date.parse('2026-01-01T16:10:00Z')
  const event = '2026-01-01T15:55:00Z'
  assert.equal(eventTime(event, 'Asia/Shanghai', false, now), '昨天')
  assert.equal(eventTime(event, 'UTC', false, now), '15:55')
  assert.equal(eventTime(event, 'Asia/Shanghai', true, now), '15 分钟前')
  assert.equal(eventTime('2025-12-31T12:00:00Z', 'Asia/Shanghai', false, now), '2025-12-31')
  assert.equal(eventTime('invalid', 'UTC', false, now), '')
})
