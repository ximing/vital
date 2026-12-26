import test from 'node:test'
import assert from 'node:assert/strict'
import {
  executionNotice, memoryGenerated, proposalBody, proposalNotice
} from '../entry/src/main/ets/features/personal/Models.ts'

test('only distilled memories and rhythm profiles have generated content', () => {
  for (const scope of [['all'], ['profile']]) {
    const item = { content: '上午适合写作', sourceCount: 12, scope }
    assert.equal(memoryGenerated({ ...item, manual: false }), true)
    for (const manual of [true, undefined, null, 'false', 0]) {
      assert.equal(memoryGenerated({ ...item, manual }), false)
    }
    assert.equal(memoryGenerated({ ...item, manual: false, content: ' ' }), false)
  }
})

test('proposal provenance follows the original suggestion even after feedback or target removal', () => {
  const proposals = [
    ['task.draft', { draft: '开场白' }], ['task.decompose', { subtasks: [{ title: '收集例子' }] }],
    ['report.generate', { notes: '本周回顾' }], ['outcome.suggestion', { suggestion: '建议先确认提纲' }],
    ['outcome.headline', { headline: '整理进展' }], ['outcome.create', { name: '分享会' }],
    ['habit.create', { name: '散步' }], ['habit.nudge', { hint: '散步五分钟' }]
  ]
  for (const [actionType, payload] of proposals) {
    assert.match(proposalNotice({ actionType, payload, feedback: 'pending' }), /AI 生成/)
    assert.match(proposalNotice({ actionType, payload, feedback: 'edited', feedbackPayload: { draft: '用户修订版' } }), /AI 生成/)
    assert.equal(proposalNotice({ actionType, targetName: '用户写的标题' }), '')
  }
  assert.match(proposalNotice({ actionType: 'outcome.suggestion', payloadSummary: '只有摘要' }), /AI 生成/)
  assert.equal(proposalNotice({ actionType: 'task.followup', payloadSummary: '已追问，7 天内不再问' }), '')
  assert.equal(proposalNotice({ actionType: 'unrecognized', payload: { content: '来源未记录' } }), '')
})

test('habit adjustments label a suggested association, never the existing habit name alone', () => {
  const actionType = 'habit.adjust'
  const payload = { name: '晨读', outcomeName: '准备分享会' }
  assert.equal(proposalNotice({ actionType, payload: { name: payload.name }, payloadSummary: '晨读' }), '')
  assert.equal(proposalBody({ actionType, payload }), '关联到「准备分享会」')
  const item = { actionType, payload, payloadSummary: '把「晨读」挂到「准备分享会」' }
  assert.equal(proposalBody(item), item.payloadSummary)
  assert.match(proposalNotice(item), /AI 建议关联/)
})

test('successful errand text is shown in full and failures, reuse and fixed responses are excluded', () => {
  const actionType = 'errand.summarize'
  const item = { actionType, payloadSummary: '一段', payload: { ok: true, summary: '一段\n二段' } }
  assert.equal(proposalBody(item), '一段\n二段')
  assert.match(proposalNotice(item), /AI 生成/)
  assert.match(proposalNotice({ actionType: 'errand.organize', payload: { ok: true, note: '参考以下分类' } }), /AI 生成/)
  for (const payload of [{ ok: false }, { ok: true, reused: true }, {}]) {
    assert.equal(proposalNotice({ ...item, payload }), '')
  }
  assert.equal(proposalNotice({ actionType: 'errand.organize', payload: { ok: true, note: '已按条目归档或打上标签。' } }), '')
  assert.equal(proposalNotice({ actionType: 'errand.propose', payloadSummary: '无法处理' }), '')
})

test('execution summaries distinguish AI processing from status messages and skipped requests', () => {
  const parsed = { status: 'succeeded', capability: 'task.parse', resultSummary: '复习笔记' }
  assert.match(executionNotice(parsed), /AI 辅助解析/)
  assert.match(executionNotice({ ...parsed, capability: 'outcome.refresh' }), /AI 辅助整理/)
  for (const status of ['skipped', 'failed', 'running', undefined]) {
    assert.equal(executionNotice({ ...parsed, status }), '')
  }
  assert.equal(executionNotice({ ...parsed, resultSummary: '', reason: '未配置模型' }), '')
  assert.equal(executionNotice({ ...parsed, capability: 'agent.chat', resultSummary: '已回复' }), '')
  assert.equal(executionNotice({ ...parsed, capability: 'task.draft', resultSummary: '新增 1 项提案' }), '')
})
