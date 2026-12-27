// Pure TypeScript helpers for HarmonyOS native entry points:
// desktop shortcuts, Insight Intents, system share, continuation, and foldable hover state.
// Keep free of HarmonyOS Kit imports so unit tests can import directly under Node.

export interface SharedDraft {
  url: string
  text: string
  title: string
}

export interface HoverState {
  active: boolean
  topHeight: number
  creaseHeight: number
  bottomHeight: number
}

export interface NativeAction {
  kind: 'quick' | 'capture' | 'report' | 'energy' | 'today' | 'habits' | 'task' | 'search'
  title?: string
  id?: string
  url?: string
  text?: string
}

const MAX_URL_LENGTH: number = 2048
const MAX_TEXT_LENGTH: number = 10000
const MAX_TITLE_LENGTH: number = 200
const MAX_CONTINUE_BYTES: number = 16384
const MIN_HOVER_PANE_VP: number = 160
// Matches display.FoldStatus.FOLD_STATUS_HALF_FOLDED.
const FOLD_STATUS_HALF_FOLDED: number = 3

const ALLOWED_SHARE_UTDS: string[] = [
  'general.plain-text',
  'general.hyperlink',
  'general.text',
  'general.url',
  'general.html'
]

const SCHEME_PREFIX: RegExp = /^[a-zA-Z][a-zA-Z0-9+.-]*:/
const HTTP_URL_EXACT: RegExp = /^https?:\/\/[^\s<>"'`]+$/i
const HTTP_URL_INLINE: RegExp = /https?:\/\/[A-Za-z0-9\-._~:/?#[\]@!$&'()*+,;=%]+/i
const CONTROL_CHARS: RegExp = /[\u0000-\u001F\u007F]/

export function emptyHover(): HoverState {
  return {
    active: false,
    topHeight: 0,
    creaseHeight: 0,
    bottomHeight: 0
  }
}

export function parseShortcutAction(key: string): NativeAction | null {
  if (typeof key !== 'string') return null
  const normalized = key.trim().toLowerCase()
  let action: NativeAction | null = null
  if (normalized === 'quick') action = { kind: 'quick' }
  else if (normalized === 'capture') action = { kind: 'capture' }
  else if (normalized === 'report') action = { kind: 'report' }
  else if (normalized === 'energy') action = { kind: 'energy' }
  else if (normalized === 'today') action = { kind: 'today' }
  else if (normalized === 'habits') action = { kind: 'habits' }
  else if (normalized === 'search') action = { kind: 'search' }
  return action
}

function readParamString(params: Record<string, Object> | undefined, keys: string[], maxLen: number): string {
  if (!params) return ''
  for (let i = 0; i < keys.length; i++) {
    const val = params[keys[i]]
    if (typeof val === 'string') {
      const trimmed = val.trim()
      if (trimmed) return trimmed.slice(0, maxLen)
    }
  }
  return ''
}

export function parseIntentAction(intentName: string, params?: Record<string, Object>): NativeAction | null {
  if (typeof intentName !== 'string') return null
  const name = intentName.trim()
  if (name === 'CreateTask') {
    const title = readParamString(params, ['title', 'taskTitle', 'content', 'name'], MAX_TITLE_LENGTH)
    const action: NativeAction = title ? { kind: 'quick', title: title } : { kind: 'quick' }
    return action
  }
  if (name === 'ViewToday') {
    const action: NativeAction = { kind: 'today' }
    return action
  }
  if (name === 'OpenReport') {
    const action: NativeAction = { kind: 'report' }
    return action
  }
  if (name === 'LogEnergy') {
    const action: NativeAction = { kind: 'energy' }
    return action
  }
  if (name === 'CheckinHabit') {
    const action: NativeAction = { kind: 'habits' }
    return action
  }
  return null
}

function cleanHttpUrl(candidate: string): string {
  let value = candidate.trim()
  while (value.length > 0 && '.,;:!?)]}>"\''.includes(value[value.length - 1])) {
    value = value.slice(0, value.length - 1)
  }
  if (!value || value.length > MAX_URL_LENGTH || CONTROL_CHARS.test(value)) return ''
  if (!HTTP_URL_EXACT.test(value)) return ''
  const afterScheme = value.replace(/^https?:\/\//i, '')
  const hostPart = afterScheme.split(/[/?#]/)[0]
  if (!hostPart || hostPart.startsWith('.') || hostPart.endsWith('.')) return ''
  return value
}

function isLinkUtd(utd: string): boolean {
  return utd === 'general.hyperlink' || utd === 'general.url'
}

export function parseSharedRecord(
  utd: string,
  content: string,
  title?: string,
  description?: string
): SharedDraft | null {
  const normalizedUtd = typeof utd === 'string' ? utd.trim().toLowerCase() : ''
  if (normalizedUtd && !ALLOWED_SHARE_UTDS.includes(normalizedUtd)) {
    return null
  }
  const rawContent = typeof content === 'string' ? content.trim() : ''
  const rawTitle = typeof title === 'string' ? title.trim().slice(0, MAX_TITLE_LENGTH) : ''
  const rawDesc = typeof description === 'string' ? description.trim().slice(0, MAX_TEXT_LENGTH) : ''
  if (!rawContent && !rawDesc) return null

  let url: string = ''
  let text: string = ''

  if (rawContent) {
    const singleToken = !/\s/.test(rawContent)
    if (singleToken && SCHEME_PREFIX.test(rawContent)) {
      const safeUrl = cleanHttpUrl(rawContent)
      if (!safeUrl) {
        // Reject illegal protocols (e.g. javascript:, file:, data:) and oversized URLs.
        return null
      }
      url = safeUrl
      text = rawDesc
    } else if (isLinkUtd(normalizedUtd)) {
      const match = HTTP_URL_INLINE.exec(rawContent)
      const safeUrl = match ? cleanHttpUrl(match[0]) : ''
      if (!safeUrl) {
        return null
      }
      url = safeUrl
      text = rawDesc || (rawContent !== safeUrl ? rawContent.slice(0, MAX_TEXT_LENGTH) : '')
    } else {
      const match = HTTP_URL_INLINE.exec(rawContent)
      if (match) {
        url = cleanHttpUrl(match[0])
      }
      if (url && rawContent === url) {
        text = rawDesc
      } else {
        const trimmedText = rawContent.slice(0, MAX_TEXT_LENGTH)
        text = rawDesc && !trimmedText.includes(rawDesc)
          ? (trimmedText + '\n' + rawDesc).slice(0, MAX_TEXT_LENGTH)
          : trimmedText
      }
    }
  } else if (rawDesc) {
    if (!/\s/.test(rawDesc) && SCHEME_PREFIX.test(rawDesc)) {
      const safeUrl = cleanHttpUrl(rawDesc)
      if (!safeUrl) return null
      url = safeUrl
    } else {
      const match = HTTP_URL_INLINE.exec(rawDesc)
      if (match) url = cleanHttpUrl(match[0])
      text = url && rawDesc === url ? '' : rawDesc
    }
  }

  if (!url && !text) return null
  const draft: SharedDraft = {
    url: url,
    text: text,
    title: rawTitle
  }
  return draft
}

export function mergeSharedDrafts(records: Array<SharedDraft | null>): SharedDraft | null {
  let url: string = ''
  let title: string = ''
  const texts: string[] = []

  for (let i = 0; i < records.length; i++) {
    const item = records[i]
    if (!item) continue
    if (!url && item.url) {
      const safeUrl = cleanHttpUrl(item.url)
      if (safeUrl) url = safeUrl
    }
    if (!title && item.title) {
      title = item.title.trim().slice(0, MAX_TITLE_LENGTH)
    }
    const piece = item.text ? item.text.trim() : ''
    if (piece && !texts.includes(piece)) {
      texts.push(piece)
    }
  }

  const mergedText = texts.join('\n').slice(0, MAX_TEXT_LENGTH)
  if (!url && !mergedText) return null
  const merged: SharedDraft = {
    url: url,
    text: mergedText,
    title: title
  }
  return merged
}

function utf8ByteLength(value: string): number {
  let bytes = 0
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    if (code < 0x80) {
      bytes += 1
    } else if (code < 0x800) {
      bytes += 2
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < value.length) {
      bytes += 4
      i++
    } else {
      bytes += 3
    }
  }
  return bytes
}

export function parseContinuePayload(raw: Object | undefined): string {
  if (raw === undefined || raw === null) return ''
  let serialized: string = ''
  try {
    if (typeof raw === 'string') {
      const trimmed = raw.trim()
      if (!trimmed || utf8ByteLength(trimmed) > MAX_CONTINUE_BYTES) return ''
      const parsed: Object | null = JSON.parse(trimmed)
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return ''
      serialized = JSON.stringify(parsed)
    } else if (typeof raw === 'object' && !Array.isArray(raw)) {
      serialized = JSON.stringify(raw)
    } else {
      return ''
    }
  } catch {
    return ''
  }
  if (!serialized || utf8ByteLength(serialized) > MAX_CONTINUE_BYTES) return ''
  return serialized
}

export function buildHoverState(
  foldStatus: number,
  creaseTopVp: number,
  creaseHeightVp: number,
  windowHeightVp: number,
  horizontalCrease: boolean
): HoverState {
  if (foldStatus !== FOLD_STATUS_HALF_FOLDED || !horizontalCrease) {
    return emptyHover()
  }
  if (!Number.isFinite(creaseTopVp) || !Number.isFinite(creaseHeightVp) || !Number.isFinite(windowHeightVp)) {
    return emptyHover()
  }
  if (creaseTopVp < 0 || creaseHeightVp < 0 || windowHeightVp <= 0) {
    return emptyHover()
  }
  const topHeight = Math.floor(creaseTopVp)
  const creaseHeight = Math.ceil(creaseHeightVp)
  const bottomHeight = Math.floor(windowHeightVp - creaseTopVp - creaseHeightVp)
  if (topHeight < MIN_HOVER_PANE_VP || bottomHeight < MIN_HOVER_PANE_VP) {
    return emptyHover()
  }
  return {
    active: true,
    topHeight: topHeight,
    creaseHeight: creaseHeight,
    bottomHeight: bottomHeight
  }
}
