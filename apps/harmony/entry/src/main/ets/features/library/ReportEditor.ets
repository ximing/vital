import { DraftFile } from '../../core/Drafts'
import { VScroll } from '../../design/Scrolling'
import { VType, VSize, VSpace, VRadius, VShadow } from '../../design/Tokens'
import { VAction, VIconButton, VSegment } from '../../design/Controls'
import { vToast } from '../../design/Feedback'
import { common } from '@kit.AbilityKit'
import { AiNotice } from '../AiNotice'
import { Markdown } from './Markdown'
import { pasteboard } from '@kit.BasicServicesKit'
import { api, ApiError } from '../../core/Api'
import { guard } from '../../core/Guard'
import { Obj, obj, str, num, rows } from '../../core/Json'
import { visionOcr } from '../../core/VisionOcr'
import { DocumentTitle, notice, Issue, markChecklist } from './Controls'
import { draftEmbeds, insertEntity, mergeReportDraft, notesOf, reportRefreshMode, ReportLine, reportPatch, writeNotes } from './Model'
import { EditedText, formatClock, formats, formatSelection, insertPicture, webUrl, weeklyExcerpt } from './Model'
import { dailyOrigin, generatedDailyNotes, reportClipboard, reportNotice, ReportPreviewPart, reportPreviewParts, textFingerprint } from './Model'
import { SearchPanel } from './Search'
import { Review } from './Review'

@Component
export struct ReportEditor {
  @Prop pageKey: number = 0
  @Prop draftTab: string = ''
  @Prop @Watch('onPaneActive') paneActive: boolean = true
  @Prop @Watch('onReportChange') reportId: string
  @Prop @Watch('refresh') revision: number
  @Prop paneWidth: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}
  @State private report: Obj = {}
  @State private embeds: Obj = {}
  private head: Obj | null = null
  private changingTask: boolean = false
  private insertStart: number = 0
  private insertEnd: number = 0
  @State private title: string = ''
  @State private body: string = ''
  @State private notes: string = ''
  @State private origin: string = ''
  @State private originError: boolean = false
  @State private checkingOrigin: boolean = false
  @State private originPending: boolean = false
  private originTimer: number = -1
  @State private previewParts: ReportPreviewPart[] = []
  @State private weeklyInsight: string = ''
  @State private weeklyGoals: string = ''
  private generatedNotes: string[] = []
  private originRequest: number = 0
  @State private mode: number = 0
  @State private insert: string = ''
  @State private error: string = ''
  @State private saveError: string = ''
  @State private savedAt: string = ''
  @State private saving: boolean = false
  @State private conflict: boolean = false
  @State private action: string = ''
  @State private uploading: boolean = false
  @State private uploadPercent: number = 0
  @State private ocrBusy: boolean = false
  private uploadCancelled: boolean = false
  private lastEditMode: number = 0
  private lastInteractiveTapAt: number = 0
  @State private href: string = ''
  @State private showFormat: boolean = false
  @State private showLink: boolean = false
  private selectionStart: number = 0
  private selectionEnd: number = 0
  private notesBase: string = ''
  private notesController: TextAreaController = new TextAreaController()
  private bodyController: TextAreaController = new TextAreaController()
  private autosave: number = -1
  private selectionTimer: number = -1
  private pollTimer: number = -1
  private pollCancel: (() => void) | null = null
  private pendingRefresh: boolean = false
  private activeReportId: string = ''
  private sequence: number = 0
  private mounted: boolean = false
  private writing: Promise<boolean> | null = null

  private draft: DraftFile = new DraftFile()
  private recoveredBase: Obj | null = null
  private draftBase: Obj = {}

  private stageDraft(): void {
    if (!this.mounted || !str(this.report, 'id')) return
    const base = this.recoveredBase ?? this.report
    if (base.id !== this.draftBase.id || base.revision !== this.draftBase.revision) {
      this.draftBase = {
        id: str(base, 'id'), type: str(base, 'type'), revision: num(base, 'revision'),
        title: str(base, 'title'), bodyMd: str(base, 'bodyMd')
      }
    }
    this.draft.edit((): Obj | null => {
      if (!this.dirty() && !this.saving && !this.conflict) return null
      return { title: this.title, body: this.body }
    }, this.draftBase)
  }

  private resumePoll: (() => void) | null = null

  private onPaneActive(): void {
    if (this.paneActive && this.resumePoll) this.resumePoll()
    if (!this.paneActive || !this.mounted || !str(this.report, 'id')) return
    this.draft.offer(this.getUIContext(), (data: Obj) => {
      const base = obj(data, 'base')
      if (str(base, 'id') !== this.reportId || typeof data.title !== 'string' || typeof data.body !== 'string') return
      this.title = str(data, 'title')
      this.body = str(data, 'body')
      this.notesBase = this.body
      this.notes = notesOf(this.body, str(this.report, 'type'))
      this.updateOrigin()
      if (this.dirty() && num(base, 'revision') !== num(this.report, 'revision')) {
        this.recoveredBase = base
        this.conflict = true
      }
      this.changed()
    })
  }

  aboutToAppear(): void {
    this.mounted = true
    this.activeReportId = this.reportId
    this.draft.open(this.draftTab, 'report', this.reportId)
    this.recoveredBase = null
    guard.set('report', this.activeReportId, () => this.canLeave(), async () => { await this.flush() }, this.pageKey)
    this.refresh()
  }

  aboutToDisappear(): void {
    clearTimeout(this.originTimer)
    this.draft.close()
    this.mounted = false
    if (this.uploading) this.cancelUpload()
    this.stopPolling()
    this.originRequest++
    this.sequence++
    guard.clear('report', this.activeReportId || this.reportId, this.pageKey)
    clearTimeout(this.autosave)
    clearTimeout(this.selectionTimer)
    this.selectionTimer = -1
  }

  private onReportChange(): void {
    if (this.reportId === this.activeReportId) return
    clearTimeout(this.originTimer)
    this.originPending = false
    this.draftBase = {}
    if (this.uploading) this.cancelUpload()
    this.stopPolling()
    clearTimeout(this.autosave)
    clearTimeout(this.selectionTimer)
    this.selectionTimer = -1
    if (this.activeReportId) guard.clear('report', this.activeReportId, this.pageKey)
    this.activeReportId = this.reportId
    this.draft.open(this.draftTab, 'report', this.reportId)
    this.recoveredBase = null
    this.originRequest++
    this.sequence++
    this.pendingRefresh = false
    this.head = null
    this.report = {}
    this.embeds = {}
    this.title = ''
    this.body = ''
    this.notes = ''
    this.notesBase = ''
    this.origin = ''
    this.originError = false
    this.checkingOrigin = false
    this.generatedNotes = []
    this.previewParts = []
    this.weeklyInsight = ''
    this.weeklyGoals = ''
    this.insert = ''
    this.showLink = false
    this.href = ''
    this.error = ''
    this.saveError = ''
    this.savedAt = ''
    this.conflict = false
    this.action = ''
    this.ocrBusy = false
    if (this.mounted) {
      guard.set('report', this.activeReportId, () => this.canLeave(), async () => { await this.flush() }, this.pageKey)
      this.refresh()
    }
  }

  private stopPolling(): void {
    this.resumePoll = null
    if (this.pollTimer !== -1) {
      clearTimeout(this.pollTimer)
      this.pollTimer = -1
    }
    if (this.pollCancel) {
      const cancel = this.pollCancel
      this.pollCancel = null
      cancel()
    }
  }

  private waitPoll(ms: number): Promise<boolean> {
    this.stopPolling()
    return new Promise<boolean>((resolve) => {
      this.pollCancel = () => resolve(false)
      this.pollTimer = setTimeout(() => {
        this.pollTimer = -1
        const resume = (): void => {
          this.resumePoll = null
          this.pollCancel = null
          resolve(true)
        }
        if (this.paneActive) resume()
        else this.resumePoll = resume
      }, ms)
    })
  }

  private path(): string {
    return '/reports/' + encodeURIComponent(this.reportId)
  }

  private daily(): boolean {
    return str(this.report, 'type') === 'daily'
  }

  private toast(message: string): void {
    notice(this.getUIContext(), message)
  }

  private dirty(): boolean {
    return !!str(this.report, 'id') && reportPatch(this.report, this.title, this.body) !== null
  }

  private async inspectOrigin(): Promise<void> {
    const request = ++this.originRequest
    const id = str(this.report, 'id')
    if (!this.daily() || !this.notes.trim() || id !== this.reportId) {
      this.origin = ''
      this.generatedNotes = []
      this.originError = false
      this.checkingOrigin = false
      this.updateOrigin()
      return
    }
    this.checkingOrigin = true
    try {
      const result = await api.get('/agent/actions?targetType=report&targetId=' + encodeURIComponent(id) +
        '&actionType=report.generate')
      if (!this.mounted || request !== this.originRequest || id !== this.reportId) return
      this.generatedNotes = generatedDailyNotes(rows(result), id)
      this.originError = false
      this.updateOrigin()
    } catch {
      if (!this.mounted || request !== this.originRequest || id !== this.reportId) return
      // The action log can be unavailable independently of reports. A lookup
      // failure must neither break editing nor identify user text as AI.
      this.originError = true
    } finally {
      if (this.mounted && request === this.originRequest) this.checkingOrigin = false
    }
  }

  private updateOrigin(): void {
    clearTimeout(this.originTimer)
    if (this.originPending) this.notes = notesOf(this.body, str(this.report, 'type'))
    this.originPending = false
    const weekly = str(this.report, 'type') === 'weekly'
    this.weeklyInsight = weekly ? weeklyExcerpt(this.body, '洞察') : ''
    this.weeklyGoals = weekly ? weeklyExcerpt(this.body, '按目标') : ''
    this.origin = this.daily() ? dailyOrigin(this.notes, this.generatedNotes) :
      weekly && this.weeklyInsight ? 'weekly' : ''
    if (this.mode === 2) this.previewParts = this.body.trim() ? reportPreviewParts(this.body, this.origin) : []
  }

  private async confirmGeneration(): Promise<boolean> {
    if (this.originPending) this.updateOrigin()
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: '用 AI 生成记录？',
        message: 'AI 会根据当天的任务、收集和习惯整理日报。' +
          (this.notes.trim() ? '生成后会替换「记录」中的现有文字。' : '') + '请核对生成内容后再使用。',
        buttons: [{ text: '取消', color: $r('app.color.muted') }, { text: 'AI 生成', color: $r('app.color.accent') }]
      })
      return answer.index === 1
    } catch {
      return false
    }
  }

  private adopt(report: Obj): void {
    const priorId = str(this.report, 'id')
    if (priorId) this.draft.discard()
    this.recoveredBase = null
    const priorNotes = this.notes
    const replaced = this.body !== str(report, 'bodyMd')
    if (replaced) this.cancelInsert()
    this.report = report
    this.embeds = obj(report, 'embeds')
    this.title = str(report, 'title')
    this.body = str(report, 'bodyMd')
    this.notes = notesOf(this.body, str(report, 'type'))
    if (priorId !== str(report, 'id')) this.generatedNotes = []
    this.updateOrigin()
    if (priorId !== str(report, 'id') || priorNotes !== this.notes) this.inspectOrigin()
    // Without a user selection, insertion follows the existing notes. A
    // metadata-only synchronization must not move a live caret.
    if (replaced) this.selectionStart = this.selectionEnd = this.textValue().length
    this.notesBase = this.body
    this.conflict = false
    this.saveError = ''
    this.error = ''
    if (!priorId) this.onPaneActive()
  }

  private async refresh(): Promise<void> {
    if (this.action || this.saving || this.conflict) return
    this.pendingRefresh = false
    const serial = ++this.sequence
    try {
      const hasReport = !!str(this.report, 'id')
      const head = await api.get('/sync/head').catch((): null => null)
      if (!this.mounted || serial !== this.sequence || this.saving || this.action) return
      const mode = reportRefreshMode(this.head, head, hasReport, this.dirty())
      if (mode === 'hold') return
      const result = await api.get(this.path() + (mode === 'embeds' ? '/embeds' : ''))
      if (!this.mounted || serial !== this.sequence || this.saving || this.action) return
      this.error = ''
      this.head = head
      // A user can begin editing during the GET. Never replace that draft.
      if (mode === 'full' && !this.dirty()) this.adopt(result)
      else if (num(this.report, 'revision') !== num(result, 'revision')) {
        if (this.dirty()) {
          clearTimeout(this.autosave)
          this.conflict = true
        } else {
          // The user undid their last edit while /embeds was in flight.
          this.head = null
          this.refresh()
        }
      } else this.embeds = draftEmbeds(obj(result, 'embeds'), this.embeds, this.body)
    } catch (err) {
      if (serial === this.sequence) this.error = (err as Error).message
    }
  }

  private clock(): string {
    return formatClock(new Date(), str(api.user, 'timezone', 'UTC'))
  }

  private changed(): void {
    this.stageDraft()
    clearTimeout(this.autosave)
    this.savedAt = ''
    this.saveError = ''
    if (!this.conflict && this.dirty()) {
      this.autosave = setTimeout(() => { this.flush() }, 2500)
    }
  }

  private failed(error: Error): void {
    if (error instanceof ApiError && error.code === 'REPORT_REVISION_CONFLICT') this.conflict = true
    else this.saveError = error.message
  }

  // A single writer handles timer, manual save and navigation. Edits made during PATCH stay in the draft.
  private async savePending(): Promise<boolean> {
    this.saving = true
    this.sequence++
    this.saveError = ''
    try {
      while (this.mounted && this.dirty() && !this.conflict) {
        const patch = reportPatch(this.report, this.title, this.body)
        if (patch === null) break
        const submittedBody = this.body
        const submittedTitle = this.title
        const saved = await api.patch(this.path(), patch)
        if (!this.mounted) return false
        this.recordChecklist(saved, str(this.report, 'bodyMd'))
        this.report = saved
        this.embeds = this.body === submittedBody ? obj(saved, 'embeds') :
          draftEmbeds(obj(saved, 'embeds'), this.embeds, this.body)
        if (this.body === submittedBody && this.title === submittedTitle) {
          this.body = str(saved, 'bodyMd')
          this.title = str(saved, 'title')
          this.notesBase = this.body
          this.updateOrigin()
        }
        this.savedAt = this.clock()
      }
      return !this.conflict && !this.dirty()
    } catch (err) {
      this.failed(err as Error)
      return false
    } finally {
      this.saving = false
      if (!this.dirty() && !this.conflict) this.draft.discard()
      else this.stageDraft()
      if (this.pendingRefresh && this.mounted && !this.conflict && !this.action) {
        this.pendingRefresh = false
        this.head = null
        this.refresh()
      }
    }
  }

  private async flush(): Promise<boolean> {
    this.draft.flush()
    clearTimeout(this.autosave)
    if (this.writing) return this.writing
    if (!this.dirty()) return true
    if (this.conflict || this.action) return false
    this.writing = this.savePending()
    try {
      return await this.writing
    } finally {
      this.writing = null
    }
  }

  private async shortcutSave(): Promise<void> {
    if (!str(this.report, 'id') || this.action || this.saving || this.conflict || this.ocrBusy) return
    if (!this.dirty()) {
      vToast.success('当前已是最新内容')
      return
    }
    const ok = await this.flush()
    if (ok && this.mounted) {
      vToast.success('已保存复盘')
    }
  }

  private async recognizeInsert(): Promise<void> {
    if (this.action || this.saving || this.conflict || this.ocrBusy) return
    const mode = this.mode
    const start = this.selectionStart
    const end = this.selectionEnd
    const before = this.textValue()
    this.cancelInsert()
    this.ocrBusy = true
    try {
      const recognized = await visionOcr.pickAndRecognize()
      if (!this.mounted || recognized === null) return
      const text = recognized.trim()
      if (!text) {
        vToast.error('未识别到有效文字')
        return
      }
      if (this.mode === 2) {
        this.switchMode(this.lastEditMode === 1 ? 1 : 0)
        const current = this.textValue()
        const prefix = current && !current.endsWith('\n') ? '\n' : ''
        const value = current + prefix + text
        const caret = value.length
        this.replaceSelection({ value: value, start: caret, end: caret })
      } else {
        const current = this.textValue()
        const sameTarget = mode === this.mode && before === current
        const a = sameTarget ? Math.max(0, Math.min(start, end, current.length)) : current.length
        const b = sameTarget ? Math.max(0, Math.min(Math.max(start, end), current.length)) : current.length
        const head = current.slice(0, a)
        const tail = current.slice(b)
        const inserted = (head && !head.endsWith('\n') && text.includes('\n') ? '\n' : '') + text
        const caret = a + inserted.length
        this.replaceSelection({ value: head + inserted + tail, start: caret, end: caret })
      }
      vToast.success('已插入识别文字')
    } catch (err) {
      if (this.mounted) vToast.error((err as Error).message || '识图插入失败，请稍后重试')
    } finally {
      if (this.mounted) this.ocrBusy = false
    }
  }

  private async confirmDiscard(message: string): Promise<boolean> {
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: '放弃未保存的修改？', message: message,
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃修改', color: $r('app.color.danger') }]
      })
      return answer.index === 1
    } catch {
      return false
    }
  }

  private async canLeave(): Promise<boolean> {
    if (this.action === '合并修改中…') return false
    if (this.uploading) {
      try {
        const answer = await this.getUIContext().getPromptAction().showDialog({
          title: '取消图片上传并离开？', message: '图片仍在上传中，离开将会取消当前上传。',
          buttons: [{ text: '继续上传', color: $r('app.color.accent') }, { text: '取消并离开', color: $r('app.color.danger') }]
        })
        if (answer.index !== 1) return false
        this.cancelUpload()
      } catch {
        return false
      }
    }
    if (await this.flush()) return true
    const discard = await this.confirmDiscard('当前复盘尚未保存。你可以返回编辑器，复制草稿后再离开。')
    if (discard) this.draft.discard()
    return discard
  }

  private async copyText(text: string): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text)
      await pasteboard.getSystemPasteboard().setData(data)
      this.toast('已复制')
    } catch {
      this.toast('复制失败，请稍后重试')
    }
  }

  private copyDraft(): void {
    if (this.originPending) this.updateOrigin()
    this.copyText(this.title + '\n\n' + reportClipboard(this.body, this.origin))
  }

  private copyMarked(): void {
    if (this.mode !== 0) {
      this.copyDraft()
      return
    }
    const text = this.daily() ? this.notes : this.weeklyInsight
    this.copyText(reportNotice(this.origin) + '\n\n' + text)
  }

  private async merge(): Promise<void> {
    if (this.action || this.saving || !this.conflict) return
    this.action = '合并修改中…'
    this.sequence++
    try {
      const remote = await api.get(this.path())
      if (!this.mounted) return
      const choice = mergeReportDraft(this.recoveredBase ?? this.report, remote, this.title, this.body)
      const patch = reportPatch(remote, choice.title, choice.body)
      if (patch) {
        const overlap = choice.overwrites.length > 0
        const explanation = overlap ? '双方都改过' + choice.overwrites.join('和') +
          '。继续会用本机版本替换远端的' + choice.overwrites.join('和') + '。' :
          '只应用本机修改的' + choice.changes.join('和') + '，保留远端其他修改。'
        const answer = await this.getUIContext().getPromptAction().showDialog({
          title: overlap ? '替换远端冲突内容？' : '合并本机与远端修改？',
          message: '远端版本 ' + num(remote, 'revision').toString() + ' · ' + str(remote, 'title') + '\n' + explanation,
          buttons: [{ text: '取消', color: $r('app.color.muted') },
            { text: overlap ? '确认替换' : '合并并保存', color: overlap ? $r('app.color.danger') : $r('app.color.accent') }]
        }).catch((): null => null)
        if (!answer || answer.index !== 1 || !this.mounted) return
        // PATCH still checks this exact revision. A later edit on another
        // device leaves the local draft and conflict banner intact.
        const saved = await api.patch(this.path(), patch)
        if (!this.mounted) return
        this.recordChecklist(saved, str(remote, 'bodyMd'))
        this.adopt(saved)
      } else {
        this.adopt(remote)
      }
      this.savedAt = this.clock()
      this.head = null
    } catch (err) {
      if (!this.mounted) return
      this.toast(err instanceof ApiError && err.code === 'REPORT_REVISION_CONFLICT' ?
        '远端再次更新，草稿已保留，请重新合并' : (err as Error).message)
    } finally {
      this.action = ''
    }
  }

  private recordChecklist(saved: Obj, prior: string): void {
    if (str(saved, 'bodyMd').includes('[[task:') && !prior.includes('[[task:')) markChecklist('pinnedTask')
    if (str(saved, 'type') === 'daily') markChecklist('wroteDaily')
    if (str(saved, 'type') === 'weekly') markChecklist('openedWeekly')
  }

  private async reload(): Promise<void> {
    if (this.action || this.saving) return
    if (!await this.confirmDiscard('将载入远端版本。建议先复制当前草稿。')) return
    this.action = '重新载入中…'
    try {
      this.adopt(await api.get(this.path()))
      this.savedAt = this.clock()
    } catch (err) {
      this.toast((err as Error).message)
    } finally {
      this.action = ''
    }
  }

  private async generate(serial: number): Promise<void> {
    const before = notesOf(this.body, 'daily')
    const targetId = this.reportId
    const queued = await api.post(this.path() + '/generate', {})
    if (!this.mounted || serial !== this.sequence || targetId !== this.reportId) return
    if (str(queued, 'status') === 'disabled') {
      this.toast('AI 生成服务尚未启用')
      return
    }
    for (let i = 0; i < 20; i++) {
      const proceed = await this.waitPoll(3000)
      if (!proceed || !this.mounted || serial !== this.sequence || targetId !== this.reportId) return
      const remote = await api.get(this.path())
      if (!this.mounted || serial !== this.sequence || targetId !== this.reportId) return
      if (notesOf(str(remote, 'bodyMd'), 'daily') !== before) {
        this.adopt(remote)
        this.savedAt = this.clock()
        markChecklist('wroteDaily')
        return
      }
    }
    if (this.mounted && serial === this.sequence && targetId === this.reportId) {
      this.toast('AI 仍在生成，请稍后再查看')
    }
  }

  private async run(generate: boolean): Promise<void> {
    if (this.action || this.saving || this.conflict) return
    if (generate && !await this.confirmGeneration()) return
    if (!await this.flush() || !this.mounted || this.action) return
    const serial = ++this.sequence
    this.action = generate ? '正在用 AI 生成记录…' : '正在填充…'
    this.insert = ''
    try {
      if (generate) {
        await this.generate(serial)
      } else {
        const filled = await api.post(this.path() + '/fill', { revision: num(this.report, 'revision') })
        if (!this.mounted || serial !== this.sequence) return
        this.adopt(filled)
        this.savedAt = this.clock()
      }
    } catch (err) {
      if (this.mounted && serial === this.sequence) this.failed(err as Error)
    } finally {
      this.stopPolling()
      this.action = ''
      if (this.pendingRefresh && this.mounted && !this.saving && !this.conflict) {
        this.pendingRefresh = false
        this.head = null
        this.refresh()
      }
    }
  }

  private cancelInsert(): void {
    // A search or link editor keeps an offset pair into one exact document.
    // A remote refresh or typing over that selection invalidates those offsets.
    this.insert = ''
    this.showLink = false
    this.href = ''
  }

  private toggleInsert(kind: string): void {
    if (!this.insert) {
      this.insertStart = this.selectionStart
      this.insertEnd = this.selectionEnd
    }
    this.insert = this.insert === kind ? '' : kind
    this.showLink = false
    this.showFormat = false
  }

  private choose(kind: string, id: string, row: Obj): void {
    if (this.insert !== kind || this.action) return
    this.insert = ''
    const token = '[[' + kind + ':' + id + ']]'
    if (this.body.includes(token)) {
      this.toast('这条内容已经插入')
      return
    }
    if (this.mode === 2) {
      this.switchMode(1)
      this.insertStart = this.insertEnd = this.body.length
    }
    // Preserve the current editor and selection even after the search field took focus.
    const target = kind === 'task' ? 'tasks' : 'inbox'
    const previous = obj(this.embeds, target)
    const current: Obj = {}
    for (const key of Object.keys(previous)) current[key] = previous[key]
    current[id] = row
    this.embeds = { tasks: target === 'tasks' ? current : obj(this.embeds, 'tasks'),
      inbox: target === 'inbox' ? current : obj(this.embeds, 'inbox') }
    this.replaceSelection(insertEntity(this.textValue(), this.insertStart, this.insertEnd, kind, id))
  }

  private switchMode(next: number): void {
    if (this.mode === next) return
    this.cancelInsert()
    if (next === 0 || next === 1) this.lastEditMode = next
    if (next === 2) this.getUIContext().getFocusController().clearFocus()
    this.mode = next
    if (this.originPending || next === 2) this.updateOrigin()
    if (next !== 2) this.previewParts = []
    this.notesBase = this.body
    this.selectionStart = this.selectionEnd = this.textValue().length
  }

  private enterEditFromPreview(): void {
    if (this.mode !== 2 || this.action || this.conflict) return
    if (Date.now() - this.lastInteractiveTapAt < 300) return
    this.switchMode(this.lastEditMode === 1 ? 1 : 0)
  }

  private textValue(): string {
    return this.mode === 0 ? this.notes : this.body
  }

  private onSelection(start: number, end: number): void {
    if (start < 0 || end < 0) return
    this.selectionStart = start
    this.selectionEnd = end
  }

  private onText(value: string): void {
    if (value === this.textValue()) return
    if (this.insert || this.showLink) this.cancelInsert()
    if (this.mode === 0) {
      this.notes = value
      this.body = writeNotes(this.notesBase, str(this.report, 'type'), value)
      if (this.daily()) this.updateOrigin()
    } else {
      this.body = value
      // Do not split a large Markdown document on every keystroke. Block
      // native copy until attribution is current, including the first edit.
      this.originPending = true
      clearTimeout(this.originTimer)
      this.originTimer = setTimeout(() => this.updateOrigin(), 180)
    }
    this.changed()
  }

  private replaceSelection(next: EditedText): void {
    const mode = this.mode
    this.onText(next.value)
    this.onSelection(next.start, next.end)
    clearTimeout(this.selectionTimer)
    this.selectionTimer = setTimeout(() => {
      this.selectionTimer = -1
      if (!this.mounted || mode !== this.mode || next.value !== this.textValue()) return
      const controller = this.mode === 0 ? this.notesController : this.bodyController
      controller.setTextSelection(next.start, next.end)
    }, 30)
  }

  private formatText(index: number): void {
    if (index === 9 && !this.showLink) {
      this.cancelInsert()
      this.insertStart = this.selectionStart
      this.insertEnd = this.selectionEnd
      this.showLink = true
      return
    }
    const start = index === 9 ? this.insertStart : this.selectionStart
    const end = index === 9 ? this.insertEnd : this.selectionEnd
    this.replaceSelection(formatSelection(this.textValue(), start, end, index, this.href))
    this.showLink = false
    this.href = ''
  }

  private cancelUpload(): void {
    if (!this.uploading) return
    this.uploadCancelled = true
    api.cancelPending('report-upload')
  }

  private async addImage(): Promise<void> {
    if (this.action || this.saving || this.conflict) return
    const start = this.selectionStart
    const end = this.selectionEnd
    const mode = this.mode
    const before = this.textValue()
    if (!await this.flush() || !this.mounted || this.action) return
    if (mode !== this.mode || before !== this.textValue()) {
      this.toast('正文已修改，请重新选择图片插入位置')
      return
    }
    this.cancelInsert()
    this.sequence++
    this.uploading = true
    this.uploadPercent = 0
    this.uploadCancelled = false
    this.action = '上传图片 0%'
    let uploadedId = ''
    try {
      const uploaded = await api.pickImage({
        onProgress: (pct: number) => {
          if (!this.mounted || !this.uploading) return
          this.uploadPercent = Math.max(0, Math.min(100, Math.round(pct)))
          this.action = '上传图片 ' + this.uploadPercent.toString() + '%'
        },
        tag: 'report-upload',
        resumeKey: this.reportId
      }) as Obj | null
      if (!uploaded) return
      const id = str(uploaded, 'id')
      if (!id) return
      uploadedId = id
      if (!this.mounted || this.uploadCancelled) {
        try { await api.post('/uploads/' + encodeURIComponent(id) + '/abort', {}) } catch {}
        uploadedId = ''
        return
      }
      await api.post('/uploads/' + encodeURIComponent(id) + '/bind', { ownerType: 'report', ownerId: this.reportId })
      uploadedId = ''
      if (this.mounted) this.replaceSelection(insertPicture(this.textValue(), start, end, id))
    } catch (err) {
      if (uploadedId) {
        try { await api.post('/uploads/' + encodeURIComponent(uploadedId) + '/abort', {}) } catch {}
      }
      if (this.mounted) {
        if (this.uploadCancelled || (err instanceof ApiError && err.code === 'REQUEST_CANCELLED')) {
          this.toast('已取消上传')
        } else {
          this.toast((err as Error).message)
        }
      }
    } finally {
      this.uploading = false
      this.uploadPercent = 0
      this.uploadCancelled = false
      this.action = ''
    }
  }

  private markEmbedDone(taskId: string): void {
    const previous = obj(this.embeds, 'tasks')
    const existing = obj(previous, taskId)
    const nextTasks: Obj = {}
    for (const key of Object.keys(previous)) nextTasks[key] = previous[key]
    const updated: Obj = {}
    for (const key of Object.keys(existing)) updated[key] = existing[key]
    updated['status'] = 'done'
    if (!str(updated, 'id')) updated['id'] = taskId
    nextTasks[taskId] = updated
    this.embeds = { tasks: nextTasks, inbox: obj(this.embeds, 'inbox') }
  }

  private async openMarkdown(url: string): Promise<void> {
    this.lastInteractiveTapAt = Date.now()
    if (!webUrl(url)) return
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.openLink(url)
    } catch {
      this.toast('无法打开该链接')
    }
  }

  private async openReference(line: ReportLine): Promise<void> {
    this.lastInteractiveTapAt = Date.now()
    if (this.changingTask || !line.id || line.gone) return
    if (line.kind === 'task' && !line.done) {
      this.changingTask = true
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: line.text,
          buttons: [{ text: '打开待办', color: $r('app.color.muted') }, { text: '标为完成', color: $r('app.color.accent') }]
        })
        if (!this.mounted) return
        if (result.index === 1) {
          await api.post('/tasks/' + encodeURIComponent(line.id) + '/complete', {})
          if (!this.mounted) return
          this.markEmbedDone(line.id)
          this.head = null
          if (this.saving || this.action) {
            this.pendingRefresh = true
          } else {
            this.refresh()
          }
          return
        }
      } catch (err) {
        if (err instanceof ApiError) this.toast(err.message)
        return
      } finally {
        this.changingTask = false
      }
    }
    this.go(line.kind === 'inbox' ? 'article' : 'task', line.id)
  }

  @Builder
  private status() {
    if (this.conflict) {
      Column({ space: VSpace.sm }) {
        Text(this.action || '其他设备已更新此复盘。自动保存已暂停，当前草稿仍在。')
          .fontSize(VType.label).fontColor($r('app.color.danger'))
        Row({ space: VSpace.sm }) {
          VAction({ label: '复制草稿', disabled: this.checkingOrigin, tap: () => this.copyDraft() })
          VAction({ label: '载入远端', mode: 'plain', tap: () => this.reload() })
          VAction({ label: '合并', mode: 'primary', tap: () => this.merge() })
        }.enabled(!this.action)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(VSpace.sm).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.secondarySurface'))
    } else if (this.saveError) {
      Issue({ message: this.saveError, retry: () => this.flush() })
    } else if (this.uploading) {
      Column({ space: VSpace.xs }) {
        Row({ space: VSpace.sm }) {
          Text('上传图片 ' + this.uploadPercent.toString() + '%')
            .fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
          VAction({ label: '取消上传', mode: 'plain', tap: () => this.cancelUpload() })
        }.width('100%').alignItems(VerticalAlign.Center)
        Progress({ value: this.uploadPercent, total: 100, type: ProgressType.Linear })
          .width('100%').height(4).color($r('app.color.accent')).backgroundColor($r('app.color.accentSoft'))
      }.width('100%')
    } else if (this.action) {
      Text(this.action).fontSize(VType.control).fontColor($r('app.color.muted'))
    }
  }

  @Builder
  private preview() {
    Column({ space: VSpace.xs }) {
      if (this.previewParts.length) {
        ForEach(this.previewParts, (part: ReportPreviewPart) => {
          Markdown({ body: part.text, embeds: this.embeds, copyEnabled: !part.attributed && !this.checkingOrigin,
            follow: (url: string) => this.openMarkdown(url), reference: (line: ReportLine) => this.openReference(line) })
        }, (part: ReportPreviewPart, i: number) => i.toString() + ':' + (part.attributed ? '1' : '0') + ':' +
          (this.checkingOrigin ? '1' : '0') + ':' + textFingerprint(part.text))
      } else {
        Text('还没有正文，轻点此处开始编辑').fontSize(VType.body).fontColor($r('app.color.muted'))
      }
      Row({ space: VSpace.xs }) {
        SymbolGlyph($r('sys.symbol.square_and_pencil')).fontSize(12).fontColor([$r('app.color.subtle')])
        Text('轻点正文直接编辑').fontSize(VType.caption).fontColor($r('app.color.subtle'))
      }.margin({ top: VSpace.xs })
    }.width('100%').padding({ top: VSpace.xs, bottom: VSpace.sm }).alignItems(HorizontalAlign.Start)
      .onClick(() => this.enterEditFromPreview())
  }

  @Builder
  private formatBar() {
    Scroll() {
      Row() {
        ForEach(this.mode === 0 ? formats.slice(0, 10) : formats, (label: string, i: number) => {
          VAction({ label: label, mode: 'choice', tap: () => this.formatText(i) })
        }, (label: string) => label)
      }
    }.scrollable(ScrollDirection.Horizontal).align(Alignment.Start).width('100%')
      .edgeEffect(VScroll.edge, VScroll.nested)
    .scrollBar(BarState.Auto).backgroundColor($r('app.color.field')).borderRadius(VRadius.control)
    if (this.showLink) {
      Row({ space: VSpace.xs }) {
        TextInput({ text: this.href, placeholder: 'https://…' }).layoutWeight(1)
          .fontColor($r('app.color.ink')).backgroundColor($r('app.color.field')).fontSize(VType.label)
          .height(VSize.field).borderRadius(VRadius.field).placeholderColor($r('app.color.subtle'))
          .onChange((v: string) => { this.href = v })
        VAction({ label: '插入', disabled: !webUrl(this.href), tap: () => this.formatText(9) })
        VAction({ label: '取消', mode: 'plain', tap: () => { this.showLink = false } })
      }.width('100%')
    }
  }

  @Builder
  private insertBar() {
    Column() {
      Divider().color($r('app.color.line'))
      Scroll() {
        Row({ space: 2 }) {
          VAction({ label: '插入待办', mode: 'choice', active: this.insert === 'task',
            tap: () => this.toggleInsert('task') })
          VAction({ label: '插入收集', mode: 'choice', active: this.insert === 'inbox',
            tap: () => this.toggleInsert('inbox') })
          if (this.mode !== 2) {
            VAction({ label: '图片', mode: 'choice', tap: () => this.addImage(), disabled: this.saving || this.conflict || this.ocrBusy })
            VAction({ label: this.ocrBusy ? '识别中…' : '识图插入', mode: 'choice',
              tap: () => this.recognizeInsert(), disabled: this.saving || this.conflict || this.ocrBusy })
            VAction({ label: 'Aa 格式', mode: 'choice', active: this.showFormat, tap: () => {
              this.showFormat = !this.showFormat
              this.cancelInsert()
            } })
          }
        }
      }.scrollable(ScrollDirection.Horizontal).align(Alignment.Start).width('100%').scrollBar(BarState.Off)
        .edgeEffect(VScroll.edge, VScroll.nested)
      if (this.mode !== 2 && this.showFormat) {
        this.formatBar()
      }
    }.width('100%')
  }

  @Builder
  private navBar() {
    Row({ space: VSpace.xs }) {
      VIconButton({ glyph: $r('sys.symbol.chevron_left'), label: '返回', tap: () => this.back() })
      if (str(this.report, 'id') && this.paneWidth >= 360) {
        Column() {
          VSegment({ labels: [this.daily() ? '记录' : '复盘', '全文', '预览'], selected: this.mode,
            select: (index: number) => this.switchMode(index) })
        }.width(this.paneWidth >= 460 ? 204 : 168)
      } else {
        Text('复盘内容').fontSize(VType.section).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      }
      Blank()
      if (str(this.report, 'id') && !this.action && !this.conflict && !this.saveError) {
        Row({ space: 5 }) {
          Circle().width(6).height(6).fill(this.saving || this.dirty() ? $r('app.color.amber') : $r('app.color.accent'))
          Text(this.saving ? '保存中…' : this.dirty() ? '待保存' : this.savedAt ? '已保存 ' + this.savedAt : '自动保存')
            .fontSize(VType.caption).fontColor($r('app.color.subtle'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.padding({ right: VSpace.sm })
      }
    }.width('100%').constraintSize({ minHeight: VSize.nav }).padding({ right: VSpace.xs })
      .backgroundColor($r('app.color.surface'))
    Divider().color($r('app.color.line')).strokeWidth(0.5)
  }

  @Builder
  private heading() {
    Column({ space: VSpace.xs }) {
      if (this.daily()) {
        Row().width(36).height(3).borderRadius(2).backgroundColor($r('app.color.accent'))
          .margin({ top: VSpace.xs })
      }
      DocumentTitle({ value: this.title, placeholder: '复盘标题', limit: 200, edit: (v: string) => {
        this.title = v
        this.changed()
      } })
      if (this.paneWidth < 360) {
        VSegment({ labels: [this.daily() ? '记录' : '复盘', '全文', '预览'], selected: this.mode,
          select: (index: number) => this.switchMode(index) })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private editor() {
    Column({ space: VSpace.sm }) {
      this.heading()
      if (this.origin) {
        Row({ space: VSpace.sm }) {
          Column() {
            AiNotice({ label: reportNotice(this.origin) })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          VAction({ mode: 'plain', label: this.mode !== 0 ? '复制全文' : this.paneWidth < 376 ? '复制' :
              this.daily() ? '复制记录' : '复制洞察',
            tap: () => this.copyMarked() })
        }.width('100%')
      } else if (this.checkingOrigin) {
        Text('正在核对记录来源…').fontSize(VType.label).fontColor($r('app.color.muted'))
      } else if (this.originError && this.daily() && this.notes.trim()) {
        Row({ space: VSpace.sm }) {
          Text('暂时无法核实记录来源，使用前请核对内容。').fontSize(VType.label).fontColor($r('app.color.muted')).layoutWeight(1)
          VAction({ label: '重试', tap: () => this.inspectOrigin() })
        }.width('100%')
      }
      if (this.mode === 0 && str(this.report, 'type') === 'weekly') {
        if (this.weeklyInsight) {
          Text('洞察').fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
            .margin({ top: VSpace.sm })
          Markdown({ body: this.weeklyInsight, embeds: this.embeds, copyEnabled: false,
            follow: (url: string) => this.openMarkdown(url), reference: (line: ReportLine) => this.openReference(line) })
        }
        if (this.weeklyGoals) {
          Text('按目标').fontSize(VType.control).fontWeight(FontWeight.Medium).fontColor($r('app.color.deep'))
            .margin({ top: VSpace.sm })
          Markdown({ body: this.weeklyGoals, embeds: this.embeds, copyEnabled: true,
            follow: (url: string) => this.openMarkdown(url), reference: (line: ReportLine) => this.openReference(line) })
        }
      }
      if (this.mode === 2) {
        this.preview()
      } else if (this.mode === 0) {
        TextArea({ text: this.notes, controller: this.notesController, placeholder: this.daily() ? '今天，想记下什么？' : '这段时间，有哪些收获和调整？' })
          .copyOption(this.daily() && (this.origin || this.checkingOrigin) ? CopyOptions.None : CopyOptions.LocalDevice)
          .constraintSize({ minHeight: this.paneWidth > 560 ? 230 : 164 }).fontSize(VType.body).fontColor($r('app.color.ink'))
          .lineHeight('26fp').placeholderColor($r('app.color.subtle')).padding({ top: VSpace.sm, bottom: VSpace.sm, left: 0, right: 0 })
          .backgroundColor(Color.Transparent).onChange((v: string) => this.onText(v))
          .onTextSelectionChange((a: number, b: number) => this.onSelection(a, b))
      } else {
        TextArea({ text: this.body, controller: this.bodyController, placeholder: '编辑 Markdown 全文' })
          .constraintSize({ minHeight: this.paneWidth > 600 ? 420 : 330 })
          .fontSize(VType.body).lineHeight('25fp').placeholderColor($r('app.color.subtle'))
          .padding({ top: VSpace.sm, bottom: VSpace.sm, left: 0, right: 0 }).fontColor($r('app.color.ink')).backgroundColor(Color.Transparent)
          .copyOption(this.originPending || this.origin || this.checkingOrigin ? CopyOptions.None : CopyOptions.LocalDevice)
          .maxLength(500000).onChange((v: string) => this.onText(v))
          .onTextSelectionChange((a: number, b: number) => this.onSelection(a, b))
      }
      this.insertBar()
      if (this.insert === 'task') {
        SearchPanel({ kind: 'task', paneWidth: this.paneWidth, choose: (kind: string, id: string, row: Obj) => this.choose(kind, id, row) })
      } else if (this.insert === 'inbox') {
        SearchPanel({ kind: 'inbox', paneWidth: this.paneWidth, choose: (kind: string, id: string, row: Obj) => this.choose(kind, id, row) })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: VSpace.md, right: VSpace.md, top: VSpace.sm, bottom: VSpace.sm })
      .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      .border({ width: 0.5, color: $r('app.color.line') }).shadow(VShadow.card)
      .enabled(!this.action)
  }

  private gutter(): number {
    return this.paneWidth < 340 ? VSpace.sm : VSpace.lg
  }

  build() {
    Column() {
      this.navBar()
      if (this.error) {
        Column() {
          Issue({ message: this.error, retry: () => this.refresh() })
        }.width('100%').padding({ left: this.gutter(), right: this.gutter(), top: VSpace.sm })
      }
      if (str(this.report, 'id')) {
        Scroll() {
          Column({ space: VSpace.md }) {
            this.editor()
            Review({ reportId: this.reportId, revision: this.revision, go: this.go })
          }.width('100%').alignItems(HorizontalAlign.Start)
            .padding({ left: this.gutter(), right: this.gutter(), top: VSpace.md, bottom: VSpace.lg })
        }.width('100%').layoutWeight(1).align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
        Column({ space: VSpace.xs }) {
          Divider().color($r('app.color.line')).strokeWidth(0.5)
          Column({ space: VSpace.sm }) {
            this.status()
            if (!this.conflict) {
              Row({ space: VSpace.sm }) {
                VAction({ label: '填充', mode: 'plain', disabled: !!this.action || this.saving, tap: () => this.run(false) })
                Blank()
                if (this.daily()) {
                  VAction({ label: 'AI 生成记录', mode: 'choice', active: true, disabled: !!this.action || this.saving, tap: () => this.run(true) })
                }
                VAction({ label: '保存', mode: 'primary', disabled: !!this.action || this.saving, tap: () => this.flush() })
              }.width('100%')
            }
          }.width('100%').padding({ left: this.gutter(), right: this.gutter(), top: VSpace.xs, bottom: VSpace.sm })
        }.width('100%').backgroundColor($r('app.color.surface'))
      } else if (!this.error) {
        Column() {
          LoadingProgress().height(34).width(34).color($r('app.color.accent'))
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center)
      }
    }.width('100%').height('100%').constraintSize({ maxWidth: 740 }).backgroundColor($r('app.color.canvas'))
      .keyboardShortcut('s', [ModifierKey.CTRL], () => {
        this.shortcutSave()
      })
  }
}
