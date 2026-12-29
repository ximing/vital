import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { navigate, Page, FoldGap, PaneLayout, pushTarget, qrTicket, tabs, bottomTabs, quickTabs } from '../entry/src/main/ets/core/Workspace.ts'
import { guard } from '../entry/src/main/ets/core/Guard.ts'

const readEts = path => readFileSync(new URL('../entry/src/main/ets/' + path, import.meta.url), 'utf8')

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

test('core transport, sync, ability and shell keep resilience and scoped refresh contracts', () => {
  const apiSrc = readEts('core/Api.ets')
  assert.match(apiSrc, /rcp\.createSession\(\)/)
  assert.match(apiSrc, /let currentHolder: SessionHolder \| undefined/)
  assert.match(apiSrc, /async pickImage\(options\?: PickImageOptions\): Promise<Obj \| null>/)
  assert.match(apiSrc, /if \(!selected\.photoUris\.length\) return null/)
  assert.match(apiSrc, /from '@kit\.ImageKit'/)
  assert.match(apiSrc, /packToData\(pixelMap,\s*packOpts\)/)
  assert.match(apiSrc, /pixelMap\.release\(\)/)
  assert.match(apiSrc, /packer\.release\(\)/)
  assert.match(apiSrc, /source\.release\(\)/)

  const syncSrc = readEts('core/Sync.ets')
  assert.match(syncSrc, /retryDelay: number = 1000/)
  assert.match(syncSrc, /maxRetryDelay: number = 15000/)
  assert.match(syncSrc, /if \(type === 'ready' && !this\.ready\) \{[\s\S]+this\.retryDelay = 1000/)
  assert.match(syncSrc, /if \(!this\.since \|\| this\.owner !== currentOwner\)/)
  assert.doesNotMatch(syncSrc, /60000/)
  assert.match(syncSrc, /api\.onChange\('tasks'\)/)
  assert.match(syncSrc, /api\.onChange\('inbox'\)/)
  assert.match(syncSrc, /api\.onChange\('reports'\)/)
  assert.match(syncSrc, /e instanceof ApiError && \(e\.status === 0 \|\| e\.code === 'NETWORK_ERROR'\)/)
  assert.match(syncSrc, /badgeSeq/)
  assert.match(syncSrc, /lastBadge/)

  const abilitySrc = readEts('entryability/EntryAbility.ets')
  assert.match(abilitySrc, /if \(this\.main\) this\.unbindWindow\(\)/)

  const indexSrc = readEts('pages/Index.ets')
  assert.match(indexSrc, /taskRevision: number = 0/)
  assert.match(indexSrc, /inboxRevision: number = 0/)
  assert.match(indexSrc, /reportRevision: number = 0/)
  assert.match(indexSrc, /personalRevision: number = 0/)
  assert.match(indexSrc, /onPageHide\(\): void \{[\s\S]*clearTimeout\(this\.refreshTimer\)\s+this\.refreshTimer = -1/)
  assert.match(indexSrc, /if \(explicitLogout\) \{\s+this\.pending = ''\s+this\.widgetAction = ''\s+\}/)
})

test('core log, rcp cancel, upload progress, websocket heartbeat/jitter, foreground broadcast, tab restore and offline cache contracts hold', () => {
  const logSrc = readEts('core/Log.ets')
  assert.match(logSrc, /from '@kit\.PerformanceAnalysisKit'/)
  assert.match(logSrc, /DOMAIN: number = 0x2026/)
  assert.match(logSrc, /TAG: string = 'Vital'/)
  assert.match(logSrc, /hilog\.warn\(/)
  assert.match(logSrc, /hilog\.error\(/)
  assert.match(logSrc, /\[REDACTED\]/)

  const apiSrc = readEts('core/Api.ets')
  assert.match(apiSrc, /export const origin: string = 'https:\/\/vital\.aimo\.plus'/)
  assert.match(apiSrc, /export function apiOrigin\(\): string/)
  assert.match(apiSrc, /export function cancelPending\(tag\?: string\): number/)
  assert.match(apiSrc, /\.session\.cancel\(entry\.request\)/)
  assert.match(apiSrc, /async uploadWithProgress\(onProgress\?: \(pct: number\) => void\): Promise<Obj \| null>/)
  assert.match(apiSrc, /vLog\.warn\(/)

  const syncSrc = readEts('core/Sync.ets')
  assert.match(syncSrc, /export interface SyncDelta/)
  assert.match(syncSrc, /addStatusListener\(/)
  assert.match(syncSrc, /addDeltaListener\(/)
  assert.match(syncSrc, /jitteredDelay\(/)
  assert.match(syncSrc, /healthyMs: number = 120000/)
  assert.match(syncSrc, /fallbackMs: number = 15000/)
  assert.doesNotMatch(syncSrc, /JSON\.stringify\(\{ type: 'ping' \}\)/)
  assert.match(syncSrc, /vLog\.warn\(/)

  const deviceSrc = readEts('core/Device.ets')
  assert.match(deviceSrc, /lastTab\(\): string/)
  assert.match(deviceSrc, /saveLastTab\(route: string\): void/)
  assert.match(deviceSrc, /cacheUserProfile\(user: Obj\): void/)
  assert.match(deviceSrc, /readCachedUserProfile\(\): Obj \| null/)
  assert.match(deviceSrc, /clearCachedUserProfile\(\): void/)
  assert.match(deviceSrc, /vLog\.warn\(/)

  const abilitySrc = readEts('entryability/EntryAbility.ets')
  assert.match(abilitySrc, /AppStorage\.setOrCreate\('vital\.lastTab', device\.lastTab\(\)\)/)
  assert.match(abilitySrc, /vLog\.error\(/)

  const indexSrc = readEts('pages/Index.ets')
  assert.match(indexSrc, /AppStorage\.setOrCreate\('vital_foreground', true\)/)
  assert.match(indexSrc, /AppStorage\.setOrCreate\('vital_foreground', false\)/)
  assert.match(indexSrc, /split\('\+'\)/)
  assert.match(indexSrc, /if \(route === 'reports' \|\| route === 'report'\) return this\.reportRevision \+ this\.taskRevision \+ this\.inboxRevision/)
  assert.match(indexSrc, /if \(route === 'search'\) return this\.revision \+ this\.taskRevision \+ this\.inboxRevision \+ this\.reportRevision/)
  assert.match(indexSrc, /if \(route === 'threads' \|\| route === 'thread'\) return this\.taskRevision \+ this\.inboxRevision/)
  assert.match(indexSrc, /device\.saveLastTab\(/)
  assert.match(indexSrc, /device\.cacheUserProfile\(api\.user\)/)
  assert.match(indexSrc, /device\.readCachedUserProfile\(\)/)
  assert.match(indexSrc, /VToastHost\(\)/)
})

test('shared request cache, square avatar crop, resumable uploads, device multicast, ability recovery and tab keep-alive contracts hold', () => {
  const apiSrc = readEts('core/Api.ets')
  assert.match(apiSrc, /export interface PickImageOptions/)
  assert.match(apiSrc, /square\?: boolean/)
  assert.match(apiSrc, /resumeKey\?: string/)
  assert.match(apiSrc, /desiredRegion: \{ x: Math\.floor\(\(width - side\) \/ 2\)/)
  assert.match(apiSrc, /cropAndScaleStrategy: image\.CropAndScaleStrategy\.CROP_FIRST/)
  assert.match(apiSrc, /desiredSize: \{ width: edge, height: edge \}/)
  assert.doesNotMatch(apiSrc, /source\.createPixelMap\(\)/)
  assert.match(apiSrc, /uploadResumes: Map<string, UploadResumeEntry>/)
  assert.match(apiSrc, /attemptError\.status === 404 \|\| attemptError\.status === 409/)
  assert.match(apiSrc, /getShared\(path: string, ttlMs: number = 800\): Promise<Obj>/)
  assert.match(apiSrc, /clearSharedCache\(\): void/)

  const deviceSrc = readEts('core/Device.ets')
  assert.match(deviceSrc, /get onPushInterest\(\):/)
  assert.match(deviceSrc, /set onPushInterest\(/)
  assert.match(deviceSrc, /get onCalendar\(\):/)
  assert.match(deviceSrc, /set onCalendar\(/)
  assert.match(deviceSrc, /addPushInterestListener\(/)
  assert.match(deviceSrc, /addCalendarListener\(/)

  const abilitySrc = readEts('entryability/EntryAbility.ets')
  assert.match(abilitySrc, /this\.context\.setRestoreEnabled\(true\)/)
  assert.match(abilitySrc, /want\?\.parameters\?\.\['vital_state'\]/)
  assert.match(abilitySrc, /AppStorage\.setOrCreate\('vital\.recoveredState'/)
  assert.match(abilitySrc, /onSaveState\(reason: AbilityConstant\.StateType, wantParam: Record<string, Object>\): AbilityConstant\.OnSaveResult/)
  assert.match(abilitySrc, /AppStorage\.get<Object>\('vital\.recoverySnapshot'\)/)
  assert.match(abilitySrc, /wantParam\['vital_state'\] = serialized/)
  assert.match(abilitySrc, /return AbilityConstant\.OnSaveResult\.ALL_AGREE/)

  const indexSrc = readEts('pages/Index.ets')
  assert.match(indexSrc, /@State private tabStacks: Record<string, Page\[\]> = \{\}/)
  assert.match(indexSrc, /@State private mountedTabs: string\[\] = \[\]/)
  assert.match(indexSrc, /Visibility\.Visible : Visibility\.None/)
  assert.match(indexSrc, /taskWrites\.reset\(\)/)
  assert.match(indexSrc, /api\.clearSharedCache\(\)/)
  assert.match(indexSrc, /AppStorage\.setOrCreate\('vital\.recoverySnapshot'/)
  assert.match(indexSrc, /AppStorage\.get<Object>\('vital\.recoveredState'\)/)
})

test('speech reader, vision OCR, UDMF drop helper and Index native actions/shortcuts/hover contracts hold', () => {
  const speechSrc = readEts('core/ReaderSpeech.ets')
  assert.match(speechSrc, /from '@kit\.SpeechKit'/)
  assert.match(speechSrc, /export const readerSpeech = new ReaderSpeechService\(\)/)
  assert.match(speechSrc, /async speak\(context: common\.Context \| undefined, id: string, title: string, author: string, body: string\): Promise<boolean>/)
  assert.match(speechSrc, /async stop\(\): Promise<void>/)
  assert.match(speechSrc, /async release\(\): Promise<void>/)
  assert.match(speechSrc, /isPlaying\(id\?: string\): boolean/)
  assert.match(speechSrc, /TextReader\.init\(/)
  assert.match(speechSrc, /panelName: 'Vital 朗读'/)
  assert.match(speechSrc, /\$r\('app\.media\.logo'\)/)
  assert.match(speechSrc, /9500/)
  assert.match(speechSrc, /TextReader\.start\(\[info\],/)
  assert.match(speechSrc, /TextReader\.showPanel\(\)/)
  assert.match(speechSrc, /当前设备暂不支持系统朗读/)
  assert.doesNotMatch(speechSrc, /Function\.(?:call|apply)/)

  const ocrSrc = readEts('core/VisionOcr.ets')
  assert.match(ocrSrc, /from '@kit\.CoreVisionKit'/)
  assert.match(ocrSrc, /export const visionOcr = new VisionOcrService\(\)/)
  assert.match(ocrSrc, /async pickAndRecognize\(\): Promise<string \| null>/)
  assert.match(ocrSrc, /photoAccessHelper\.PhotoViewPicker/)
  assert.match(ocrSrc, /if \(!selected\.photoUris\.length\) return null/)
  assert.match(ocrSrc, /desiredPixelFormat: image\.PixelMapFormat\.RGBA_8888/)
  assert.match(ocrSrc, /2560/)
  assert.match(ocrSrc, /textRecognition\.init\(\)/)
  assert.match(ocrSrc, /textRecognition\.recognizeText\(/)
  assert.match(ocrSrc, /isDirectionDetectionSupported: true/)
  assert.match(ocrSrc, /pixelMap\.release\(\)/)
  assert.match(ocrSrc, /source\.release\(\)/)
  assert.match(ocrSrc, /fs\.close\(file\)/)
  assert.match(ocrSrc, /textRecognition\.release\(\)/)
  assert.match(ocrSrc, /当前设备暂不支持端侧文字识别/)
  assert.doesNotMatch(ocrSrc, /Function\.(?:call|apply)/)

  const dropSrc = readEts('core/DropHelper.ets')
  assert.match(dropSrc, /from '@kit\.ArkData'/)
  assert.match(dropSrc, /import \{ SharedDraft.*\} from '\.\/NativeBridge'/)
  assert.match(dropSrc, /export const DROP_TYPES: Array<uniformTypeDescriptor\.UniformDataType>/)
  assert.match(dropSrc, /UniformDataType\.PLAIN_TEXT/)
  assert.match(dropSrc, /UniformDataType\.HYPERLINK/)
  assert.match(dropSrc, /export function extractDrop\(event: DragEvent\): SharedDraft \| null/)
  assert.match(dropSrc, /event\.getData\(\)/)
  assert.match(dropSrc, /data\.getRecords\(\)/)
  assert.match(dropSrc, /unifiedDataChannel\.Hyperlink/)
  assert.match(dropSrc, /unifiedDataChannel\.PlainText/)
  assert.doesNotMatch(dropSrc, /Function\.(?:call|apply)/)

  const indexSrc = readEts('pages/Index.ets')
  assert.match(indexSrc, /import \{ SharedDraft, HoverState, NativeAction, emptyHover \} from '\.\.\/core\/NativeBridge'/)
  assert.match(indexSrc, /import \{ readerSpeech \} from '\.\.\/core\/ReaderSpeech'/)
  assert.match(indexSrc, /@StorageProp\('vital\.nativeAction'\) @Watch\('consumeNativeAction'\) private nativeActionRaw: string = ''/)
  assert.match(indexSrc, /@StorageProp\('vital\.hover'\) private hover: HoverState = emptyHover\(\)/)
  assert.match(indexSrc, /pendingNativeAction: NativeAction \| null = null/)
  assert.match(indexSrc, /AppStorage\.setOrCreate\('vital\.sharedDraft'/)
  assert.match(indexSrc, /\.keyboardShortcut\('n', \[ModifierKey\.CTRL\]/)
  assert.match(indexSrc, /\.keyboardShortcut\('k', \[ModifierKey\.CTRL\]/)
  assert.match(indexSrc, /\.keyboardShortcut\('1', \[ModifierKey\.CTRL\]/)
  assert.match(indexSrc, /\.keyboardShortcut\('5', \[ModifierKey\.CTRL\]/)
  assert.match(indexSrc, /\.keyboardShortcut\(FunctionKey\.ESC, \[\]/)
  assert.match(indexSrc, /readerSpeech\.release\(\)/)
  assert.doesNotMatch(indexSrc, /Function\.(?:call|apply)/)
})
