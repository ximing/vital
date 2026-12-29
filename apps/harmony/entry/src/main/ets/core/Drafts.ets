import { fileIo as fs } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { readText, removeFile, replaceDraft, replaceText } from './LocalFile'
import { Obj } from './Json'
import { vLog } from './Log'

let directory = ''
let generation = 0
const editors: Set<DraftFile> = new Set()
const writers: Map<string, DraftFile> = new Map()

export function flushDrafts(): void {
  editors.forEach((draft: DraftFile) => draft.flush())
}

function draftPath(tab: string, route: string, id: string): string {
  return directory + '/' + encodeURIComponent(tab) + '-' + route + '-' + encodeURIComponent(id) + '.json'
}

export function hasLocalDraft(tab: string, route: string): boolean {
  if (!directory || (route !== 'task' && route !== 'capture')) return false
  try { return fs.accessSync(draftPath(tab, route, '')) } catch { return false }
}

// App-private files, never AppStorage, continuation Want parameters or a shared
// preferences object. A retained editor cannot write after an account switch.
export function openDrafts(filesDir: string, owner: string): void {
  const next = filesDir + '/drafts-v1-' + encodeURIComponent(owner)
  if (!owner || next === directory) return
  if (directory) closeDrafts(false)
  generation++
  directory = ''
  try {
    if (!fs.accessSync(next)) fs.mkdirSync(next)
    directory = next
  } catch { vLog.warn('Drafts', 'draft directory unavailable') }
}

export function closeDrafts(discard: boolean): void {
  if (!discard) flushDrafts()
  editors.clear()
  writers.clear()
  generation++
  const old = directory
  directory = ''
  if (discard && old) {
    try { fs.rmdirSync(old) } catch { vLog.warn('Drafts', 'draft cleanup failed') }
  }
}

export class DraftFile {
  private epoch: number = -1
  private path: string = ''
  private timer: number = -1
  private pending?: () => Obj | null
  private writing: boolean = false
  private base?: Obj
  private baseBytes?: Uint8Array
  private offered: boolean = false
  private choosing: boolean = false

  open(tab: string, route: string, id: string = ''): void {
    this.close()
    if (!directory || !tab) return
    this.path = draftPath(tab, route, id)
    editors.add(this)
    this.epoch = generation
    this.offered = false
    this.choosing = false
  }

  private live(): boolean {
    return this.epoch === generation && !!this.path
  }

  offer(context: UIContext, restore: (data: Obj) => void): void {
    if (!this.live() || this.offered || this.pending) return
    this.offered = true
    const raw = readText(this.path)
    if (!raw) return
    const path = this.path
    this.choosing = true
    try {
      const data = JSON.parse(raw) as Obj
      context.showAlertDialog({
        title: '恢复上次未保存的输入？',
        message: '草稿仅保存在这台设备。恢复后请核对内容，新增内容仍需手动提交。',
        autoCancel: false,
        primaryButton: { value: '恢复草稿', action: () => {
          if (!this.live() || path !== this.path) return
          this.choosing = false
          try { restore(data) } catch { vLog.warn('Drafts', 'invalid draft') }
        } },
        secondaryButton: { value: '丢弃草稿', action: () => {
          if (!this.live() || path !== this.path) return
          this.choosing = false
          this.discard()
        } },
        cancel: () => { this.choosing = false }
      })
    } catch {
      this.choosing = false
      vLog.warn('Drafts', 'draft recovery unavailable')
    }
  }

  // An immutable report base is identical across many keystrokes. Encode it
  // once per revision and append it to the JSON without rewriting it in JS.
  edit(snapshot: () => Obj | null, base?: Obj): void {
    if (!this.live() || this.choosing) return
    if (base !== this.base) {
      this.base = base
      this.baseBytes = undefined
    }
    writers.set(this.path, this)
    // A caller may reuse the same callback for different edits.
    this.pending = (): Obj | null => snapshot()
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      this.timer = -1
      this.writePending()
    }, 300)
  }

  private chunks(data: Obj): Uint8Array[] {
    const encoder = new util.TextEncoder()
    const value = JSON.stringify(data)
    if (!this.base) return [encoder.encodeInto(value)]
    if (!this.baseBytes) this.baseBytes = encoder.encodeInto('"base":' + JSON.stringify(this.base) + '}')
    const prefix = value === '{}' ? '{' : value.slice(0, -1) + ','
    return [encoder.encodeInto(prefix), this.baseBytes]
  }

  private async writePending(): Promise<void> {
    if (this.writing || !this.live() || !this.pending || writers.get(this.path) !== this) return
    const path = this.path
    const pending = this.pending
    const current = (): boolean => this.live() && this.path === path &&
      this.pending === pending && writers.get(path) === this
    this.writing = true
    try {
      const data = pending()
      if (data) await replaceDraft(path, this.chunks(data), current)
      else removeFile(path)
      if (current()) this.pending = undefined
    } catch {
      // Keep the pending snapshot for the next edit or lifecycle flush.
      if (current()) vLog.warn('Drafts', 'draft write failed')
    } finally {
      this.writing = false
      if (this.pending && this.pending !== pending && this.timer < 0) this.writePending()
    }
  }

  // Before suspension a queued async write may not get another turn. Invalidate
  // it and finish the latest snapshot here only if it is still outstanding.
  flush(): void {
    clearTimeout(this.timer)
    this.timer = -1
    if (!this.pending || !this.live() || writers.get(this.path) !== this) return
    try {
      const data = this.pending()
      if (data && this.base) data.base = this.base
      if (data) replaceText(this.path, JSON.stringify(data))
      else removeFile(this.path)
      this.pending = undefined
    } catch { vLog.warn('Drafts', 'draft write failed') }
  }

  discard(): void {
    clearTimeout(this.timer)
    this.pending = undefined
    if (this.live() && (!writers.has(this.path) || writers.get(this.path) === this)) {
      writers.delete(this.path)
      removeFile(this.path)
    }
  }

  close(): void {
    editors.delete(this)
    this.flush()
    if (writers.get(this.path) === this) writers.delete(this.path)
    this.pending = undefined
    this.base = undefined
    this.baseBytes = undefined
    this.path = ''
    this.epoch = -1
  }
}
