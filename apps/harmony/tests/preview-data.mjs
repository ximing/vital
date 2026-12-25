// Isolated ArkUI fixtures for the DevEco preview command. Never bundled in entry/.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import assert from 'node:assert/strict'

export function seed(root, screen) {
  const base = join(root, 'entry/src/main/ets')
  const routes = {
    resize: ['todos', 'task'], today: ['today'], todos: ['todos'], schedule: ['schedule'], me: ['me'], inbox: ['inbox'],
    article: ['inbox', 'article'], task: ['todos', 'task'], report: ['reports', 'report'],
    settings: ['me', 'settings'], account: ['me', 'account'], habits: ['me', 'habits']
  }
  assert.ok(Object.hasOwn(routes, screen))
  const zone = 'Asia/Shanghai'
  const day = new Date(Date.now() + 8 * 3600000).toISOString().slice(0, 10)
  const titles = ['确认周末的徒步路线', '整理项目复盘，发出下一版草稿', '取回冲洗好的胶卷', '读完《小径分岔的花园》', '预约下周场地']
  const tasks = titles.map((title, i) => ({
    title, id: 'sample-' + i, listId: 'sample-list', priority: [1, 0, 2, 3, 2][i], status: i === 1 ? 'doing' : 'todo',
    notes: i === 0 ? '查好天气与末班车时间。走山脊线，沿途有两处补水点。' : '',
    dueAt: day + 'T' + ['09:30', '11:00', '15:30', '18:00', '20:00'][i] + ':00+08:00',
    timezone: zone, updatedAt: new Date(Date.now() - i * 3600000).toISOString(), tagIds: [], isAllDay: false
  }))
  const articles = [
    ['在山间，把一天过慢一点', '清晨六点，出城的第一班车刚驶离车站。我们收好地图，把手机放回背包。'],
    ['关于街角书店的田野笔记', '一座城市的阅读习惯常常藏在街道里。'],
    ['设计中的留白', '让每一行字都有呼吸的空间。'],
    ['冬天的夜空', '如何在城市边缘找到猎户座。']
  ].map(([title, excerpt], i) => ({
    title, excerpt, id: 'sample-' + i, siteName: '行走手记', createdAt: tasks[i].updatedAt, updatedAt: tasks[i].updatedAt,
    status: 'unread', readAt: i === 0 ? tasks[i].updatedAt : null, source: 'manual', assets: [],
    contentJson: { type: 'doc', content: [excerpt,
      '穿过小镇，沿溪一直往北。木桥上还有昨夜的雨，远处只有石阶和薄雾。路过第三座桥时，太阳终于照到了山谷。',
      '走得慢一点，才会发现路边石头上的苔藓、松树皮的纹理，还有从溪水下面冒出的一串气泡。',
      '午后回程，车上没有人说话。翻开今天的笔记，第一行写的是下次还来。'
    ].map(text => ({ type: 'paragraph', content: [{ type: 'text', text }] })) }
  }))
  const report = { id: 'sample-0', revision: 1, title: '今天的复盘', type: 'daily', periodStart: day,
    bodyMd: '## 记录\n\n完成了路线规划，周末可以出发了。\n\n## 明天\n\n和同行的朋友确认出发时间。' }
  const heatmap = Array.from({ length: 21 }, (_, i) => ({
    date: new Date(Date.parse(day) - (20 - i) * 86400000).toISOString().slice(0, 10), completed: i % 5, wrote: i % 3 !== 0
  }))
  const responses = {
    '/today': { tasks, outcomes: [], now: { continuousMinutes: 45, quiet: false }, pulse: { inboxPending: 4, reportStreak: 7 } },
    '/lists': { items: [{ kind: 'inbox', name: '收集箱', id: 'sample-list' }] },
    '/tasks': { items: tasks }, '/tasks/sample-0': tasks[0], '/tasks/counts': { counts: { 'smart:today': 5 } },
    '/inbox': { items: articles }, '/inbox/sample-0': articles[0],
    '/reports/sample-0': report, '/reports/overview': {
      type: 'daily', period: { start: day, end: day, label: day }, heatmap, heatmapGrain: 'day',
      totals: { completed: 3, carried: 1, captured: 4 }, streaks: { completedDays: 5, wroteDays: 7 }
    },
    '/habits': { items: [{ id: 'water', name: '喝水', kind: 'count', active: true, targetCount: 8, todayDone: 4 }] }
  }
  const profile = { id: 'sample', displayName: '山野', email: 'sample@example.test', timezone: zone, onboarding: { dismissed: true } }
  const index = join(base, 'pages/Index.ets')
  const api = join(base, 'core/Api.ets')
  const stack = routes[screen].map((route, i) => "new Page('" + route + "', '" + (i ? 'sample-0' : '') + "', " + (i + 1) + ")")
  let page = readFileSync(index, 'utf8').replace(/    device\.init[\s\S]*?    this\.restore\(\)/,
    '    api.user = JSON.parse(' + JSON.stringify(JSON.stringify(profile)) + ') as Record<string, Object>\n' +
    "    this.state = 'ready'\n    this.seq = 2\n    this.display([" + stack.join(', ') + '])')
  assert.ok(page.includes('api.user = JSON.parse('))
  if (screen === 'resize') {
    // Change the actual width of the workspace in one live ArkUI session. A new editor
    // would read the original title, since the fixture only edits the first instance.
    page = page.replace('struct Index {', 'struct Index {\n  @State private previewWidth: number = 360')
      .replace("}.width('100%').height('100%').backgroundColor($r('app.color.canvas'))\n      .onAreaChange",
        "}.width(this.previewWidth).height('100%').backgroundColor($r('app.color.canvas'))\n      .onAreaChange")
      .replace("    this.seq = 2", `    this.seq = 2
    setTimeout(() => { this.previewWidth = 840 }, 2300)
    setTimeout(() => { this.previewWidth = 600 }, 4300)
    setTimeout(() => { this.previewWidth = 360 }, 6300)`)
    assert.ok(page.includes('width(this.previewWidth)'))
    const editor = join(base, 'features/tasks/Editor.ets')
    const instrumented = readFileSync(editor, 'utf8').replace('const REPEAT =', 'let seeded = false\nconst REPEAT =')
      .replace('      this.baseline = JSON.stringify(this.form)', `      this.baseline = JSON.stringify(this.form)
      if (!seeded) {
        this.form.title = '未保存 · 改走山脊线'
        seeded = true
      }`)
    assert.ok(instrumented.includes('seeded = true'))
    writeFileSync(editor, instrumented)
  }
  writeFileSync(index, page)
  const mocked = readFileSync(api, 'utf8').replace('class VitalApi extends Session {',
    'class VitalApi extends Session {\n  async request(method: string, path: string, body?: Obj): Promise<Obj> {\n' +
    '    const fixtures = JSON.parse(' + JSON.stringify(JSON.stringify(responses)) + ') as Record<string, Obj>\n' +
    "    return fixtures[path.split('?')[0]] || {}\n  }")
  assert.ok(mocked.includes('const fixtures = JSON.parse('))
  writeFileSync(api, mocked)
}
