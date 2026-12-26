import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import {
  dailyOrigin, generatedDailyNotes, notesOf, reportClipboard, reportNotice, reportPreviewParts, weeklyExcerpt
} from '../entry/src/main/ets/features/library/Model.ts'

const section = '已确认两处沿途补水点，也查过最后一班车的时间。'
const original = section + '\n\n明天和同伴确认集合地点。'
const action = { targetType: 'report', targetId: 'report-1', actionType: 'report.generate', payload: { notes: original } }
const lib = file => readFileSync(new URL('../entry/src/main/ets/features/library/' + file, import.meta.url), 'utf8')

test('daily provenance requires a report.generate note on the exact report', () => {
  const actions = [
    { ...action, targetType: 'task' }, { ...action, targetId: 'report-2' },
    { ...action, actionType: 'task.draft' }, { ...action, payload: null }, { ...action, payload: [] },
    { ...action, payload: { notes: 1 } }, { ...action, payload: { notes: '' } }, {}
  ]
  assert.deepEqual(generatedDailyNotes(actions, 'report-1'), [])
  assert.deepEqual(generatedDailyNotes([action], ''), [])
  assert.deepEqual(generatedDailyNotes([...actions, action, action], 'report-1'), [original])
  assert.equal(dailyOrigin(original, []), '')
  assert.equal(dailyOrigin('我的手写内容', [original]), '')
  assert.equal(dailyOrigin('', [original]), '')
  assert.equal(dailyOrigin(original.replaceAll('\n', '\r\n'), [original]), 'generated')
})

test('generated material retained alongside handwritten paragraphs gets a scoped disclosure', () => {
  assert.equal(dailyOrigin(original + '\n\n手写补充', [original]), 'mixed')
  assert.equal(dailyOrigin('我的内容\n\n' + section, [original]), 'mixed')
  assert.equal(dailyOrigin('第二天的复盘。', [original]), '')
  assert.equal(dailyOrigin('完成了自己的事情', ['完成']), '')
  assert.match(reportNotice('generated'), /「记录」由 AI 生成，请核对/)
  assert.match(reportNotice('mixed'), /含 AI 生成内容/)
  assert.equal(reportNotice(''), '')
})

test('conflict clipboard labels only the relevant real Markdown section without modifying the report', () => {
  const body = ['~~~', '## 记录', '示例', '~~~', '## 记录', original, '', '## 明天', '自己写的计划'].join('\n')
  assert.equal(reportClipboard(body, ''), body)
  const copy = reportClipboard(body, 'generated')
  assert.equal(copy.startsWith('~~~\n## 记录\n示例\n~~~\n## 记录\n\n> 「记录」由 AI 生成'), true)
  assert.equal(copy.endsWith('## 明天\n自己写的计划'), true)
  assert.equal(reportClipboard(copy, 'generated'), copy)
  const parts = reportPreviewParts(body, 'generated')
  assert.deepEqual(parts.map(part => part.attributed), [false, true, false])
  assert.equal(parts[1].text.includes(original), true)
  assert.equal(parts.map(part => part.text).join('\n'), body)
  assert.deepEqual(reportPreviewParts(body, ''), [{ text: body, attributed: false }])
  assert.equal(notesOf(body, 'daily'), original)
  assert.equal(reportClipboard('## 记录\n\n## 其他', 'generated'), '## 记录\n\n## 其他')
})

test('weekly insights may be rule-based and do not identify goals or handwritten reflections as AI', () => {
  const body = '## 洞察\n周五记录较多。\n\n## 按目标\n完成 2 件\n\n## 复盘\n自己的复盘'
  const copy = reportClipboard(body, 'weekly')
  assert.match(weeklyExcerpt(copy, '洞察'), /可能包含 AI 生成内容/)
  assert.equal(weeklyExcerpt(copy, '按目标'), '完成 2 件')
  assert.equal(notesOf(copy, 'weekly'), '自己的复盘')
  assert.equal(reportClipboard('## 按目标\n一件', 'weekly'), '## 按目标\n一件')
})

test('the native editor labels generation, provides attributed copy, and leaves article extracts unchanged', () => {
  const editor = lib('ReportEditor.ets')
  assert.match(editor, /label: 'AI 生成记录'/)
  assert.match(editor, /AiNotice\(\{ label: reportNotice\(this\.origin\)/)
  assert.match(editor, /targetType=report&targetId=/)
  assert.match(editor, /actionType=report\.generate/)
  assert.match(editor, /reportClipboard\(this\.body, this\.origin\)/)
  assert.match(editor, /copyEnabled: !part\.attributed/)
  assert.match(lib('Reader.ets'), /this\.copyEnabled \? CopyOptions\.LocalDevice : CopyOptions\.None/)
  for (const name of ['Article.ets', 'Inbox.ets', 'Review.ets', 'Reports.ets']) {
    assert.doesNotMatch(lib(name), /AiNotice|AI 生成/)
  }
})
