import type { Obj } from '../../core/Json'

/** The API omits article bodies on list/sync endpoints. Keep reader state separate. */
export function inboxPage(previous: Obj[], incoming: Obj[]): Obj[] {
  const byId = new Map<string, Obj>()
  for (const item of previous.concat(incoming)) {
    const id = String(item.id)
    if (item.deletedAt) byId.delete(id)
    else byId.set(id, item)
  }
  return Array.from(byId.values()).sort((a, b) =>
    String(b.createdAt).localeCompare(String(a.createdAt)) || String(b.id).localeCompare(String(a.id)))
}

export function matchesInbox(item: Obj, filter: string): boolean {
  if (item.deletedAt) return false
  if (filter === 'all') return item.status !== 'archived'
  return item.status === filter
}

/** Merge incremental /sync/changes inbox rows in memory without refetching loaded pages. */
export function applyInboxDelta(current: Obj[], delta: Obj[], filter: string): Obj[] {
  const byId = new Map<string, Obj>()
  for (const item of current) {
    const id = typeof item.id === 'string' ? item.id : ''
    if (id && matchesInbox(item, filter)) byId.set(id, item)
  }
  for (const incoming of delta) {
    const id = typeof incoming.id === 'string' ? incoming.id : ''
    if (!id) continue
    const existing = byId.get(id)
    const merged: Obj = {}
    if (existing) {
      for (const key of Object.keys(existing)) merged[key] = existing[key]
    }
    for (const key of Object.keys(incoming)) {
      if (incoming[key] !== undefined) merged[key] = incoming[key]
    }
    if (merged.deletedAt || !matchesInbox(merged, filter)) {
      byId.delete(id)
    } else {
      byId.set(id, merged)
    }
  }
  return Array.from(byId.values()).sort((a, b) =>
    String(b.createdAt).localeCompare(String(a.createdAt)) || String(b.id).localeCompare(String(a.id)))
}

export function webUrl(src: string): string {
  const url = src.trim()
  if (/^\/\/[^/]/.test(url)) return 'https:' + url
  if (/^mailto:[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+(?:\?[^\s<>]*)?$/i.test(url)) return url
  return /^https?:\/\/[^\s/]/i.test(url) ? url : ''
}

function httpUrl(src: string): string {
  const url = webUrl(src)
  return /^https?:\/\//i.test(url) ? url : ''
}

/** Attachments use only the DTO's signed URL, never a raw /uploads endpoint. */
export function mediaUrl(src: string, assets: Obj[]): string {
  const ref = /\/api\/v1\/uploads\/([^/?#]+)/i.exec(src)
  if (ref === null) return httpUrl(src)
  const asset = assets.find((entry: Obj) => entry.attachmentId === ref[1])
  return asset && typeof asset.url === 'string' ? httpUrl(asset.url) : ''
}

/** Opening an article marks it read once. In a two-pane layout the user can
 * mark it unread from the still-visible inbox without closing the reader. */
export function articleOpenPatch(opening: boolean, item: Obj, stamp: string): Obj | null {
  return opening && !!item.id && !item.deletedAt && !item.readAt ? { readAt: stamp } : null
}

export function captureSource(source: string): string {
  if (source === 'manual') return '手动记录'
  if (source === 'extension') return '插件收藏'
  if (source === 'wechat') return '微信收藏'
  if (source === 'web') return '网页收藏'
  return source === 'mobile' ? '手机收藏' : '收藏'
}

function notesDocBlocks(notes: string): Obj[] {
  const paragraphs: Obj[] = []
  const chunks = notes.replace(/\r\n?/g, '\n').split(/\n\s*\n/)
  for (const chunk of chunks) {
    const trimmed = chunk.trim()
    if (!trimmed) continue
    const lines = trimmed.split('\n')
    const content: Obj[] = []
    for (let i = 0; i < lines.length; i++) {
      if (i > 0) content.push({ type: 'hardBreak' })
      if (lines[i]) content.push({ type: 'text', text: lines[i] })
    }
    if (content.length) paragraphs.push({ type: 'paragraph', content: content })
  }
  return paragraphs
}

export function captureInput(title: string, url: string, notes: string, preview: Obj): Obj {
  const name = title.trim() || (typeof preview.title === 'string' ? preview.title.trim() : '')
  if (name === '') throw new Error('请填写标题')
  if (url.trim() !== '' && !httpUrl(url)) throw new Error('请输入 HTTP 或 HTTPS 链接')
  const result: Obj = { title: name, source: url.trim() ? 'mobile' : 'manual', originalUrl: httpUrl(url) || null }
  const trimmedNotes = notes.trim()
  const doc = preview.contentJson as Obj | undefined
  const hasDoc = Boolean(doc && typeof doc === 'object' && doc.type === 'doc' && Array.isArray(doc.content))
  if (trimmedNotes && hasDoc) {
    const noteBlocks = notesDocBlocks(trimmedNotes)
    const origContent = (doc as Obj).content as Obj[]
    const mergedContent: Obj[] = noteBlocks.length
      ? (origContent.length
        ? ([{ type: 'blockquote', content: noteBlocks }, { type: 'horizontalRule' }] as Obj[]).concat(origContent)
        : noteBlocks)
      : origContent.slice()
    result.contentJson = { type: 'doc', content: mergedContent }
    if (typeof preview.extractedText === 'string' && preview.extractedText.trim()) {
      result.extractedText = trimmedNotes + '\n\n' + preview.extractedText
    }
    for (const key of ['excerpt', 'byline', 'siteName']) {
      if (preview[key] !== undefined) result[key] = preview[key]
    }
  } else if (trimmedNotes) {
    const extracted = typeof preview.extractedText === 'string' ? preview.extractedText.trim() : ''
    result.markdown = extracted ? trimmedNotes + '\n\n---\n\n' + extracted : trimmedNotes
    for (const key of ['excerpt', 'byline', 'siteName']) {
      if (preview[key] !== undefined) result[key] = preview[key]
    }
  } else {
    for (const key of ['contentJson', 'extractedText', 'excerpt', 'byline', 'siteName']) {
      if (preview[key] !== undefined) result[key] = preview[key]
    }
  }
  return result
}

const dateFormatters = new Map<string, Intl.DateTimeFormat>()

function cachedFormatter(key: string, create: () => Intl.DateTimeFormat): Intl.DateTimeFormat {
  let formatter = dateFormatters.get(key)
  if (!formatter) {
    if (dateFormatters.size > 32) dateFormatters.clear()
    formatter = create()
    dateFormatters.set(key, formatter)
  }
  return formatter
}

export function formatDay(date: Date, timezone: string): string {
  const zone = timezone || 'UTC'
  return cachedFormatter('day|' + zone, () => new Intl.DateTimeFormat('sv-SE', {
    timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit'
  })).format(date)
}

export function formatClock(date: Date, timezone: string): string {
  const zone = timezone || 'UTC'
  return cachedFormatter('clock|' + zone, () => new Intl.DateTimeFormat('en-GB', {
    timeZone: zone, hour: '2-digit', minute: '2-digit', hour12: false
  })).format(date)
}

export function eventTime(iso: string, timezone: string, relative: boolean, now: number = Date.now()): string {
  const date = new Date(iso)
  if (!Number.isFinite(date.getTime())) return ''
  const when = formatDay(date, timezone)
  const today = formatDay(new Date(now), timezone)
  const clock = formatClock(date, timezone)
  const change = Math.round((Date.parse(today) - Date.parse(when)) / 86400000)
  const elapsed = Math.max(0, now - date.getTime())
  if (relative && elapsed < 60000) return '刚刚'
  if (relative && elapsed < 3600000) return Math.floor(elapsed / 60000).toString() + ' 分钟前'
  if (relative && elapsed < 86400000) return Math.floor(elapsed / 3600000).toString() + ' 小时前'
  if (change === 0) return clock
  if (change === 1) return relative ? '昨天 ' + clock : '昨天'
  if (relative && change > 1 && change < 7) return change.toString() + ' 天前'
  return when.slice(0, 4) === today.slice(0, 4) ? when.slice(5, 10) : when
}

/** Preserve API ranking while cursor pages move after an edit. Identical ids
 * from two collections remain distinct. Insertion never accepts a wrong kind. */
export function searchPage(previous: Obj[], incoming: Obj[], filter: string): Obj[] {
  const results = new Map<string, Obj>()
  for (const hit of previous.concat(incoming)) {
    const type = String(hit.type)
    if (filter && type !== filter) continue
    if (!['task', 'inbox', 'report'].includes(type)) continue
    const entry = hit[type] as Obj
    if (!entry || typeof entry.id !== 'string' || !entry.id) continue
    const key = type + ':' + entry.id
    if (entry.deletedAt) results.delete(key)
    else results.set(key, hit)
  }
  return Array.from(results.values())
}

export function heatOpacity(count: number): number {
  if (!Number.isFinite(count) || count <= 0) return 0
  return 0.18 + 0.62 * Math.min(count, 5) / 5
}

export function periodCaption(type: string, start: string, end: string): string {
  if (type === 'monthly') return start.slice(0, 7)
  if (type === 'yearly') return start.slice(0, 4)
  const day = new Date(start + 'T12:00:00Z')
  if (!Number.isFinite(day.getTime())) return start
  if (type !== 'weekly') return start + ' · 周' + '日一二三四五六'.charAt(day.getUTCDay())
  // ISO weeks belong to the year of their Thursday, even around January 1.
  day.setUTCDate(day.getUTCDate() + 3 - (day.getUTCDay() + 6) % 7)
  const year = Date.UTC(day.getUTCFullYear(), 0, 1, 12)
  const week = 1 + Math.floor((day.getTime() - year) / 604800000)
  const last = end > start && Number.isFinite(Date.parse(end)) ? shiftPeriod(end, 'daily', -1) : shiftPeriod(start, 'daily', 6)
  return start.slice(5) + ' – ' + last.slice(5) + ' · W' + week.toString()
}

export const periods: string[] = ['daily', 'weekly', 'monthly', 'yearly']
export const periodNames: string[] = ['日报', '周报', '月报', '年报']

/** Select the next period by its boundary, including leap years and varying month lengths. */
export function shiftPeriod(start: string, type: string, direction: number): string {
  const d = new Date(start + 'T12:00:00Z')
  if (type === 'yearly') d.setUTCFullYear(d.getUTCFullYear() + direction, 0, 1)
  else if (type === 'monthly') d.setUTCMonth(d.getUTCMonth() + direction, 1)
  else d.setUTCDate(d.getUTCDate() + (type === 'weekly' ? 7 : 1) * direction)
  return d.toISOString().slice(0, 10)
}

export function heatmapCells(source: Obj[], grain: string): Obj[] {
  if (grain !== 'day' || !source.length) return source
  const result: Obj[] = []
  const n = (new Date(String(source[0].date) + 'T12:00:00Z').getUTCDay() + 6) % 7
  for (let i = 0; i < n; i++) result.push({})
  return result.concat(source)
}

function notesHeading(type: string): string {
  return type === 'daily' ? '## 记录' : '## 复盘'
}

// Section markers inside fenced examples are user content. Replacing those
// markers as headings can overwrite a weekly insight or duplicate the tail.
function sectionBounds(lines: string[], heading: string): number[] {
  let start = -1
  let fence = ''
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trimEnd()
    if (fence) {
      const end = line.trimStart()
      if (end.startsWith(fence) && end.split(fence[0]).join('') === '') fence = ''
      continue
    }
    const block = /^(\x60{3,}|~{3,})/.exec(line.trimStart())
    if (block) fence = block[1]
    else if (start < 0 && line === heading) start = i
    else if (start >= 0 && /^##(?:\s|$)/.test(line)) return [start, i]
  }
  return [start, lines.length]
}

function sectionText(body: string, heading: string): string {
  const lines = body.split('\n')
  const bounds = sectionBounds(lines, heading)
  if (bounds[0] < 0) return ''
  return lines.slice(bounds[0] + 1, bounds[1]).join('\n').replace(/^(?:\r?\n)+|(?:\r?\n)+$/g, '')
}

export function notesOf(body: string, type: string): string {
  return sectionText(body, notesHeading(type))
}

/** Preserve generated report sections (including weekly insights and goals). */
export function writeNotes(body: string, type: string, notes: string): string {
  const lines = body.split('\n')
  const bounds = sectionBounds(lines, notesHeading(type))
  const head = (bounds[0] < 0 ? body : lines.slice(0, bounds[0]).join('\n')).replace(/[\r\n]+$/, '')
  const value = notes.replace(/[\r\n]+$/, '')
  return (head ? head + '\n\n' : '') + notesHeading(type) + '\n' + (value ? '\n' + value + '\n' : '') +
    (bounds[1] === lines.length ? '' : '\n' + lines.slice(bounds[1]).join('\n'))
}

export function reportPatch(live: Obj, title: string, body: string): Obj | null {
  const patch: Obj = { revision: live.revision }
  if (body !== live.bodyMd) patch.bodyMd = body
  if (title.trim() && title.trim() !== live.title) patch.title = title.trim()
  if (!patch.title && patch.bodyMd === undefined) return null
  return patch
}

export interface ReportMerge {
  title: string
  body: string
  changes: string[]
  overwrites: string[]
}

/** Rebase ONLY the edited fields on a freshly read revision. A notes edit may
 * share a document with regenerated weekly sections or a newly filled list.
 * Full-text edits that cannot be isolated must be explicitly confirmed. */
export function mergeReportDraft(base: Obj, remote: Obj, title: string, body: string): ReportMerge {
  if (!base.id || remote.id !== base.id || remote.type !== base.type ||
    typeof remote.revision !== 'number' || !Number.isInteger(remote.revision) ||
    typeof base.revision !== 'number' || remote.revision < base.revision ||
    typeof remote.title !== 'string' || typeof remote.bodyMd !== 'string') {
    throw new Error('远端复盘版本不完整，请稍后重试')
  }
  const type = String(base.type)
  const initialTitle = String(base.title)
  const localTitle = title.trim() || initialTitle
  const initial = String(base.bodyMd)
  const latest = remote.bodyMd
  const merged: ReportMerge = { title: remote.title, body: latest, changes: [], overwrites: [] }
  if (localTitle !== initialTitle && localTitle !== remote.title) {
    merged.title = localTitle
    merged.changes.push('标题')
    if (remote.title !== initialTitle) merged.overwrites.push('标题')
  }
  if (body === initial || body === latest) return merged

  const oldNotes = notesOf(initial, type)
  const localNotes = notesOf(body, type)
  const newNotes = notesOf(latest, type)
  const notesLabel = type === 'daily' ? '记录段' : '复盘段'
  if (body === writeNotes(initial, type, localNotes)) {
    if (newNotes !== localNotes) {
      merged.body = writeNotes(latest, type, localNotes)
      merged.changes.push(notesLabel)
      if (newNotes !== oldNotes) merged.overwrites.push(notesLabel)
    }
  } else if (latest !== initial && localNotes === oldNotes && latest === writeNotes(initial, type, newNotes)) {
    // The local editor changed other sections while a second device wrote notes.
    merged.body = writeNotes(body, type, newNotes)
    merged.changes.push('记录以外的正文')
  } else {
    merged.body = body
    merged.changes.push('正文')
    if (latest !== initial) merged.overwrites.push('全部正文')
  }
  return merged
}

export function appendToken(body: string, kind: string, id: string): string {
  const token = '[[' + kind + ':' + id + ']]'
  if (body.includes(token)) return body
  const sep = !body || body.endsWith('\n') ? '' : '\n'
  return body + sep + token + '\n'
}

export interface ReportLine {
  text: string
  level: number
  id: string
  kind: string
  done: boolean
  gone: boolean
  indent?: number
  marker?: string
  quoteContinue?: boolean
  quoteFollow?: boolean
  inQuote?: boolean
  inlineGroup?: number
  cells?: string[][]
  cellRuns?: MarkedText[][][]
  align?: string[]
}

export interface TableCellBlock {
  kind: string
  parts: MarkedText[]
  url: string
  attachmentId: string
  imageRatio: number
  label: string
}

function inlineMarksFromNode(node: Obj): Obj[] {
  return Array.isArray(node.marks) ? node.marks as Obj[] : []
}

function childNodesOf(node: Obj): Obj[] {
  return Array.isArray(node.content) ? node.content as Obj[] : []
}

function attrsOf(node: Obj): Obj {
  return node.attrs && typeof node.attrs === 'object' && !Array.isArray(node.attrs) ? node.attrs as Obj : {}
}

function nodeString(node: Obj, key: string, fallback: string = ''): string {
  const value = node[key]
  return typeof value === 'string' ? value : fallback
}

function nodeNumber(node: Obj, key: string, fallback: number = 0): number {
  const value = node[key]
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback
}

function collectCellTextRuns(nodes: Obj[]): MarkedText[] {
  const parts: MarkedText[] = []
  for (const inline of nodes) {
    const text = nodeString(inline, 'type') === 'hardBreak' ? '\n' : nodeString(inline, 'text')
    if (text) parts.push(articleSpan(text, inlineMarksFromNode(inline)))
  }
  return parts
}

function walkTableCell(
  nodes: Obj[],
  assets: Obj[],
  target: TableCellBlock[],
  textAcc: MarkedText[],
  depth: number,
  prefix: string
): void {
  if (depth > 32) return
  const flushText = (): void => {
    if (textAcc.length) {
      target.push({ kind: 'text', parts: textAcc.slice(), url: '', attachmentId: '', imageRatio: 0, label: '' })
      textAcc.length = 0
    }
  }
  let linePrefix = prefix
  for (const node of nodes) {
    const kind = nodeString(node, 'type')
    const content = childNodesOf(node)
    const attrs = attrsOf(node)
    if (kind === 'blockquote') {
      walkTableCell(content, assets, target, textAcc, depth + 1, linePrefix)
    } else if (kind === 'bulletList' || kind === 'orderedList') {
      const start = nodeNumber(attrs, 'start', 1)
      content.forEach((li: Obj, index: number) => {
        const marker = kind === 'orderedList' ? (start + index).toString() + '. ' : '• '
        walkTableCell(childNodesOf(li), assets, target, textAcc, depth + 1, marker)
      })
    } else if (kind === 'image') {
      flushText()
      const src = nodeString(attrs, 'src')
      const w = nodeNumber(attrs, 'width')
      const h = nodeNumber(attrs, 'height')
      target.push({
        kind: 'image',
        parts: [],
        url: mediaUrl(src, assets),
        attachmentId: articleAssetId(src, assets),
        imageRatio: w > 0 && h > 0 ? w / h : 0,
        label: nodeString(attrs, 'alt', '图片')
      })
    } else if (kind === 'video') {
      flushText()
      const src = nodeString(attrs, 'src')
      target.push({
        kind: 'video',
        parts: [],
        url: mediaUrl(src, assets),
        attachmentId: articleAssetId(src, assets),
        imageRatio: 0,
        label: nodeString(attrs, 'alt', '播放视频')
      })
    } else if (kind === 'codeBlock') {
      flushText()
      const codeLines: string[] = []
      for (const inline of content) {
        codeLines.push(nodeString(inline, 'type') === 'hardBreak' ? '\n' : nodeString(inline, 'text'))
      }
      target.push({
        kind: 'codeBlock',
        parts: [plainText(codeLines.join(''))],
        url: '',
        attachmentId: '',
        imageRatio: 0,
        label: ''
      })
    } else if (kind === 'horizontalRule') {
      if (textAcc.length) textAcc.push(plainText('\n'))
      textAcc.push(plainText('—'))
    } else {
      const runs = collectCellTextRuns(content)
      if (runs.length || linePrefix) {
        if (textAcc.length) textAcc.push(plainText('\n'))
        if (linePrefix) textAcc.push(plainText(linePrefix))
        for (const run of runs) textAcc.push(run)
      }
    }
    linePrefix = ''
  }
}

/** Keep images, videos and code blocks structured inside article table cells instead of flattening them to plain text. */
export function extractTableCellBlocks(cellContent: Obj[], assets: Obj[], depth: number = 0): TableCellBlock[] {
  const target: TableCellBlock[] = []
  const textAcc: MarkedText[] = []
  walkTableCell(cellContent, assets, target, textAcc, depth, '')
  if (textAcc.length) {
    target.push({ kind: 'text', parts: textAcc, url: '', attachmentId: '', imageRatio: 0, label: '' })
  }
  return target
}

export function textFingerprint(text: string): string {
  let h1 = 0x811c9dc5
  let h2 = 0x9e3779b9
  for (let i = 0; i < text.length; i++) {
    const ch = text.charCodeAt(i)
    h1 = Math.imul(h1 ^ ch, 0x01000193)
    h2 = Math.imul(h2 ^ (ch + i), 0x85ebca6b)
  }
  return text.length.toString(36) + ':' + (h1 >>> 0).toString(36) + ':' + (h2 >>> 0).toString(36)
}


export interface MarkedText {
  text: string
  link: string
  bold: boolean
  italic: boolean
  strike: boolean
  code: boolean
  underline: boolean
  highlight?: boolean
  script?: string
  reference?: ReportLine
}

export function plainText(text: string): MarkedText {
  return { text: text, link: '', bold: false, italic: false, strike: false, code: false, underline: false }
}

/** ProseMirror marks stack, including marks on a link caption. */
export function articleSpan(text: string, marks: Obj[]): MarkedText {
  const run = plainText(text)
  for (const mark of marks) {
    const type = mark.type
    if (type === 'link') {
      const attrs = mark.attrs as Obj
      if (typeof attrs?.href === 'string') run.link = webUrl(attrs.href)
    } else if (type === 'bold') run.bold = true
    else if (type === 'italic') run.italic = true
    else if (type === 'strike') run.strike = true
    else if (type === 'code') run.code = true
    else if (type === 'underline') run.underline = true
    else if (type === 'highlight') run.highlight = true
    else if (type === 'superscript' || type === 'subscript') run.script = String(type)
  }
  return run
}

/** Only allow a private image retry for an attachment owned by this document. */
export function articleAssetId(src: string, assets: Obj[]): string {
  const ref = /\/api\/v1\/uploads\/([a-f0-9-]+)(?:$|[?#])/i.exec(src)
  if (!ref || !assets.some((item: Obj) => item.attachmentId === ref[1])) return ''
  return ref[1]
}

/** Asset URLs are signed for six hours, independently of article.updatedAt.
 * Refresh in the last hour as a reader can stay open across sleep/resume. */
export function renewArticleAssets(loadedAt: number, now: number = Date.now()): boolean {
  return loadedAt <= 0 || now < loadedAt || now - loadedAt >= 5 * 3600000
}

function decodeEntities(text: string): string {
  if (!text.includes('&')) return text
  return text.replace(/&(amp|lt|gt|quot|#39|nbsp);/g, (_match: string, name: string): string => {
    if (name === 'amp') return '&'
    if (name === 'lt') return '<'
    if (name === 'gt') return '>'
    if (name === 'quot') return '"'
    if (name === '#39') return "'"
    return '\u00A0'
  })
}

function splitBareUrl(raw: string): [string, string] {
  let end = raw.length
  while (end > 0) {
    const ch = raw.charAt(end - 1)
    if (/[.,;:!?'"~*]/.test(ch)) {
      end--
    } else if (ch === ')') {
      const sub = raw.slice(0, end)
      const opens = (sub.match(/\(/g) || []).length
      const closes = (sub.match(/\)/g) || []).length
      if (closes > opens) end--
      else break
    } else {
      break
    }
  }
  return [raw.slice(0, end), raw.slice(end)]
}

interface ScannedUrl {
  url: string
  end: number
}

function scanParenUrl(text: string, openIndex: number, maxLen: number): ScannedUrl | null {
  if (openIndex < 0 || openIndex >= text.length || text.charAt(openIndex) !== '(') return null
  let depth = 1
  const limit = Math.min(text.length, openIndex + 1 + maxLen)
  for (let i = openIndex + 1; i < limit; i++) {
    const ch = text.charAt(i)
    if (/\s/.test(ch)) return null
    if (ch === '(') {
      depth++
      if (depth > 16) return null
    } else if (ch === ')') {
      depth--
      if (depth === 0) {
        return { url: text.slice(openIndex + 1, i), end: i + 1 }
      }
    }
  }
  return null
}

// Match opening and closing delimiters in one pass. Inline code and escaped
// punctuation are leaves, so a literal task token in code cannot trigger an action.
function inlineRuns(text: string, depth: number): MarkedText[] {
  if (depth > 5) return [plainText(decodeEntities(text))]
  const parts: MarkedText[] = []
  const markers: string[] = []
  const openings: number[] = []
  const tokens = /\\([\\*_~\x60[\]()|])|\x60([^\x60\n]+)\x60|\[([^\]\n]{1,512})\]\(|(https?:\/\/[^\s<>[\]"'\u3000-\u303F\uFF00-\uFFEF]{1,2048})|\*{1,3}|_{1,3}|~~/g
  let at = 0
  let token = tokens.exec(text)
  while (token) {
    if (token.index > at) parts.push(plainText(decodeEntities(text.slice(at, token.index))))
    at = tokens.lastIndex
    const mark = token[0]
    if (token[1]) {
      parts.push(plainText(token[1]))
    } else if (token[2]) {
      const literal = plainText(token[2])
      literal.code = true
      parts.push(literal)
    } else if (token[3]) {
      const scanned = scanParenUrl(text, at - 1, 2048)
      const href = scanned ? webUrl(scanned.url) : ''
      if (scanned && href) {
        at = scanned.end
        tokens.lastIndex = at
        for (const part of inlineRuns(token[3], depth + 1)) {
          part.link = href
          parts.push(part)
        }
      } else {
        at = token.index + 1
        tokens.lastIndex = at
        parts.push(plainText('['))
      }
    } else if (token[4]) {
      const pair = splitBareUrl(token[4])
      const candidate = pair[0]
      const tail = pair[1]
      if (tail.length > 0) {
        at -= tail.length
        tokens.lastIndex = at
      }
      const prev = token.index > 0 ? text.charAt(token.index - 1) : ''
      const href = (!prev || !/[A-Za-z0-9]/.test(prev)) ? webUrl(candidate) : ''
      if (href) {
        const bare = plainText(candidate)
        bare.link = href
        parts.push(bare)
      } else {
        parts.push(plainText(decodeEntities(candidate)))
      }
    } else if (mark[0] === '_' && /[A-Za-z0-9]/.test(text.charAt(token.index - 1)) &&
      /[A-Za-z0-9]/.test(text.charAt(at))) {
      parts.push(plainText(mark))
    } else if (markers.length && markers[markers.length - 1] === mark && !/\s/.test(text.charAt(token.index - 1))) {
      markers.pop()
      const start = openings.pop() as number
      parts[start].text = ''
      for (let i = start + 1; i < parts.length; i++) {
        if (mark === '~~') parts[i].strike = true
        else {
          if (mark.length > 1) parts[i].bold = true
          if (mark.length !== 2) parts[i].italic = true
        }
      }
    } else {
      if (markers.length < 12 && !/\s/.test(text.charAt(at))) {
        markers.push(mark)
        openings.push(parts.length)
      }
      parts.push(plainText(mark))
    }
    token = tokens.exec(text)
  }
  if (at < text.length) parts.push(plainText(decodeEntities(text.slice(at))))
  return parts.filter((part: MarkedText) => part.text.length > 0)
}

export function markedText(text: string): MarkedText[] {
  return inlineRuns(text, 0)
}

function tableCells(line: string): string[] {
  const raw = line.trim()
  const cells: string[] = []
  let literal = false
  let start = raw.startsWith('|') ? 1 : 0
  for (let i = start; i < raw.length; i++) {
    if (raw[i] === '\\') i++
    else if (raw.charCodeAt(i) === 96) literal = !literal
    else if (!literal && raw[i] === '|') {
      cells.push(raw.slice(start, i).trim())
      start = i + 1
    }
  }
  if (start < raw.length) cells.push(raw.slice(start).trim())
  return cells
}

function cellContent(cell: string, embeds: Obj): MarkedText[] {
  if (!cell.includes('[[')) return markedText(cell)
  const inline: ReportLine[] = []
  appendInline(inline, cell, embeds, 0, '', 0)
  const values: MarkedText[] = []
  for (const part of inline) {
    if (part.kind === 'task' || part.kind === 'inbox') {
      const prefix = part.kind === 'task' ? (part.done ? '☑ ' : '☐ ') : '↗ '
      const run = plainText(prefix + part.text + (part.gone ? '（已删除）' : ''))
      run.strike = part.done || part.gone
      if (!part.gone) run.reference = part
      values.push(run)
    } else {
      values.push(...markedText(part.text))
    }
  }
  return values
}

function parseTable(source: string[], index: number, result: ReportLine[], embeds: Obj): number {
  if (index + 1 >= source.length || !source[index + 1].includes('|')) return index
  const rules = tableCells(source[index + 1])
  if (!rules.length || rules.length > 64 || !rules.every((cell: string) => /^:?-+:?$/.test(cell))) return index
  const head = tableCells(source[index])
  if (head.length !== rules.length) return index
  const cells: string[][] = [head]
  let cursor = index + 2
  while (cursor < source.length && source[cursor].includes('|')) {
    cells.push(tableCells(source[cursor]).slice(0, head.length))
    cursor++
  }
  const align = rules.map((rule: string) => rule.endsWith(':') ? (rule.startsWith(':') ? 'center' : 'right') : 'left')
  const line: ReportLine = { text: '', level: 0, kind: 'table', id: '', done: false, gone: false, cells, align }
  if (cells.some((row: string[]) => row.some((cell: string) => cell.includes('[[')))) {
    line.cellRuns = cells.map((row: string[]) => row.map((cell: string) => cellContent(cell, embeds)))
  }
  result.push(line)
  return cursor - 1
}

function reportText(lines: ReportLine[], text: string, level: number, kind: string, indent: number = 0, marker: string = ''): void {
  if (!text.trim() && kind !== 'horizontalRule') return
  const line: ReportLine = { text, level, id: '', kind, done: false, gone: false, indent }
  if (marker) line.marker = marker
  lines.push(line)
}

function appendInline(lines: ReportLine[], value: string, embeds: Obj, level: number, style: string, indent: number, marker: string = ''): void {
  const atom = /\\.|(?:\x60[^\x60\n]+\x60)|!\[([^\]\n]{0,512})\]\(|\[\[(task|inbox):([a-f0-9-]+)\]\]/gi
  let at = 0
  let lineMarker = marker
  let match = atom.exec(value)
  while (match) {
    if (match[1] !== undefined) {
      const scanned = scanParenUrl(value, atom.lastIndex - 1, 2048)
      if (scanned && scanned.url.length > 0) {
        const before = value.slice(at, match.index)
        if (before.trim()) {
          reportText(lines, before, level, style, indent, lineMarker)
          lineMarker = ''
        }
        const ref = /^\/api\/v1\/uploads\/([a-f0-9-]+)$/i.exec(scanned.url)
        const id = ref ? ref[1] : mediaUrl(scanned.url, [])
        if (id) lines.push({ text: match[1], level: 0, id, kind: 'image', done: false, gone: false, indent })
        else reportText(lines, match[1] || '图片不可用', 0, '', indent)
        at = scanned.end
        atom.lastIndex = at
      }
    } else if (match[2]) {
      const before = value.slice(at, match.index)
      if (before.trim()) {
        reportText(lines, before, level, style, indent, lineMarker)
        lineMarker = ''
      }
      const kind = match[2].toLowerCase()
      const id = match[3]
      const group = embeds[kind === 'task' ? 'tasks' : 'inbox'] as Obj
      const embed = group?.[id] as Obj
      const gone = Boolean(embed?.deletedAt)
      const done = embed?.status === 'done'
      const text = String(embed?.title || (kind === 'task' ? '待办' : '收集箱'))
      lines.push({ text, level: 0, kind, id, done, gone, indent })
      at = atom.lastIndex
    }
    match = atom.exec(value)
  }
  reportText(lines, value.slice(at), level, style, indent, lineMarker)
}

function markInlineGroups(entries: ReportLine[], nextGroupId: () => number, isQuote: boolean): void {
  let runStart = 0
  while (runStart < entries.length) {
    if (entries[runStart].kind === 'image') {
      runStart++
      continue
    }
    let runEnd = runStart
    let hasEntity = false
    while (runEnd < entries.length && entries[runEnd].kind !== 'image') {
      const kind = entries[runEnd].kind
      if (kind === 'task' || kind === 'inbox') hasEntity = true
      runEnd++
    }
    if (hasEntity && runEnd - runStart >= 2) {
      const groupId = nextGroupId()
      for (let i = runStart; i < runEnd; i++) {
        entries[i].inlineGroup = groupId
        if (isQuote) entries[i].inQuote = true
      }
    }
    runStart = runEnd
  }
}

export function previewLines(body: string, embeds: Obj): ReportLine[] {
  const lines: ReportLine[] = []
  const source = body.replace(/\r\n?/g, '\n').split('\n')
  let fence = ''
  let code = ''
  let canMergePlain = false
  let inQuote = false
  let inlineSeq = 0
  const nextGroup = (): number => {
    inlineSeq++
    return inlineSeq
  }
  for (let i = 0; i < source.length; i++) {
    const raw = source[i]
    const line = raw.trim()
    if (fence) {
      if (line.startsWith(fence) && line.split(fence[0]).join('') === '') {
        reportText(lines, code.trimEnd(), 0, 'codeBlock')
        fence = ''
        code = ''
      } else code += raw + '\n'
      continue
    }
    if (!line) {
      canMergePlain = false
      inQuote = false
      continue
    }
    const match = /^(\x60{3,}|~{3,})/.exec(line)
    if (match) {
      canMergePlain = false
      inQuote = false
      fence = match[1]
      continue
    }
    if (line.includes('|')) {
      const tail = parseTable(source, i, lines, embeds)
      if (tail !== i) {
        canMergePlain = false
        inQuote = false
        i = tail
        continue
      }
    }
    if (/^(-{3,}|\*{3,}|_{3,})$/.test(line)) {
      canMergePlain = false
      inQuote = false
      reportText(lines, '', 0, 'horizontalRule')
      continue
    }
    const quotes = /^(?:>\s*)+/.exec(line)
    const quote = quotes ? quotes[0].replace(/\s/g, '').length : 0
    const depth = raw.slice(0, raw.length - raw.trimStart().length).replace(/\t/g, '    ').length
    const indent = Math.min(5, quote + Math.floor(depth / 2))
    const content = quotes ? line.slice(quotes[0].length) : line
    if (quote && !content) {
      canMergePlain = false
      continue
    }
    const heading = /^(#{1,6})\s+/.exec(content)
    const level = heading ? heading[1].length : 0
    let marker = ''
    let isListItem = false
    let value = content
    if (heading) {
      value = content.slice(heading[0].length).replace(/\s+#+$/, '')
    } else if (/^[-*+]\s+(?=\[\[)/.test(content)) {
      isListItem = true
      value = content.replace(/^[-*+]\s+(?=\[\[)/, '')
    } else {
      const todoOpen = /^[-*+]\s+\[ \]\s+/.exec(content)
      const todoDone = /^[-*+]\s+\[[xX]\]\s+/.exec(content)
      const bullet = /^[-*+]\s+/.exec(content)
      const ordered = /^(\d+)\.\s+/.exec(content)
      if (todoOpen) {
        marker = '☐'
        isListItem = true
        value = content.slice(todoOpen[0].length)
      } else if (todoDone) {
        marker = '☑'
        isListItem = true
        value = content.slice(todoDone[0].length)
      } else if (bullet) {
        marker = '•'
        isListItem = true
        value = content.slice(bullet[0].length)
      } else if (ordered) {
        marker = ordered[1] + '.'
        isListItem = true
        value = content.slice(ordered[0].length)
      }
    }
    if (quote) {
      canMergePlain = false
      const temp: ReportLine[] = []
      appendInline(temp, value, embeds, level, 'quote', indent, marker)
      markInlineGroups(temp, nextGroup, true)
      for (const entry of temp) {
        const entryIsQuote = entry.kind === 'quote' || Boolean(entry.inQuote)
        const prev = lines.length > 0 ? lines[lines.length - 1] : null
        const prevIsQuote = Boolean(prev && (prev.kind === 'quote' || prev.inQuote))
        if (inQuote && prev && prevIsQuote && entryIsQuote &&
          (prev.indent || 0) === (entry.indent || 0) &&
          (prev.inlineGroup === undefined || prev.inlineGroup !== entry.inlineGroup)) {
          prev.quoteContinue = true
          entry.quoteFollow = true
        }
        lines.push(entry)
        inQuote = entryIsQuote
      }
      continue
    }
    inQuote = false
    if (level || isListItem) {
      canMergePlain = false
      const temp: ReportLine[] = []
      appendInline(temp, value, embeds, level, '', indent, marker)
      markInlineGroups(temp, nextGroup, false)
      for (const entry of temp) lines.push(entry)
      continue
    }
    const temp: ReportLine[] = []
    appendInline(temp, value, embeds, 0, '', indent, '')
    if (temp.length === 1 && temp[0].kind === '' && !temp[0].id && temp[0].level === 0 && !temp[0].marker) {
      if (canMergePlain && lines.length > 0) {
        const prev = lines[lines.length - 1]
        if (prev.kind === '' && !prev.id && prev.level === 0 && !prev.marker &&
          prev.inlineGroup === undefined && (prev.indent || 0) === (temp[0].indent || 0)) {
          prev.text = prev.text + '\n' + temp[0].text
        } else {
          lines.push(temp[0])
        }
      } else {
        lines.push(temp[0])
      }
      canMergePlain = true
    } else {
      markInlineGroups(temp, nextGroup, false)
      for (const part of temp) lines.push(part)
      canMergePlain = false
    }
  }
  if (fence) reportText(lines, code.trimEnd(), 0, 'codeBlock')
  return lines
}

export function reportSnippet(body: string, type: string, maxLen: number = 120): string {
  const preferred = notesOf(body, type)
  const raw = preferred || body
  if (!raw.trim()) return ''
  const cleaned = raw
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line: string) => line.trim())
    .filter((line: string) => line.length > 0 && !/^#{1,6}\s/.test(line) && !/^[-*_]{3,}$/.test(line) && !/^[`~]{3,}/.test(line))
    .map((line: string) => line
      .replace(/^>\s*/, '')
      .replace(/^[-*+]\s+\[[ xX]\]\s+/, '')
      .replace(/^[-*+]\s+/, '')
      .replace(/^\d+\.\s+/, '')
      .replace(/!\[[^\]]*\]\([^)]+\)/g, '[图片]')
      .replace(/\[\[task:[a-f0-9-]+\]\]/gi, '[任务]')
      .replace(/\[\[inbox:[a-f0-9-]+\]\]/gi, '[收集]')
      .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
      .replace(/(\*\*|__|~~|`)/g, '')
      .trim())
    .filter((line: string) => line.length > 0)
    .join(' ')
    .replace(/\s+/g, ' ')
    .trim()
  if (cleaned.length <= maxLen) return cleaned
  return cleaned.slice(0, Math.max(1, maxLen - 1)).trimEnd() + '…'
}

export function weeklyExcerpt(body: string, heading: string): string {
  return sectionText(body, '## ' + heading).trim()
}


// The report DTO has editable Markdown, not an authorship flag. Only use
// report.generate actions for the open report. A new revision could equally
// be a manual edit from another device.
export function generatedDailyNotes(items: Obj[], reportId: string): string[] {
  const values: string[] = []
  if (!reportId) return values
  for (const action of items) {
    if (action.actionType !== 'report.generate' || action.targetType !== 'report' ||
      action.targetId !== reportId || !action.payload || typeof action.payload !== 'object' ||
      Array.isArray(action.payload)) continue
    const value = (action.payload as Obj).notes
    if (typeof value !== 'string') continue
    const text = value.replace(/\r\n/g, '\n').trim()
    if (text && !values.includes(text)) values.push(text)
  }
  return values
}

export function dailyOrigin(notes: string, versions: string[]): string {
  if (!versions.length) return ''
  const text = notes.replace(/\r\n/g, '\n').trim()
  if (!text) return ''
  if (versions.includes(text)) return 'generated'
  // Keep the notice scoped when a user adds their own paragraph. Do not infer
  // authorship from a title, a changed revision or an approximate text match.
  const paragraphs = text.split(/\n\s*\n/)
  for (const original of versions) {
    if (original.length >= 12 && text.includes(original)) return 'mixed'
    if (original.split(/\n\s*\n/).some((paragraph: string) =>
      paragraph.length >= 12 && paragraphs.includes(paragraph))) return 'mixed'
  }
  return ''
}

export function reportNotice(origin: string): string {
  if (origin === 'generated') return '「记录」由 AI 生成，请核对任务和日期。'
  if (origin === 'mixed') return '「记录」含 AI 生成内容，请核对后使用。'
  // Weekly observations may use a rule-only fallback. No per-section
  // provenance is returned, so never assert that a person used the model.
  if (origin === 'weekly') return '系统洞察可能包含 AI 生成内容，请核对本周记录。'
  return ''
}

export interface ReportPreviewPart {
  text: string
  attributed: boolean
}

// Leave ordinary section text selectable in preview, even when one section
// needs the marked copy button. The Markdown state is split only at true H2s.
export function reportPreviewParts(body: string, origin: string): ReportPreviewPart[] {
  if (!reportNotice(origin)) return [{ text: body, attributed: false }]
  const lines = body.split('\n')
  const bounds = sectionBounds(lines, origin === 'weekly' ? '## 洞察' : '## 记录')
  if (bounds[0] < 0) return [{ text: body, attributed: false }]
  const parts: ReportPreviewPart[] = []
  if (bounds[0]) parts.push({ text: lines.slice(0, bounds[0]).join('\n'), attributed: false })
  parts.push({ text: lines.slice(bounds[0], bounds[1]).join('\n'), attributed: true })
  if (bounds[1] < lines.length) parts.push({ text: lines.slice(bounds[1]).join('\n'), attributed: false })
  return parts
}

// Add the disclosure only to the copied section. The original Markdown,
// revision and adjacent user-authored sections must stay unchanged.
export function reportClipboard(body: string, origin: string): string {
  const notice = reportNotice(origin)
  if (!notice) return body
  const lines = body.split('\n')
  const bounds = sectionBounds(lines, origin === 'weekly' ? '## 洞察' : '## 记录')
  if (bounds[0] < 0) return body
  const section = lines.slice(bounds[0] + 1, bounds[1]).join('\n').trim()
  const marker = '> ' + notice
  if (!section || section.startsWith(marker)) return body
  lines.splice(bounds[0] + 1, 0, '', marker, '')
  return lines.join('\n')
}

export interface EditedText {
  value: string
  start: number
  end: number
}

/** Only hydrate embedded task/inbox labels while a local draft is in progress.
 * API revisions, not the global report watermark, indicate an actual conflict. */
export function reportRefreshMode(previous: Obj | null, next: Obj | null, hasReport: boolean, dirty: boolean): string {
  if (!hasReport) return 'full'
  if (!next) return 'hold'
  const changed = !previous || previous.tasksMaxUpdatedAt !== next.tasksMaxUpdatedAt ||
    previous.inboxMaxUpdatedAt !== next.inboxMaxUpdatedAt || previous.reportsMaxUpdatedAt !== next.reportsMaxUpdatedAt
  if (!changed) return 'hold'
  return dirty ? 'embeds' : 'full'
}

/** A response only contains tokens from the last persisted revision. Keep labels
 * for references inserted while an embeds GET or a save was in flight. */
export function draftEmbeds(remote: Obj, current: Obj, body: string): Obj {
  const result: Obj = {}
  for (const key of ['tasks', 'inbox']) {
    const kind = key === 'tasks' ? 'task' : 'inbox'
    const saved = (remote[key] || {}) as Obj
    const draft = (current[key] || {}) as Obj
    const merged: Obj = {}
    for (const id of Object.keys(saved)) merged[id] = saved[id]
    for (const id of Object.keys(draft)) {
      if (merged[id] === undefined && body.includes('[[' + kind + ':' + id + ']]')) merged[id] = draft[id]
    }
    result[key] = merged
  }
  return result
}

export function insertEntity(text: string, start: number, end: number, kind: string, id: string): EditedText {
  const token = '[[' + kind + ':' + id + ']]'
  const a = Math.max(0, Math.min(start, end, text.length))
  const b = Math.max(0, Math.min(Math.max(start, end), text.length))
  if ((kind !== 'task' && kind !== 'inbox') || !/^[a-f0-9-]+$/i.test(id)) return { value: text, start: a, end: b }
  const position = text.indexOf(token)
  if (position >= 0) return { value: text, start: position, end: position + token.length }
  const before = text.slice(0, a)
  const after = text.slice(b)
  const inserted = (before && !before.endsWith('\n') ? '\n' : '') + token + (after.startsWith('\n') ? '' : '\n')
  const caret = a + inserted.length
  return { value: before + inserted + after, start: caret, end: caret }
}

export const formats: string[] = ['加粗', '斜体', '删除线', '行内代码', '三级标题', '列表', '编号', '引用', '代码块', '链接', '二级标题']

/** Keep native TextArea selections as UTF-16 offsets, including emoji. */
export function formatSelection(text: string, a: number, b: number, format: number, href: string = ''): EditedText {
  let start = Math.min(text.length, Math.max(0, Math.min(a, b)))
  let end = Math.min(text.length, Math.max(start, Math.max(a, b)))
  const selected = text.slice(start, end)
  const tick = String.fromCharCode(96)
  let open = ['**', '_', '~~', tick][format]
  let close = open
  if (format === 8) {
    if (selected.startsWith(tick.repeat(3)) && selected.endsWith(tick.repeat(3)) && selected.length >= 6) {
      const inside = selected.slice(3, -3).replace(/^\n|\n$/g, '')
      return { value: text.slice(0, start) + inside + text.slice(end), start, end: start + inside.length }
    }
    open = tick.repeat(3) + '\n'
    close = '\n' + tick.repeat(3)
  } else if (format === 9) {
    if (!webUrl(href)) return { value: text, start: start, end: end }
    open = '['
    close = '](' + webUrl(href) + ')'
  } else if (format >= 4) {
    start = start > 0 ? text.lastIndexOf('\n', start - 1) + 1 : 0
    const stop = text.indexOf('\n', end)
    end = stop < 0 ? text.length : stop
    const lines = text.slice(start, end).split('\n')
    if (format === 4 || format === 10) {
      const hash = format === 4 ? '### ' : '## '
      const replacement = lines.map((line: string) => line.startsWith(hash) ? line.slice(hash.length) :
        hash + line.replace(/^#{1,6} /, '')).join('\n')
      return { value: text.slice(0, start) + replacement + text.slice(end), start, end: start + replacement.length }
    }
    const prefix = ['### ', '- ', '', '> '][format - 4]
    const numbered = format === 6
    const remove = lines.every((line: string) => /^\d+\. /.test(line))
    const replacement = lines.map((line: string, i: number) => {
      if (numbered) return (remove ? '' : String(i + 1) + '. ') + line.replace(/^\d+\. /, '')
      return line.startsWith(prefix) ? line.slice(prefix.length) : prefix + line
    }).join('\n')
    return { value: text.slice(0, start) + replacement + text.slice(end), start: start, end: start + replacement.length }
  }
  if (start >= open.length && text.slice(start - open.length, start) === open && text.slice(end, end + close.length) === close) {
    const value = text.slice(0, start - open.length) + selected + text.slice(end + close.length)
    return { value: value, start: start - open.length, end: end - open.length }
  }
  const inside = selected || (format === 9 ? '链接' : format === 8 ? '' : '文字')
  const value = text.slice(0, start) + open + inside + close + text.slice(end)
  return { value: value, start: start + open.length, end: start + open.length + inside.length }
}

export function insertPicture(text: string, start: number, end: number, id: string): EditedText {
  const before = text.slice(0, start)
  const sep = !before || before.endsWith('\n') ? '' : '\n'
  const prefix = before + sep + '![图片](/api/v1/uploads/' + id + ')\n'
  return { value: prefix + text.slice(end), start: prefix.length, end: prefix.length }
}
