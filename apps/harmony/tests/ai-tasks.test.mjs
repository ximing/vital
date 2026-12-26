import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { canParseTask, quickCreate } from '../entry/src/main/ets/features/tasks/Model.ts'
import { threadNotice, moduleRows } from '../entry/src/main/ets/features/tasks/Briefing.ts'
import { proposalNotice } from '../entry/src/main/ets/features/personal/Models.ts'

const source = path => readFileSync(new URL('../entry/src/main/ets/' + path + '.ets', import.meta.url), 'utf8')
const profile = {
  llm: {
    routing: { default: { providerId: 'test', model: 'model' } },
    providers: [{ id: 'test', models: ['model'], apiKeySet: true }]
  }
}

test('quick creation shows the notice only for the active natural-language route', () => {
  for (const [user, stamp, tags, expected] of [
    [profile, 'preset', [], true],
    [{}, 'preset', [], false],
    [profile, '2026-12-31T09:00', [], false],
    [profile, '', [], false],
    [profile, 'preset', ['work'], false]
  ]) {
    const parse = canParseTask(user, stamp, tags)
    assert.equal(parse, expected)
    const input = quickCreate('明天交报告', 'inbox', 'smart:today', 'Asia/Shanghai', '', stamp, true, tags, -1, parse)
    assert.equal('text' in input, expected)
    assert.equal('title' in input, !expected)
  }
  assert.equal(canParseTask(profile), true)
  const inline = source('features/Tasks')
  assert.match(inline, /return this\.parse && canParseTask\(api\.user, this\.quickStamp, this\.quickTags\)/)
  assert.match(inline, /placeholder: this\.willParse\(\) \? 'AI 生成任务' : '添加待办'/)
  assert.match(inline, /if \(this\.willParse\(\) && \(this\.extra \|\| this\.quick\.trim\(\)\.length > 0\)\) \{\s+AiNotice\(\{ label: 'AI 生成任务，请核对/)
  const quick = source('pages/Index')
  assert.match(quick, /if \(this\.useModel && canParseTask\(api\.user\)\) \{\s+AiNotice\(\{ label: 'AI 生成任务，请核对/)
  assert.match(quick, /const parse = this\.useModel && canParseTask\(api\.user\)/)
})

test('thread disclosure describes the generated portion and leaves rule text and user titles alone', () => {
  const manual = { createdBy: 'user', name: '买书', ruleSignal: 'alert', ruleNextStep: '确认时间', agentState: 'failed' }
  for (const agentHeadline of [undefined, null, '', '  ']) {
    assert.equal(threadNotice({ ...manual, agentHeadline }), '')
  }
  assert.match(threadNotice({ ...manual, agentHeadline: '核对书目' }), /^AI 生成摘要，请核对/)
  assert.match(threadNotice({ createdBy: 'agent' }), /^AI 生成线程，请核对/)
  assert.match(threadNotice({ createdBy: 'agent', agentHeadline: '核对书目' }), /线程与摘要/)
  assert.match(source('features/tasks/TodayCards'), /AiNotice\(\{ label: threadNotice\(this\.thread\)/)
})

test('Today marks model-written notes and pending proposals, excluding the default layout and reminders', () => {
  assert.ok(moduleRows([], [], true).flat().every(item => item.id !== 'note'))
  assert.equal(proposalNotice({ actionType: 'task.followup', payloadSummary: '已追问' }), '')
  for (const proposal of [
    { actionType: 'task.draft', payload: { draft: '确认时间' } },
    { actionType: 'task.decompose', payload: { subtasks: [{ title: '买书' }] } },
    { actionType: 'outcome.suggestion', payload: { suggestion: '核对书目' } }
  ]) assert.match(proposalNotice(proposal), /AI 生成.*核对/)
  const today = source('features/tasks/Today')
  assert.match(today, /if \(str\(module, 'id'\) === 'note'\) \{\s+AiNotice\(\{ label: 'AI 生成速览，请核对/)
  assert.match(today, /if \(proposalNotice\(proposal\)\) \{\s+AiNotice\(\{ label: proposalNotice\(proposal\)/)
})

test('task proposals display a visible review reminder before accepting each draft and split', () => {
  const sourceText = source('features/tasks/Editor')
  const card = sourceText.split('ForEach(this.visibleProposals()')[1].split("label: '采纳'")[0]
  assert.match(card, /AiNotice\(\{ label: str\(action, 'actionType'\) === 'task\.decompose'/)
  assert.match(card, /AI 生成计划，采纳前请核对/)
  assert.match(card, /AI 生成子任务，采纳前请核对/)
  assert.doesNotMatch(source('features/tasks/Notes'), /AiNotice/)
  const notice = source('features/AiNotice')
  assert.match(notice, /label: string = 'AI 生成，请核对内容'/)
  assert.match(notice, /Text\(this\.label\)/)
  assert.doesNotMatch(notice, /\.maxLines\(|\.textOverflow\(/)
})
