import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import {
  applyInboxDelta, captureInput, captureSource, reportRefreshMode, draftEmbeds, eventTime, extractTableCellBlocks,
  formatClock, formatDay, insertEntity, markedText, mediaUrl, previewLines, formatSelection, notesOf,
  reportSnippet, textFingerprint, webUrl, writeNotes, weeklyExcerpt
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
  assert.equal(lines[2].marker, '☑')
  assert.equal(lines[2].text, '已办')
  assert.equal(lines[3].marker, '☐')
  assert.equal(lines[3].text, '待办')
  assert.equal(lines[4].kind, 'horizontalRule')
  assert.equal(lines[5].text, '\x60[[task:abc]]\x60\n\\[[task:def]]')
  assert.equal(lines[6].kind, 'codeBlock')
  assert.deepEqual(lines.filter(x => x.id).map(x => x.id), ['123', '456'])
  assert.equal(lines[7].done, true)
  assert.equal(lines[7].text, '整理')
  assert.equal(lines[8].gone, true)
})

test('Markdown parses balanced-paren URLs, merges consecutive paragraphs, extracts ordered markers and links continuous quotes', () => {
  const wiki = 'https://en.wikipedia.org/wiki/Foo_(bar)'
  const runs = markedText('(参考 [Wiki](' + wiki + ') 与 [**Nested**](https://example.org/a_(b_(c))))')
  const wikiRun = runs.find(x => x.text === 'Wiki')
  assert.equal(wikiRun?.link, wiki)
  const nestedRun = runs.find(x => x.text === 'Nested')
  assert.equal(nestedRun?.link, 'https://example.org/a_(b_(c))')
  assert.equal(nestedRun?.bold, true)
  assert.equal(runs.at(-1)?.text, ')')
  assert.equal(markedText('[bad](javascript:alert(1))').some(x => x.link), false)

  const imgUrl = 'https://upload.wikimedia.org/wiki/File:Foo_(bar).png'
  const imgLines = previewLines('![示例](' + imgUrl + ')\n![](' + imgUrl + ')', {})
  assert.equal(imgLines.length, 2)
  assert.equal(imgLines[0].kind, 'image')
  assert.equal(imgLines[0].id, imgUrl)
  assert.equal(imgLines[1].kind, 'image')
  assert.equal(imgLines[1].id, imgUrl)

  const doc = previewLines([
    '第一行正文',
    '第二行正文',
    '',
    '独立第二段',
    '1. 第一步',
    '12. 第十二步',
    '- 无序条目',
    '> 引用第一段',
    '>',
    '> 引用第二段',
    '',
    '> 独立引用块'
  ].join('\n'), {})
  assert.equal(doc[0].text, '第一行正文\n第二行正文')
  assert.equal(doc[1].text, '独立第二段')
  assert.equal(doc[2].marker, '1.')
  assert.equal(doc[2].text, '第一步')
  assert.equal(doc[3].marker, '12.')
  assert.equal(doc[3].text, '第十二步')
  assert.equal(doc[4].marker, '•')
  assert.equal(doc[4].text, '无序条目')
  assert.equal(doc[5].kind, 'quote')
  assert.equal(doc[5].quoteContinue, true)
  assert.equal(doc[5].quoteFollow, undefined)
  assert.equal(doc[6].kind, 'quote')
  assert.equal(doc[6].quoteFollow, true)
  assert.equal(doc[6].quoteContinue, undefined)
  assert.equal(doc[7].kind, 'quote')
  assert.equal(doc[7].quoteFollow, undefined)
  assert.equal(doc[7].quoteContinue, undefined)
})

test('captureInput combines extracted web content with personal notes without mutating the preview', () => {
  const originalContent = [{ type: 'paragraph', content: [{ type: 'text', text: '网页正文' }] }]
  const preview = {
    title: '原文标题',
    contentJson: { type: 'doc', content: originalContent },
    extractedText: '网页正文',
    excerpt: '摘要',
    siteName: 'Example'
  }
  const combined = captureInput('', 'https://example.org/post', '第一条笔记\n补充行', preview)
  assert.equal(combined.title, '原文标题')
  assert.equal(combined.siteName, 'Example')
  assert.equal(combined.excerpt, '摘要')
  assert.equal(combined.contentJson.type, 'doc')
  assert.equal(combined.contentJson.content[0].type, 'blockquote')
  assert.equal(combined.contentJson.content[1].type, 'horizontalRule')
  assert.equal(combined.contentJson.content[2].content[0].text, '网页正文')
  assert.equal(preview.contentJson.content.length, 1)
  assert.match(combined.extractedText, /^第一条笔记\n补充行\n\n网页正文$/)

  const textOnly = captureInput('标题', 'https://example.org/a', '备注', { extractedText: '提取文本', siteName: 'Site' })
  assert.equal(textOnly.markdown, '备注\n\n---\n\n提取文本')
  assert.equal(textOnly.siteName, 'Site')

  assert.equal(textFingerprint('hello'), textFingerprint('hello'))
  assert.notEqual(textFingerprint('hello'), textFingerprint('hello!'))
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
  assert.equal(formatDay(new Date(now), 'Asia/Shanghai'), '2026-01-02')
  assert.equal(formatDay(new Date(now), 'UTC'), '2026-01-01')
  assert.equal(formatClock(new Date(now), 'Asia/Shanghai'), '00:10')
  assert.equal(formatClock(new Date(now), 'UTC'), '16:10')
})

test('webUrl allows safe mailto links while keeping media and capture HTTP-only', () => {
  assert.equal(webUrl('mailto:hello@example.com'), 'mailto:hello@example.com')
  assert.equal(webUrl('mailto:hello@example.com?subject=Vital'), 'mailto:hello@example.com?subject=Vital')
  assert.equal(webUrl('mailto:not-an-email'), '')
  assert.equal(webUrl('mailto:a@b.com\nBcc:evil@x.com'), '')
  assert.equal(mediaUrl('mailto:hello@example.com', []), '')
  assert.throws(() => captureInput('联系', 'mailto:hello@example.com', '', {}))
  const mdLink = markedText('[联系我们](mailto:hello@example.com)')
  assert.equal(mdLink[0].text, '联系我们')
  assert.equal(mdLink[0].link, 'mailto:hello@example.com')
})

test('inlineRuns parses GFM bare URLs and decodes common HTML entities outside inline code', () => {
  const bare = markedText('详见https://example.org/a_b_(c)。以及 **https://example.org/hi**, 结束')
  const firstLink = bare.find(x => x.text === 'https://example.org/a_b_(c)')
  assert.equal(firstLink?.link, 'https://example.org/a_b_(c)')
  const boldLink = bare.find(x => x.text === 'https://example.org/hi')
  assert.equal(boldLink?.link, 'https://example.org/hi')
  assert.equal(boldLink?.bold, true)
  const entities = markedText('A &amp; B &lt;C&gt; &quot;D&quot; &#39;E&#39;&nbsp;`\x26amp;`')
  assert.equal(entities[0].text, 'A & B <C> "D" \'E\'\u00A0')
  assert.equal(entities[1].text, '&amp;')
  assert.equal(entities[1].code, true)
})

test('library native views enforce virtualization, precomputed markdown, unmount safety and pagination stability', () => {
  const lib = file => readFileSync(new URL('../entry/src/main/ets/features/library/' + file, import.meta.url), 'utf8')

  const inbox = lib('Inbox.ets')
  assert.match(inbox, /class InboxRow/)
  assert.match(inbox, /implements IDataSource/)
  assert.match(inbox, /onDataAdd\(/)
  assert.match(inbox, /LazyForEach\(this\.source/)
  assert.match(inbox, /\.cachedCount\(6\)/)
  assert.match(inbox, /row\.id \+ ':' \+ row\.updatedAt \+ ':' \+ row\.header/)
  assert.match(inbox, /if \(row\.header\)/)
  assert.match(inbox, /syncUnreadCount\(/)
  assert.doesNotMatch(inbox, /this\.items\[index - 1\]/)
  assert.doesNotMatch(inbox, /else if \(str\(item, 'inwitDocumentId'\)\)/)
  assert.doesNotMatch(inbox, /this\.scroller\.scrollToIndex\(0/)
  assert.doesNotMatch(inbox, /disabled: this\.busy \|\| !this\.link\.trim\(\) \|\| this\.notes\.trim\(\) !== ''/)

  const markdown = lib('Markdown.ets')
  assert.match(markdown, /@State private blocks: Block\[\] = \[\]/)
  assert.doesNotMatch(markdown, /JSON\.stringify\(/)
  assert.doesNotMatch(markdown, /private version: number/)
  assert.match(markdown, /\$r\('app\.color\.accent'\)/)
  assert.match(markdown, /\$r\('app\.color\.blue'\)/)
  assert.doesNotMatch(markdown.slice(markdown.indexOf('build()')), /reportBlock\(/)

  const reader = lib('Reader.ets')
  assert.match(reader, /run\.code \? \$r\('app\.color\.mutedSurface'\)/)
  assert.match(reader, /radius: run\.code && !run\.highlight \? 4 : 3/)
  assert.match(reader, /run\.reference\.kind === 'task' \? \$r\('app\.color\.accent'\) : \$r\('app\.color\.blue'\)/)
  assert.match(reader, /this\.block\.marker/)
  assert.match(reader, /this\.block\.quoteContinue/)

  const reportImage = lib('ReportImage.ets')
  assert.match(reportImage, /private alive: boolean = false/)
  assert.match(reportImage, /private seq: number = 0/)
  assert.match(reportImage, /@Watch\('onSourceProp'\) imageId: string/)
  assert.match(reportImage, /@Watch\('onSourceProp'\) initialUrl: string/)

  const article = lib('Article.ets')
  assert.match(article, /@Prop @Watch\('onItemChange'\) itemId: string/)
  assert.match(article, /@State private errandBusy: boolean = false/)
  assert.match(article, /markReadSilently/)
  assert.doesNotMatch(article, /这篇收集已转为待办，请在待办中关联线程/)

  const reports = lib('Reports.ets')
  assert.doesNotMatch(reports, /\* 0\.52/)
  assert.doesNotMatch(reports, /this\.heat\.find\(/)
  assert.match(reports, /heatMap: Map<string, Obj>/)
  assert.match(reports, /selectHeatDate\(/)
  assert.match(reports, /periodSummary\(/)
  assert.match(reports, /str\(cell, 'date'\) \|\| \('pad-' \+ index\.toString\(\)\)/)

  const editor = lib('ReportEditor.ets')
  assert.match(editor, /@Prop @Watch\('onReportChange'\) reportId: string/)
  assert.match(editor, /if \(!uploaded\) return/)
  assert.match(editor, /\/abort'/)
  assert.match(editor, /@State private previewParts: ReportPreviewPart\[\] = \[\]/)
  assert.doesNotMatch(editor, /private previewVersion: number/)
  assert.match(editor, /textFingerprint\(part\.text\)/)
  assert.match(editor, /this\.notesBase = this\.body/)
  assert.match(editor, /private selectionTimer: number = -1/)
  assert.match(editor, /clearTimeout\(this\.selectionTimer\)/)
  assert.match(editor, /private pollTimer: number = -1/)
  assert.match(editor, /private pendingRefresh: boolean = false/)
  assert.match(editor, /\.constraintSize\(\{ minHeight: this\.paneWidth > 560/)
  assert.match(editor, /\.constraintSize\(\{ minHeight: this\.paneWidth > 600/)

  const review = lib('Review.ets')
  assert.match(review, /@Prop @Watch\('onReportChange'\) reportId: string/)
  assert.match(review, /@State private pendingIds: string\[\] = \[\]/)
  assert.match(review, /str\(obj\(res, 'undo'\), 'completionId'\)/)

  const search = lib('Search.ets')
  assert.match(search, /if \(!value\.trim\(\)\) \{\s*this\.found = \[\]/)
  assert.match(search, /this\.page > 1/)
  assert.match(search, /VSkeletonRows\(\{ count: 4, compact: true \}\)/)
  assert.match(search, /this\.paneWidth < 600/)
  assert.match(search, /\.bindSheet\(\$\$this\.previewOpen/)
  assert.match(search, /SheetSize\.MEDIUM, SheetSize\.LARGE/)
  assert.match(search, /打开完整编辑/)
  assert.match(search, /togglePreviewDone\(/)

  assert.match(inbox, /sync\.addDeltaListener\(/)
  assert.match(inbox, /applyInboxDelta\(/)
  assert.match(inbox, /VSkeletonRows\(\{ count: 5 \}\)/)
  assert.match(inbox, /vToast\.success\('已转为待办', '', '查看任务', \(\) => this\.go\('task', taskId\)\)/)
  assert.doesNotMatch(inbox, /for \(let i = 0; i < count; i\+\+\)/)

  assert.match(reports, /VSkeletonRows\(\{ count: 4 \}\)/)
  assert.match(reports, /VCalendarSheet\(\{/)
  assert.match(reports, /weekStartsOn: this\.weekStart\(\)/)
  assert.match(reports, /maxDate: this\.today\(\)/)
  assert.match(reports, /继续编辑/)
  assert.match(reports, /写复盘/)

  assert.match(editor, /private mode: number = 0/)
  assert.match(editor, /enterEditFromPreview\(/)
  assert.match(editor, /tag: 'report-upload'/)
  assert.match(editor, /resumeKey: this\.reportId/)
  assert.match(editor, /api\.cancelPending\('report-upload'\)/)
  assert.match(editor, /取消上传/)

  assert.match(markdown, /reportBlocks\(previewLines\(/)
  assert.match(markdown, /Flex\(\{ wrap: FlexWrap\.Wrap, alignItems: ItemAlign\.Center/)
  assert.match(markdown, /this\.copyEnabled \? CopyOptions\.LocalDevice : CopyOptions\.None/)

  assert.match(reader, /extractTableCellBlocks\(/)
  assert.match(reader, /cellBlocks: TableCellBlock\[\]\[\]\[\]/)
  assert.match(reader, /richCell\(/)
  assert.match(reader, /cellCode\(/)
})

test('applyInboxDelta merges sync changes in place by id and honors active filter and deletions', () => {
  const initial = [
    { id: '1', title: '旧标题', status: 'unread', createdAt: '2026-12-20T10:00:00Z', updatedAt: '2026-12-20T10:00:00Z', siteName: 'Blog' },
    { id: '2', title: '稍后看', status: 'later', createdAt: '2026-12-19T10:00:00Z', updatedAt: '2026-12-19T10:00:00Z' },
    { id: '3', title: '待删', status: 'unread', createdAt: '2026-12-18T10:00:00Z', updatedAt: '2026-12-18T10:00:00Z' }
  ]
  const delta = [
    { id: '1', title: '新标题', status: 'unread', updatedAt: '2026-12-21T10:00:00Z' },
    { id: '2', status: 'archived', updatedAt: '2026-12-21T10:00:00Z' },
    { id: '3', deletedAt: '2026-12-21T10:00:00Z' },
    { id: '4', title: '新收集', status: 'unread', createdAt: '2026-12-22T10:00:00Z', updatedAt: '2026-12-22T10:00:00Z' }
  ]
  const mergedAll = applyInboxDelta(initial, delta, 'all')
  assert.deepEqual(mergedAll.map(x => x.id), ['4', '1'])
  assert.equal(mergedAll[1].title, '新标题')
  assert.equal(mergedAll[1].siteName, 'Blog')

  const mergedArchived = applyInboxDelta([], delta, 'archived')
  assert.deepEqual(mergedArchived.map(x => x.id), ['2'])

  const mergedUnread = applyInboxDelta(initial, [{ id: '1', status: 'later' }], 'unread')
  assert.deepEqual(mergedUnread.map(x => x.id), ['3'])
})

test('previewLines assigns inlineGroup only to mixed text+entity runs and keeps standalone chips ungrouped', () => {
  const embeds = {
    tasks: { a1: { title: '写周报', status: 'todo' }, b2: { title: '核对数据', status: 'done' } },
    inbox: { c3: { title: '设计规范' } }
  }
  const lines = previewLines([
    '今天完成 [[task:a1]] 并参考 [[inbox:c3]] 输出结论',
    '[[task:b2]]',
    '- 推进 [[task:a1]] 进度',
    '> 请核对 [[task:b2]] 是否完成',
    '文字 ![封面](https://img.example/a.png) 补充 [[task:a1]]'
  ].join('\n'), embeds)

  // Line 1: 5 segments sharing one inlineGroup
  const line1 = lines.slice(0, 5)
  assert.ok(line1[0].inlineGroup !== undefined)
  assert.equal(new Set(line1.map(x => x.inlineGroup)).size, 1)
  assert.deepEqual(line1.map(x => x.kind), ['', 'task', '', 'inbox', ''])

  // Line 2: standalone chip has no inlineGroup
  assert.equal(lines[5].id, 'b2')
  assert.equal(lines[5].inlineGroup, undefined)

  // Line 3: list item mixed with chip shares a distinct inlineGroup
  const line3 = lines.slice(6, 9)
  assert.equal(line3[0].marker, '•')
  assert.ok(line3[0].inlineGroup !== undefined && line3[0].inlineGroup !== line1[0].inlineGroup)
  assert.equal(new Set(line3.map(x => x.inlineGroup)).size, 1)

  // Line 4: quote mixed with chip marks inQuote + shares inlineGroup
  const line4 = lines.slice(9, 12)
  assert.equal(new Set(line4.map(x => x.inlineGroup)).size, 1)
  assert.ok(line4.every(x => x.inQuote === true))

  // Line 5: image splits the line; text before image is standalone, text+chip after image form an inlineGroup
  const imgIdx = lines.findIndex(x => x.kind === 'image')
  assert.ok(imgIdx > 12)
  assert.equal(lines[imgIdx - 1].inlineGroup, undefined)
  assert.equal(lines[imgIdx].inlineGroup, undefined)
  assert.ok(lines[imgIdx + 1].inlineGroup !== undefined)
  assert.equal(lines[imgIdx + 1].inlineGroup, lines[imgIdx + 2].inlineGroup)
})

test('extractTableCellBlocks preserves structured images, code blocks and formatted text inside article tables', () => {
  const uploadId = 'bdad7241-1345-4e08-82aa-f0ae97df9600'
  const signed = 'https://cdn.example/signed-thumb.png'
  const assets = [{ attachmentId: uploadId, url: signed }]
  const cellNodes = [
    { type: 'paragraph', content: [{ type: 'text', text: '图示：', marks: [{ type: 'bold' }] }] },
    { type: 'image', attrs: { src: '/api/v1/uploads/' + uploadId, alt: '架构图', width: 800, height: 400 } },
    { type: 'codeBlock', content: [{ type: 'text', text: 'const x = 1' }, { type: 'hardBreak' }, { type: 'text', text: 'return x' }] },
    { type: 'bulletList', content: [{ type: 'listItem', content: [{ type: 'paragraph', content: [{ type: 'text', text: '要点一' }] }] }] }
  ]
  const fragments = extractTableCellBlocks(cellNodes, assets)
  assert.deepEqual(fragments.map(f => f.kind), ['text', 'image', 'codeBlock', 'text'])
  assert.equal(fragments[0].parts[0].text, '图示：')
  assert.equal(fragments[0].parts[0].bold, true)
  assert.equal(fragments[1].attachmentId, uploadId)
  assert.equal(fragments[1].url, signed)
  assert.equal(fragments[1].imageRatio, 2)
  assert.equal(fragments[1].label, '架构图')
  assert.equal(fragments[2].parts[0].text, 'const x = 1\nreturn x')
  assert.equal(fragments[3].parts.map(p => p.text).join(''), '• 要点一')

  // Unowned upload ref must not leak raw API URL
  const missing = extractTableCellBlocks([{ type: 'image', attrs: { src: '/api/v1/uploads/' + uploadId, alt: '缺失' } }], [])
  assert.equal(missing[0].url, '')
  assert.equal(missing[0].attachmentId, '')
})

test('reportSnippet strips markdown chrome and prefers the notes section for period cards', () => {
  const body = '# 周报\n\n## 洞察\n\n系统洞察\n\n## 复盘\n\n- 完成 **核心升级** 并关联 [[task:abc]]\n> 保持节奏\n'
  assert.equal(reportSnippet(body, 'weekly'), '完成 核心升级 并关联 [任务] 保持节奏')
  assert.equal(reportSnippet('# 日报\n\n## 记录\n\n' + '甲'.repeat(50), 'daily', 20).length, 20)
  assert.equal(reportSnippet('', 'daily'), '')
})

test('library native views wire TextReader, hover reading, UDMF drop, shared draft, Vision OCR and Ctrl+S', () => {
  const lib = file => readFileSync(new URL('../entry/src/main/ets/features/library/' + file, import.meta.url), 'utf8')

  const article = lib('Article.ets')
  assert.match(article, /from '\.\.\/\.\.\/core\/NativeBridge'/)
  assert.match(article, /from '\.\.\/\.\.\/core\/ReaderSpeech'/)
  assert.match(article, /@StorageProp\('vital\.hover'\)\s+private hover: HoverState = emptyHover\(\)/)
  assert.match(article, /readerSpeech\.speak\(/)
  assert.match(article, /readerSpeech\.stop\(\)/)
  assert.match(article, /readerSpeech\.isPlaying\(/)
  assert.match(article, /停止朗读/)
  assert.match(article, /听文章/)
  assert.match(article, /this\.hover\.active/)
  assert.match(article, /this\.hover\.topHeight/)
  assert.match(article, /this\.hover\.creaseHeight/)

  const inbox = lib('Inbox.ets')
  assert.match(inbox, /from '\.\.\/\.\.\/core\/NativeBridge'/)
  assert.match(inbox, /from '\.\.\/\.\.\/core\/DropHelper'/)
  assert.match(inbox, /from '\.\.\/\.\.\/core\/VisionOcr'/)
  assert.match(inbox, /\.allowDrop\(DROP_TYPES\)/)
  assert.match(inbox, /\.onDragEnter\(/)
  assert.match(inbox, /\.onDragLeave\(/)
  assert.match(inbox, /\.onDrop\(\(event: DragEvent\)/)
  assert.match(inbox, /extractDrop\(event\)/)
  assert.match(inbox, /松手收集到 Vital/)
  assert.match(inbox, /vToast\.success\('已接收拖入内容'\)/)
  assert.match(inbox, /@StorageProp\('vital\.sharedDraft'\)\s+@Watch\('consumeSharedDraft'\)/)
  assert.match(inbox, /AppStorage\.setOrCreate\('vital\.sharedDraft', ''\)/)
  assert.match(inbox, /visionOcr\.pickAndRecognize\(\)/)
  assert.match(inbox, /识图取字/)
  assert.match(inbox, /vToast\.success\('已识别图片文字'\)/)

  const editor = lib('ReportEditor.ets')
  assert.match(editor, /from '\.\.\/\.\.\/core\/VisionOcr'/)
  assert.match(editor, /\.keyboardShortcut\('s', \[ModifierKey\.CTRL\],/)
  assert.match(editor, /visionOcr\.pickAndRecognize\(\)/)
  assert.match(editor, /识图插入/)
  assert.match(editor, /this\.replaceSelection\(/)
  assert.match(editor, /vToast\.success\('已插入识别文字'\)/)
})
