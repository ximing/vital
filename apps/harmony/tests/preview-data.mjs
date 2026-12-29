// Isolated ArkUI fixtures for the DevEco preview command. Never bundled in entry/.
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import assert from 'node:assert/strict'

// DevEco Previewer does not apply the virtual user's system font preference.
// Scale only the named text sizes and fp line heights in the temporary copy.
// Keep the real viewport, vp geometry and touch targets unchanged.
function stressText(base, scale) {
  assert.ok(scale === 1.15 || scale === 1.3, 'Use VITAL_TEXT_SCALE=1.15 or 1.3')
  const font = value => String(Math.round(Number(value) * scale * 100) / 100)
  const path = join(base, 'design/Tokens.ts')
  const tokens = readFileSync(path, 'utf8')
  const scaled = tokens.replace(/export class VType \{[^}]+\}/, group =>
    group.replace(/(number = )(\d+(?:\.\d+)?)/g, (_, prefix, size) => prefix + font(size)))
  assert.notEqual(scaled, tokens, 'Missing VType token declarations')
  writeFileSync(path, scaled)
  for (const name of readdirSync(base, { recursive: true })) {
    if (!name.endsWith('.ets')) continue
    const file = join(base, name)
    const original = readFileSync(file, 'utf8')
    const changed = original.replace(/'(\d+(?:\.\d+)?)fp'/g, (_, size) => "'" + font(size) + "fp'")
    if (changed !== original) writeFileSync(file, changed)
  }
}

// Exercise both account support covers without clicking a mail or copy action.
function supportFlow(base) {
  const file = join(base, 'features/Privacy.ets')
  const source = readFileSync(file, 'utf8')
    .replace("tap: () => { this.showing = false } })", "tap: () => { this.showing = false } }).id('preview-close')")
    .replace('Color.Transparent).accessibilityText(label).onClick(() => this.open(label))',
      "Color.Transparent).id('preview-link-' + label).accessibilityText(label).onClick(() => this.open(label))")
    .replace('export struct PrivacyLinks {', `export struct PrivacyLinks {
  aboutToAppear(): void {
    setTimeout(() => { sendEventByKey('preview-link-联系反馈', 10, '') }, 1000)
    setTimeout(() => {
      if (this.showing && this.topic === FEEDBACK) console.info('VITAL_SAMPLE:feedback')
    }, 1950)
    setTimeout(() => { sendEventByKey('preview-close', 10, '') }, 2950)
    setTimeout(() => { if (!this.showing) console.info('VITAL_SAMPLE:back') }, 3800)
    setTimeout(() => { sendEventByKey('preview-link-注销账号', 10, '') }, 4800)
    setTimeout(() => {
      if (this.showing && this.topic === DELETION) console.info('VITAL_SAMPLE:deletion')
    }, 5700)
    setTimeout(() => { sendEventByKey('preview-close', 10, '') }, 6700)
    setTimeout(() => { if (!this.showing) console.info('VITAL_SAMPLE:closed') }, 7650)
  }`)
  assert.ok(source.includes(".id('preview-link-'") && source.includes(".id('preview-close')") &&
    source.includes('VITAL_SAMPLE:deletion'))
  writeFileSync(file, source)
}

// Exercise the real full-screen cover in Previewer. The temporary Scroller
// also verifies the view goes beyond each edge and returns to that edge.
function policyFlow(base) {
  const privacy = join(base, 'features/Privacy.ets')
  const content = readFileSync(privacy, 'utf8')
    .replace("tap: () => { this.showing = false } })", "tap: () => { this.showing = false } }).id('preview-policy-close')")
    .replace(".accessibilityText('查看完整隐私政策')", ".id('preview-policy-open').accessibilityText('查看完整隐私政策')")
    .replace('export struct PrivacyLinks {', `export struct PrivacyLinks {
  aboutToAppear(): void {
    setTimeout(() => { if (!this.showing && this.placement === 'gate') console.info('VITAL_SAMPLE:gate') }, 600)
    setTimeout(() => { sendEventByKey('preview-policy-open', 10, '') }, 1850)
    setTimeout(() => { if (!this.showing) console.info('VITAL_SAMPLE:closed') }, 9000)
  }`)
    .replace('        Scroll() {', '        Scroll(this.probe) {')
    .replace('.edgeEffect(VScroll.edge, VScroll.page)', `.edgeEffect(VScroll.edge, VScroll.page)
          .onDidScroll(() => {
            const y = this.probe.currentOffset().yOffset
            this.low = Math.min(this.low, y)
            this.high = Math.max(this.high, y)
          })`)
    .replace('  private open(topic: string): void {', `  private open(topic: string): void {
    this.sampleReader()`)
    .replace('  private folded(): boolean {', `
  private probe: Scroller = new Scroller()
  private low: number = 0
  private high: number = 0
  private bottom: number = 0
  private overshoot(y: number): void {
    this.probe.scrollTo({ xOffset: 0, yOffset: y, animation: { duration: 350, canOverScroll: true } })
  }
  private sampleReader(): void {
    setTimeout(() => { if (this.topic === POLICY) console.info('VITAL_SAMPLE:policy') }, 800)
    setTimeout(() => this.overshoot(-100), 1500)
    setTimeout(() => {
      const y = this.probe.currentOffset().yOffset
      console.info('VITAL_EDGE top ' + this.low + ' -> ' + y)
      if (this.low < -1 && Math.abs(y) < 1) console.info('VITAL_EDGE:top')
      this.probe.scrollTo({ xOffset: 0, yOffset: 100000, animation: false })
    }, 3200)
    setTimeout(() => {
      this.bottom = this.probe.currentOffset().yOffset
      if (this.bottom > 1 && this.probe.isAtEnd()) console.info('VITAL_SAMPLE:end')
    }, 3740)
    setTimeout(() => this.overshoot(this.bottom + 100), 4550)
    setTimeout(() => {
      const y = this.probe.currentOffset().yOffset
      console.info('VITAL_EDGE bottom ' + this.high + ' -> ' + y + ' expected ' + this.bottom)
      if (this.high > this.bottom + 1 && Math.abs(y - this.bottom) < 1) console.info('VITAL_EDGE:bottom')
      sendEventByKey('preview-policy-close', 10, '')
    }, 6120)
  }
  private folded(): boolean {`)
  for (const marker of ['preview-policy-open', 'preview-policy-close', 'Scroll(this.probe)', 'this.high =', 'VITAL_SAMPLE:closed', 'VITAL_EDGE:bottom']) {
    assert.ok(content.includes(marker), marker)
  }
  writeFileSync(privacy, content)
}

export function seed(root, screen, textScale = 1) {
  const base = join(root, 'entry/src/main/ets')
  const routes = {
    support: ['today'], policy: ['today'], policyFold: ['today'], navigation: ['today'], quickFold: ['inbox'], autosave: ['todos', 'task'], conflict: ['todos', 'task'],
    taskDetail: ['todos'], todayDetail: ['today'], todayThreads: ['today'],
    fold: ['todos', 'task'], resize: ['todos', 'task'], quick: ['inbox'], weekly: ['reports'], reports: ['reports'], notes: ['todos', 'task'],
    energy: ['me', 'energy'], threads: ['me', 'threads'], memory: ['me', 'memory'], today: ['today'], todos: ['todos'], schedule: ['schedule'], me: ['me'], inbox: ['inbox'],
    article: ['inbox', 'article'], task: ['todos', 'task'], report: ['reports', 'report'],
    login: ['today'], privacy: ['today'], signup: ['today'], welcome: ['today'], markdown: ['reports', 'report'], settings: ['me', 'settings'], account: ['me', 'account'], habits: ['me', 'habits']
  }
  assert.ok(Object.hasOwn(routes, screen))
  const zone = 'Asia/Shanghai'
  const day = new Date(Date.now() + 8 * 3600000).toISOString().slice(0, 10)
  const titles = ['确认周末的徒步路线', '整理项目复盘，发出下一版草稿', '取回冲洗好的胶卷', '读完《小径分岔的花园》', '预约下周场地']
  const tasks = titles.map((title, i) => ({
    title, id: 'sample-' + i, listId: 'sample-list', priority: [1, 0, 2, 3, 2][i], status: i === 1 ? 'doing' : 'todo',
    notes: i === 0 ? '查好**天气与末班车**时间。走山脊线，沿途有两处补水点。' : '',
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
  if (screen === 'markdown') {
    report.embeds = { tasks: { abc: { title: '核对末班车', status: 'todo' } } }
    report.bodyMd = [
      '## 记录', '周末徒步，**两处补水点**已经标在地图上。', '',
      '| 路段 | 时间 | 距离 |', '| --- | ---: | ---: |', '| 溪谷 | 09:30 | 3 km |', '| 山脊 | 11:00 | 5 km |', '| [[task:abc]] | 15:30 | — |',
      '', '### 出发前', '- [x] 下载离线地图', '- [ ] 核对返程时间', '  - 确认末班车站点', '',
      '> 天黑前回到镇上。'
    ].join('\n')
  }
  const heatmap = Array.from({ length: 21 }, (_, i) => ({
    date: new Date(Date.parse(day) - (20 - i) * 86400000).toISOString().slice(0, 10), completed: i % 5, wrote: i % 3 !== 0
  }))
  const responses = {
    '/today': { tasks, outcomes: [], now: { continuousMinutes: 45, quiet: false }, pulse: { inboxPending: 4, reportStreak: 7 } },
    '/lists': { items: [{ kind: 'inbox', name: '收集箱', id: 'sample-list' }] },
    '/tasks/calendar': { instances: tasks.map(t => ({ taskId: t.id, occurrenceAt: t.dueAt, title: t.title,
      isAllDay: false, endsAt: null })) },
    '/tasks': { items: tasks }, '/tasks/sample-0': tasks[0], '/tasks/counts': { counts: { 'smart:today': 5 } },
    '/inbox': { items: articles }, '/inbox/sample-0': articles[0],
    '/reports/sample-0': report, '/reports/overview': {
      type: 'daily', period: { start: day, end: day, label: day }, heatmap, heatmapGrain: 'day',
      totals: { completed: 3, carried: 1, captured: 4 }, streaks: { completedDays: 5, wroteDays: 7 }
    },
    '/habits': { items: [{ id: 'water', name: '喝水', kind: 'count', active: true, targetCount: 8, todayDone: 4 }] }
  }
  if (screen === 'todayThreads') {
    responses['/today'].outcomes = [
      { id: 'hike', name: '周末徒步', ruleSignal: 'alert', openTaskCount: 3, materialCount: 2, agentState: 'pending' },
      { id: 'book', name: '街角书店的田野笔记与摄影集', ruleSignal: 'up', openTaskCount: 2, materialCount: 8,
        agentHeadline: '已整理上周的访谈记录，三家书店的照片还需要筛选和补充说明。', ruleNextStep: '选出第一组照片' },
      { id: 'film', name: '胶卷冲洗', ruleSignal: 'flat', openTaskCount: 1, materialCount: 0, agentState: 'failed' }
    ]
    const list = join(base, 'features/Tasks.ets')
    const view = readFileSync(list, 'utf8')
      .replace('export struct Tasks {', 'export struct Tasks {\n  private probe: Scroller = new Scroller()')
      .replace('List() {', 'List({ scroller: this.probe }) {')
      .replace('this.loaded = true', `this.loaded = true
      setTimeout((): void => { this.probe.scrollTo({ xOffset: 0, yOffset: 100000, animation: false }) }, 800)`)
    writeFileSync(list, view)
    const cards = join(base, 'features/tasks/TodayCards.ets')
    const measure = readFileSync(cards, 'utf8').replace('.width(this.cardWidth)', `.width(this.cardWidth)
      .onAreaChange((_: Area, area: Area) => { console.info('VITAL_CARD:' + str(this.thread, 'id') + ':' + area.height) })`)
    assert.ok(measure.includes('VITAL_CARD:'))
    writeFileSync(cards, measure)
  }
  if (screen === 'weekly') responses['/reports/overview'].type = 'weekly'
  if (screen === 'habits') {
    responses['/habits'].items.push({ id: 'walk', name: '午后散步', kind: 'count', active: true, targetCount: 1, todayDone: 1 })
    responses['/habits/checkins'] = { items: [
      { habitId: 'water', days: heatmap.map(d => ({ date: d.date, done: d.completed * 2 })) },
      { habitId: 'walk', days: heatmap.map(d => ({ date: d.date, done: Number(d.wrote) })) }
    ] }
  }
  const profile = { id: 'sample', displayName: '山野', email: 'sample@example.test', timezone: zone, onboarding: { dismissed: true } }
  const openQuick = screen === 'quick' || screen === 'quickFold'
  if (openQuick) {
    profile.llm = { routing: { default: { providerId: 'test', model: 'local' } },
      providers: [{ id: 'test', models: ['local'], apiKeySet: true }] }
  }
  const index = join(base, 'pages/Index.ets')
  const api = join(base, 'core/Api.ets')
  const stack = routes[screen].map((route, i) => "new Page('" + route + "', '" + (['task', 'report', 'article', 'thread'].includes(route) ? 'sample-0' : '') + "', " + (i + 1) + ")")
  if (screen === 'weekly') stack[0] = "new Page('reports', 'weekly', 1)"
  let page = readFileSync(index, 'utf8').replace(/    device\.init[\s\S]*?    this\.restore\(\)/,
    '    api.user = JSON.parse(' + JSON.stringify(JSON.stringify(profile)) + ') as Record<string, Object>\n' +
    "    this.state = 'ready'\n    this.seq = 2\n    this.display([" + stack.join(', ') + '])')
  assert.ok(page.includes('api.user = JSON.parse('))
  page = page.replace('if (context && this.foreground && !this.quickOpen) checkUpdates(context as common.UIAbilityContext, false)', '')
  if (openQuick) {
    page = page.replace('    this.seq = 2', `    this.seq = 2
    setTimeout(() => { this.quickText = '明早九点去取胶卷'; this.quick() }, 700)`)
    assert.ok(page.includes("this.quickText = '明早九点去取胶卷'; this.quick()"))
  }
  if (screen === 'support') {
    page = page.replace("this.state = 'ready'", "this.state = 'login'")
    supportFlow(base)
  }
  if (screen === 'policy' || screen === 'policyFold') {
    page = page.replace("this.state = 'ready'", "this.state = 'privacy'")
    policyFlow(base)
  }
  if (['welcome', 'login', 'privacy', 'signup'].includes(screen)) {
    page = page.replace("this.state = 'ready'", "this.state = '" + (screen === 'signup' ? 'login' : screen) + "'")
    if (screen === 'signup') {
      const file = join(base, 'features/Login.ets')
      const source = readFileSync(file, 'utf8').replace('signup: boolean = false', 'signup: boolean = true')
      assert.ok(source.includes('signup: boolean = true'))
      writeFileSync(file, source)
    }
  }
  if (screen === 'markdown') {
    const reportFile = join(base, 'features/library/ReportEditor.ets')
    const preview = readFileSync(reportFile, 'utf8').replace('private mode: number = 0', 'private mode: number = 2')
    assert.ok(preview.includes('private mode: number = 2'))
    writeFileSync(reportFile, preview)
  }
  if (['fold', 'quickFold', 'policyFold'].includes(screen)) {
    page = page.replace('    this.seq = 2', `    this.seq = 2
    AppStorage.setOrCreate('vital.crease', new FoldGap(354, 12, 720))`)
    assert.ok(page.includes("AppStorage.setOrCreate('vital.crease', new FoldGap(354, 12, 720))"))
  }
  if (screen === 'notes') {
    const notes = join(base, 'features/tasks/Notes.ets')
    const edit = readFileSync(notes, 'utf8').replace('  aboutToDisappear(): void {',
      '  aboutToAppear(): void { this.editing = true }\n  aboutToDisappear(): void {')
    assert.ok(edit.includes('aboutToAppear(): void { this.editing = true }'))
    writeFileSync(notes, edit)
  }
  if (screen === 'taskDetail' || screen === 'todayDetail') {
    // Start with a mounted list. A pre-seeded editor misses stale pane widths
    // after a push, and a loaded task alone can still be outside the window.
    const controls = join(base, 'features/tasks/Controls.ets')
    const rows = readFileSync(controls, 'utf8').replace('.constraintSize({ minHeight: 56 }).onClick(() => this.open',
      ".id('preview-task-' + str(this.task, 'id'))$&")
    assert.ok(rows.includes('preview-task-'))
    writeFileSync(controls, rows)
    const editor = join(base, 'features/tasks/Editor.ets')
    const edited = readFileSync(editor, 'utf8').replace("label: '返回', tap: () => this.back() })", `$&
        .id('preview-task-back')
        .onVisibleAreaChange([0, 1], (visible: boolean, ratio: number) => {
          if (visible && ratio > 0.99 && this.entityId === 'sample-0' && this.form.title === ${JSON.stringify(tasks[0].title)}) {
            console.info('VITAL_SAMPLE:detail')
          }
        })`)
    assert.ok(edited.includes('VITAL_SAMPLE:detail'))
    writeFileSync(editor, edited)
    page = page.replace('    this.seq = 2', `    this.seq = 2
    setTimeout(() => { if (this.top().route === '${routes[screen][0]}') console.info('VITAL_SAMPLE:list') }, 1000)
    setTimeout(() => { sendEventByKey('preview-task-sample-0', 10, '') }, 2300)
    setTimeout(() => { sendEventByKey('preview-task-back', 10, '') }, 4300)
    setTimeout(() => { if (this.top().route === '${routes[screen][0]}') console.info('VITAL_SAMPLE:back') }, 5000)`)
  }
  if (screen === 'navigation') {
    // Drive the same tabs, toolbar and sheet as a user. Only the isolated
    // copy injects simulated text and action/segment IDs. No save is performed.
    const controls = join(base, 'design/Controls.ets')
    const labels = readFileSync(controls, 'utf8').replace('.accessibilityText(this.label)',
      ".id('preview-action-' + this.label).accessibilityText(this.label)")
      .replace('.accessibilityText(label)', ".id('preview-segment-' + label).accessibilityText(label)")
    assert.ok(labels.includes('preview-action-') && labels.includes('preview-segment-'))
    writeFileSync(controls, labels)
    page = page.replace('    this.seq = 2', `    this.seq = 2
    setTimeout(() => { if (this.stack[0].route === 'today') console.info('VITAL_SAMPLE:today') }, 1000)
    setTimeout(() => { sendEventByKey('tab-inbox', 10, '') }, 2600)
    setTimeout(() => { if (this.stack[0].route === 'inbox') console.info('VITAL_SAMPLE:inbox') }, 3500)
    setTimeout(() => { sendEventByKey('quick-add', 10, '') }, 5100)
    setTimeout(() => { if (this.quickOpen) this.quickText = '周日去取胶卷' }, 5750)
    setTimeout(() => {
      if (this.quickOpen && this.quickText === '周日去取胶卷') console.info('VITAL_SAMPLE:quick')
    }, 6400)
    setTimeout(() => { sendEventByKey('preview-action-详细编辑', 10, '') }, 7800)`)
    assert.ok(page.includes('preview-action-详细编辑'))
    const editor = join(base, 'features/tasks/Editor.ets')
    const edited = readFileSync(editor, 'utf8').replace('      this.ready = true', `      this.ready = true
      if (!this.entityId && this.form.title === '周日去取胶卷') {
        setTimeout(() => {
          if (!this.closed && this.form.status === 'todo' && this.form.priority === 3) console.info('VITAL_SAMPLE:edit')
        }, 700)
        setTimeout(() => { sendEventByKey('preview-segment-进行中', 10, '') }, 2100)
        setTimeout(() => { sendEventByKey('preview-segment-紧急', 10, '') }, 2600)
        setTimeout(() => {
          if (!this.closed && this.form.title === '周日去取胶卷' && this.form.status === 'doing' &&
            this.form.priority === 0) console.info('VITAL_SAMPLE:selection')
        }, 3100)
      }`)
    assert.ok(edited.includes('VITAL_SAMPLE:selection'))
    writeFileSync(editor, edited)
  }
  if (screen === 'resize') {
    // Change the actual width of the workspace in one live ArkUI session. A new editor
    // would read the original title, since the fixture only edits the first instance.
    page = page.replace('struct Index {', 'struct Index {\n  @State private previewWidth: number = 360')
      .replace("}.width('100%').height('100%').backgroundColor($r('app.color.canvas'))\n      .expandSafeArea",
        "}.width(this.previewWidth).height('100%').backgroundColor($r('app.color.canvas'))\n      .expandSafeArea")
      .replace("    this.seq = 2", `    this.seq = 2
    setTimeout(() => { this.previewWidth = 840 }, 2900)
    setTimeout(() => { this.previewWidth = 600 }, 5400)
    setTimeout(() => { this.previewWidth = 360 }, 7900)`)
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
  const writeTest = screen === 'autosave' || screen === 'conflict'
  if (writeTest) {
    // Edit while the first request is still outstanding. Only the real editor can
    // drain the queue and send the second version. Keep the response visible.
    const editor = join(base, 'features/tasks/Editor.ets')
    const edit = readFileSync(editor, 'utf8').replace('      this.ready = true', `      this.ready = true
      setTimeout(() => { this.form.title = '改走山脊' }, 180)
      setTimeout(() => { this.form.title = '改走山脊，带手杖' }, 1050)`)
      .replace("this.savedOnce ? '已自动保存'", "this.savedOnce ? '已保存 ' + str(this.task, 'title') + ' ' + str(this.task, 'updatedAt')")
    assert.ok(edit.includes('改走山脊，带手杖') && edit.includes("'已保存 ' + str(this.task"))
    writeFileSync(editor, edit)
  }
  let mocked = readFileSync(api, 'utf8').replace('class VitalApi extends Session {',
    'class VitalApi extends Session {\n  async request(method: string, path: string, body?: Obj): Promise<Obj> {\n' +
    '    const fixtures = JSON.parse(' + JSON.stringify(JSON.stringify(responses)) + ') as Record<string, Obj>\n' +
    "    return fixtures[path.split('?')[0]] || {}\n  }")
  assert.ok(mocked.includes('const fixtures = JSON.parse('))
  if (writeTest) {
    mocked = mocked.replace('class VitalApi extends Session {', `class VitalApi extends Session {
  private saved: string = ''
  private simulateConflict: boolean = ${screen === 'conflict'}`)
      .replace('    return fixtures[', `    if (method === 'PATCH' && body && path === '/tasks/sample-0') {
      const expected = this.saved || fixtures[path].updatedAt
      if (body.expectedUpdatedAt !== expected) throw new Error('版本未更新')
      await new Promise<void>((resolve) => setTimeout(() => resolve(), 450))
      if (this.simulateConflict && this.saved) throw new ApiError(409, 'TASK_VERSION_CONFLICT', '另一台设备已修改')
      this.saved = this.saved ? 'v3' : 'v2'
      fixtures[path].title = body.title
      fixtures[path].updatedAt = this.saved
    }
    return fixtures[`)
    assert.ok(mocked.includes('body.expectedUpdatedAt'))
  }
  writeFileSync(api, mocked)
  if (textScale !== 1) stressText(base, textScale)
}
