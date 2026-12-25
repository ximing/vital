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

export function webUrl(src: string): string {
  const url = src.trim()
  if (/^\/\/[^/]/.test(url)) return 'https:' + url
  return /^https?:\/\/[^\s/]/i.test(url) ? url : ''
}

/** Attachments use only the DTO's signed URL, never a raw /uploads endpoint. */
export function mediaUrl(src: string, assets: Obj[]): string {
  const ref = /\/api\/v1\/uploads\/([^/?#]+)/i.exec(src)
  if (ref === null) return webUrl(src)
  const asset = assets.find((entry: Obj) => entry.attachmentId === ref[1])
  return asset && typeof asset.url === 'string' ? webUrl(asset.url) : ''
}

export function captureInput(title: string, url: string, notes: string, preview: Obj): Obj {
  const name = title.trim()
  if (name === '') throw new Error('请填写标题')
  if (url.trim() !== '' && !webUrl(url)) throw new Error('请输入 HTTP 或 HTTPS 链接')
  const result: Obj = { title: name, source: url.trim() ? 'mobile' : 'manual', originalUrl: webUrl(url) || null }
  if (notes.trim()) {
    result.markdown = notes.trim()
  } else {
    for (const key of ['contentJson', 'extractedText', 'excerpt', 'byline', 'siteName']) {
      if (preview[key] !== undefined) result[key] = preview[key]
    }
  }
  return result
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

function notesIndex(body: string, type: string): number {
  const lines = body.split('\n')
  return lines.findIndex((line) => line.trimEnd() === notesHeading(type))
}

export function notesOf(body: string, type: string): string {
  const start = notesIndex(body, type)
  if (start < 0) return ''
  const lines = body.split('\n').slice(start + 1)
  const end = lines.findIndex((line) => line.startsWith('## '))
  return (end < 0 ? lines : lines.slice(0, end)).join('\n').replace(/^\n+|\n+$/g, '')
}

/** Preserve generated report sections (including weekly insights and goals). */
export function writeNotes(body: string, type: string, notes: string): string {
  const start = notesIndex(body, type)
  const lines = body.split('\n')
  const head = (start < 0 ? body : lines.slice(0, start).join('\n')).replace(/\n+$/g, '')
  const tail = start < 0 ? [] : lines.slice(start + 1)
  const end = tail.findIndex((line) => line.startsWith('## '))
  const value = notes.replace(/\n+$/, '')
  return (head ? head + '\n\n' : '') + notesHeading(type) + '\n' + (value ? '\n' + value + '\n' : '') +
    (end < 0 ? '' : '\n' + tail.slice(end).join('\n'))
}

export function reportPatch(live: Obj, title: string, body: string): Obj | null {
  const patch: Obj = { revision: live.revision }
  if (body !== live.bodyMd) patch.bodyMd = body
  if (title.trim() && title.trim() !== live.title) patch.title = title.trim()
  if (!patch.title && patch.bodyMd === undefined) return null
  return patch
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
}


export interface MarkedText {
  text: string
  link: string
  bold: boolean
  italic: boolean
  strike: boolean
  code: boolean
  underline: boolean
}

export function plainText(text: string): MarkedText {
  return { text: text, link: '', bold: false, italic: false, strike: false, code: false, underline: false }
}

/** Inline subset shared by the editor's formatting controls and the preview. */
export function markedText(text: string): MarkedText[] {
  const parts: MarkedText[] = []
  const markup = /\[([^\]\n]{1,512})\]\((https?:\/\/[^\s)]{1,2048})\)|\*\*([^*\n]+)\*\*|_([^_\n]+)_|~~([^~\n]+)~~|\x60([^\x60\n]+)\x60/g
  let at = 0
  let match = markup.exec(text)
  while (match) {
    if (at < match.index) parts.push(plainText(text.slice(at, match.index)))
    const part = plainText(match[1] || match[3] || match[4] || match[5] || match[6])
    part.link = webUrl(match[2] || '')
    part.bold = Boolean(match[3])
    part.italic = Boolean(match[4])
    part.strike = Boolean(match[5])
    part.code = Boolean(match[6])
    parts.push(part)
    at = markup.lastIndex
    match = markup.exec(text)
  }
  if (at < text.length) parts.push(plainText(text.slice(at)))
  return parts
}

function reportText(lines: ReportLine[], text: string, level: number, kind: string): void {
  if (text.trim()) lines.push({ text: text, level: level, id: '', kind: kind, done: false, gone: false })
}

export function previewLines(body: string, embeds: Obj): ReportLine[] {
  const lines: ReportLine[] = []
  let code = false
  let source = ''
  for (const raw of body.split('\n')) {
    const line = raw.trim()
    if (line.startsWith(String.fromCharCode(96).repeat(3))) {
      if (code) reportText(lines, source.trimEnd(), 0, 'codeBlock')
      code = !code
      source = ''
      continue
    }
    if (code) {
      source += raw + '\n'
      continue
    }
    if (!line) continue
    const heading = /^(#{1,6})\s+/.exec(line)
    const level = heading ? heading[1].length : 0
    const style = line.startsWith('> ') ? 'quote' : ''
    const value = line.replace(/^(#{1,6}|>)\s+/, '').replace(/^[-*]\s+(?=\[\[)/, '').replace(/^[-*]\s+/, '•  ')
    const atom = /!\[([^\]\n]{0,512})\]\(([^)\s]{1,2048})\)|\[\[(task|inbox):([a-f0-9-]+)\]\]/gi
    let at = 0
    let match = atom.exec(value)
    while (match) {
      reportText(lines, value.slice(at, match.index), level, style)
      if (match[2]) {
        const ref = /^\/api\/v1\/uploads\/([a-f0-9-]+)$/i.exec(match[2])
        const id = ref ? ref[1] : mediaUrl(match[2], [])
        if (id) lines.push({ text: match[1], level: 0, id, kind: 'image', done: false, gone: false })
        else reportText(lines, match[1] || '图片不可用', 0, '')
      } else {
        const kind = match[3].toLowerCase()
        const id = match[4]
        const group = embeds[kind === 'task' ? 'tasks' : 'inbox'] as Obj
        const embed = group?.[id] as Obj
        const gone = Boolean(embed?.deletedAt)
        const done = embed?.status === 'done'
        const text = String(embed?.title || (kind === 'task' ? '待办' : '收集箱'))
        lines.push({ text, level: 0, kind, id, done, gone })
      }
      at = atom.lastIndex
      match = atom.exec(value)
    }
    reportText(lines, value.slice(at), level, style)
  }
  if (code) reportText(lines, source.trimEnd(), 0, 'codeBlock')
  return lines
}

export function weeklyExcerpt(body: string, heading: string): string {
  const lines = body.split('\n')
  const start = lines.findIndex((line: string) => line.trim() === '## ' + heading)
  if (start < 0) return ''
  const rest = lines.slice(start + 1)
  const end = rest.findIndex((line: string) => line.startsWith('## '))
  return (end < 0 ? rest : rest.slice(0, end)).join('\n').trim()
}

export interface EditedText {
  value: string
  start: number
  end: number
}

export const formats: string[] = ['加粗', '斜体', '删除线', '行内代码', '小标题', '列表', '编号', '引用', '代码块', '链接']

/** Keep native TextArea selections as UTF-16 offsets, including emoji. */
export function formatSelection(text: string, a: number, b: number, format: number, href: string = ''): EditedText {
  let start = Math.min(text.length, Math.max(0, Math.min(a, b)))
  let end = Math.min(text.length, Math.max(start, Math.max(a, b)))
  const selected = text.slice(start, end)
  const tick = String.fromCharCode(96)
  let open = ['**', '_', '~~', tick][format]
  let close = open
  if (format === 8) {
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
    // A third-level heading stays inside the report's H2 notes section.
    const prefix = ['### ', '- ', '', '> '][format - 4]
    const numbered = format === 6
    const remove = lines.every((line: string) => numbered ? /^\d+\. /.test(line) : line.startsWith(prefix))
    const replacement = lines.map((line: string, i: number) => {
      if (numbered) return (remove ? '' : String(i + 1) + '. ') + line.replace(/^\d+\. /, '')
      return remove ? line.slice(prefix.length) : prefix + line
    }).join('\n')
    return { value: text.slice(0, start) + replacement + text.slice(end), start: start, end: start + replacement.length }
  }
  if (start >= open.length && text.slice(start - open.length, start) === open && text.slice(end, end + close.length) === close) {
    const value = text.slice(0, start - open.length) + selected + text.slice(end + close.length)
    return { value: value, start: start - open.length, end: end - open.length }
  }
  const inside = selected || (format === 9 ? '链接' : '文字')
  const value = text.slice(0, start) + open + inside + close + text.slice(end)
  return { value: value, start: start + open.length, end: start + open.length + inside.length }
}

export function insertPicture(text: string, start: number, end: number, id: string): EditedText {
  const before = text.slice(0, start)
  const sep = !before || before.endsWith('\n') ? '' : '\n'
  const prefix = before + sep + '![图片](/api/v1/uploads/' + id + ')\n'
  return { value: prefix + text.slice(end), start: prefix.length, end: prefix.length }
}
