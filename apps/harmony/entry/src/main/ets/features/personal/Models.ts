import type { Obj } from '../../core/Json'

function clean(item: Obj, key: string): string {
  const value = item[key]
  return typeof value === 'string' ? value.trim() : ''
}

function proposalPayload(item: Obj): Obj {
  const raw = item['payload']
  return raw !== null && typeof raw === 'object' ? raw as Obj : {}
}

// The caller supplies the title separately, including for a deleted target.
export function proposalBody(item: Obj): string {
  const action = clean(item, 'actionType')
  const fields: Record<string, string> = {
    'task.draft': 'draft', 'report.generate': 'notes', 'outcome.headline': 'headline',
    'outcome.suggestion': 'suggestion', 'outcome.create': 'name',
    'errand.summarize': 'summary', 'errand.organize': 'note'
  }
  const payload = proposalPayload(item)
  let body = ''
  if (action === 'task.decompose') {
    const tasks = payload['subtasks']
    const lines: string[] = []
    if (Array.isArray(tasks)) {
      for (const task of tasks as Obj[]) {
        if (task === null || typeof task !== 'object') continue
        const title = clean(task, 'title')
        if (title) lines.push(String(lines.length + 1) + '. ' + title)
      }
    }
    body = lines.join('\n')
  } else if (action === 'habit.adjust') {
    body = clean(item, 'payloadSummary')
    if (!body && clean(payload, 'outcomeName')) body = '关联到「' + clean(payload, 'outcomeName') + '」'
  } else if (fields[action]) {
    body = clean(payload, fields[action])
  } else {
    body = clean(payload, 'content') || clean(payload, 'hint') || clean(payload, 'name')
  }
  return body || clean(item, 'payloadSummary')
}

// The action ledger also contains deterministic reminders, failures and reused results.
export function proposalNotice(item: Obj): string {
  const type = clean(item, 'actionType')
  const body = proposalBody(item)
  const payload = proposalPayload(item)
  if (!body || payload['ok'] === false || payload['reused'] === true) return ''
  if (type === 'habit.adjust') {
    return clean(payload, 'outcomeName') && body !== clean(payload, 'name') ? 'AI 建议关联，请核对' : ''
  }
  if (type === 'errand.summarize' || type === 'errand.organize') {
    if (payload['ok'] !== true || body === '已按条目归档或打上标签。') return ''
  } else if (!['task.draft', 'task.decompose', 'report.generate', 'outcome.create', 'outcome.headline',
    'outcome.suggestion', 'habit.create', 'habit.nudge'].includes(type)) {
    return ''
  }
  if (type === 'habit.nudge' && !clean(payload, 'hint') && !clean(payload, 'content')) return ''
  return 'AI 生成，请核对内容'
}

// A missing source flag is not evidence of automatic distillation.
export function memoryGenerated(item: Obj): boolean {
  return item['manual'] === false && clean(item, 'content').length > 0
}

export function executionNotice(item: Obj): string {
  if (clean(item, 'status') !== 'succeeded' || !clean(item, 'resultSummary')) return ''
  const capability = clean(item, 'capability')
  if (capability === 'outcome.refresh') return 'AI 辅助整理，请核对内容'
  if (capability === 'task.parse') return 'AI 辅助解析，请核对内容'
  return ''
}

const dateFormatters = new Map<string, Intl.DateTimeFormat>()

function dateFormatter(zone: string): Intl.DateTimeFormat {
  const key = zone || 'UTC'
  let fmt = dateFormatters.get(key)
  if (!fmt) {
    try {
      fmt = new Intl.DateTimeFormat('sv-SE', {
        timeZone: key, year: 'numeric', month: '2-digit', day: '2-digit'
      })
      dateFormatters.set(key, fmt)
    } catch {
      fmt = dateFormatters.get('UTC')
      if (!fmt) {
        fmt = new Intl.DateTimeFormat('sv-SE', {
          timeZone: 'UTC', year: 'numeric', month: '2-digit', day: '2-digit'
        })
        dateFormatters.set('UTC', fmt)
      }
    }
  }
  return fmt
}

export function dateAtZone(zone: string, date: Date = new Date()): string {
  return dateFormatter(zone).format(date)
}

export function formatDuration(value: Object | null | undefined): string {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return ''
  if (value < 1000) return String(Math.round(value)) + 'ms'
  if (value < 60000) {
    const seconds = (value / 1000).toFixed(1).replace(/\.0$/, '')
    return seconds + 's'
  }
  const minutes = Math.floor(value / 60000)
  const rem = Math.round((value % 60000) / 1000)
  if (rem === 60) return String(minutes + 1) + 'm'
  return rem > 0 ? String(minutes) + 'm ' + String(rem) + 's' : String(minutes) + 'm'
}

export function monthStart(month: string, shift: number): string {
  const first = new Date(Date.UTC(Number(month.slice(0, 4)), Number(month.slice(5, 7)) - 1 + shift, 1))
  return first.toISOString().slice(0, 10)
}

export function monthEnd(month: string): string {
  return new Date(Date.parse(monthStart(month, 1)) - 86400000).toISOString().slice(0, 10)
}

// A zero is a blank cell, never a missed check-in.
export function monthCells(month: string, weekStart: number): number[] {
  const offset = (new Date(monthStart(month, 0)).getUTCDay() + 7 - weekStart) % 7
  const cells: number[] = []
  for (let i = 0; i < offset; i++) cells.push(0)
  const last = Number(monthEnd(month).slice(8))
  for (let i = 1; i <= last; i++) cells.push(i)
  return cells
}

export function timeValid(text: string): boolean {
  return /^([01]\d|2[0-3]):[0-5]\d$/.test(text)
}

export function toggleScope(scopes: string[], key: string): string[] {
  if (key === 'all') return ['all']
  const next = scopes.filter((s: string) => s !== key && s !== 'all')
  if (!scopes.includes(key)) next.push(key)
  return next.length > 0 ? next : ['all']
}

export class HabitDraft {
  id: string = ''
  name: string = ''
  kind: string = 'daily'
  count: string = '8'
  start: string = ''
  end: string = ''
  outcome: string = ''

  payload(): Obj {
    if (!this.name.trim()) throw new Error('请填写习惯名称')
    if ((this.start && !timeValid(this.start)) || (this.end && !timeValid(this.end))) {
      throw new Error('请按 09:00 的格式填写时间')
    }
    const data: Obj = { name: this.name.trim() }
    if (!this.id) data['kind'] = this.kind
    if (this.kind === 'count') {
      if (!/^[1-9]\d?$/.test(this.count)) throw new Error('每日目标应为 1 至 99 次')
      data['targetCount'] = Number(this.count)
    }
    if (this.id || this.start) data['windowStart'] = this.start || null
    if (this.id || this.end) data['windowEnd'] = this.end || null
    if (this.id || this.outcome) data['outcomeId'] = this.outcome || null
    return data
  }
}

// Lunar dates late in the year can fall after New Year in the solar calendar.
export function lunarDate(anchor: string, month: number, day: number): string {
  const previous = month >= 11 && Number(anchor.slice(5, 7)) <= 2
  return String(Number(anchor.slice(0, 4)) - (previous ? 1 : 0)) + '-' +
    String(month).padStart(2, '0') + '-' + String(day).padStart(2, '0')
}

export class DayDraft {
  id: string = ''
  name: string = ''
  note: string = ''
  lunar: boolean = false
  date: string = ''
  leap: boolean = false
  yearly: boolean = false
  mode: string = 'auto'
  cover: string = 'mist'
  uploadId: string = ''
  reminders: number[] = []
  pinned: boolean = false
  source: string = 'custom'
  solarDraft: string = ''
  lunarDraft: string = ''
  time: string = ''

  switchCalendar(nextLunar: boolean): void {
    if (nextLunar === this.lunar) return
    if (this.lunar) this.lunarDraft = this.date
    else this.solarDraft = this.date
    this.lunar = nextLunar
    this.date = (this.lunar ? this.lunarDraft : this.solarDraft) || this.date.slice(0, 4) + '-01-01'
  }

  payload(): Obj {
    if (!this.name.trim()) throw new Error('请填写日子名称')
    const data: Obj = {
      name: this.name.trim(), note: this.note.trim(), displayMode: this.mode,
      coverPreset: this.cover, coverAttachmentId: this.uploadId || null,
      reminderOffsets: this.reminders.slice().sort((a: number, b: number) => a - b), pinned: this.pinned
    }
    if (this.time && !timeValid(this.time)) throw new Error('请检查提醒时间')
    if (this.time || this.id) data['timeHm'] = this.time || null
    if (this.source !== 'custom') return data
    data['repeat'] = this.yearly ? 'yearly' : 'none'
    data['calendar'] = this.lunar ? 'lunar' : 'solar'
    if (!/^\d{4}-\d{2}-\d{2}$/.test(this.date)) throw new Error('日期格式应为 YYYY-MM-DD')
    if (this.lunar) {
      const year = Number(this.date.slice(0, 4))
      const month = Number(this.date.slice(5, 7))
      const day = Number(this.date.slice(8))
      if (year < 1900 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 30) {
        throw new Error('请检查农历年月日')
      }
      data['lunarYear'] = year
      data['lunarMonth'] = month
      data['lunarDay'] = day
      data['lunarLeap'] = this.leap
    } else {
      const time = Date.parse(this.date)
      if (!Number.isFinite(time) || new Date(time).toISOString().slice(0, 10) !== this.date) {
        throw new Error('请输入有效的公历日期')
      }
      data['anchorYmd'] = this.date
    }
    return data
  }
}

export function parseSettings(text: string, label: string): Obj {
  if (text.trim() === '') return {}
  try {
    const data = JSON.parse(text) as Obj
    if (data && typeof data === 'object' && !Array.isArray(data)) return data
  } catch (_) {
    // The error message must not echo potentially sensitive values.
  }
  throw new Error(label + '应为 JSON 对象')
}

// Mirror the public model-parameter contract. Never include user-entered values in errors.
export function modelParameters(input: string): Obj {
  const parsed = parseSettings(input, '模型参数')
  if (JSON.stringify(parsed).length > 16384) throw new Error('模型参数不能超过 16 KB')
  const reserved = ['model', 'messages', 'stream', 'stream_options', 'response_format', 'n', 'tools',
    'tool_choice', 'functions', 'function_call', 'api_key', 'apiKey', 'apiBase', 'base_url', 'headers',
    'authorization', '__proto__', 'constructor', 'prototype']
  for (const key of Object.keys(parsed)) {
    const value = parsed[key]
    if (reserved.includes(key)) throw new Error('模型参数包含应用负责设置的字段')
    if (key === 'temperature' || key === 'top_p') {
      const max = key === 'temperature' ? 2 : 1
      if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value > max) {
        throw new Error(key + ' 应在 0 至 ' + max + ' 之间')
      }
    }
    if ((key === 'max_tokens' || key === 'max_completion_tokens') &&
      (typeof value !== 'number' || !Number.isInteger(value) || value <= 0)) {
      throw new Error(key + ' 应为正整数')
    }
    if (key === 'reasoning_effort' && (!clean(parsed, key) || clean(parsed, key).length > 64)) {
      throw new Error('请检查 reasoning_effort')
    }
    if (key === 'thinking' && (!value || typeof value !== 'object' ||
      !['enabled', 'disabled'].includes(clean(value as Obj, 'type')))) {
      throw new Error('thinking.type 应为 enabled 或 disabled')
    }
  }
  if (parsed['max_tokens'] && parsed['max_completion_tokens']) {
    throw new Error('max_tokens 和 max_completion_tokens 只能设置一个')
  }
  return parsed
}

export function catalogMatches(models: Obj[], query: string): Obj[] {
  const search = query.toLowerCase().trim()
  return models.filter((model: Obj) =>
    (clean(model, 'name') + ' ' + clean(model, 'id')).toLowerCase().includes(search))
}

const rateKeys: string[] = ['input', 'output', 'cacheRead', 'cacheWrite']
let priceTierSeq = 0

export function rateError(text: string): string {
  const field = text.trim()
  if (!field) return ''
  const price = Number(field)
  if (!Number.isFinite(price) || price < 0 || price > 1000000) {
    return '单价应为 0 至 1000000 的数字'
  }
  return ''
}

export class PriceTier {
  uid: string = ''
  start: string = ''
  end: string = ''
  rates: Record<string, string> = {}

  constructor(row: Obj = {}, window: boolean = false, uid: string = '') {
    this.uid = uid || 'tier-' + String(++priceTierSeq)
    if (window) {
      this.start = String(row['start'] || '00:00')
      this.end = String(row['end'] || '08:00')
    }
    for (const k of rateKeys) {
      this.rates[k] = typeof row[k] === 'number' ? String(row[k]) : ''
    }
  }

  withRate(key: string, value: string): PriceTier {
    const next = new PriceTier({}, false, this.uid)
    next.start = this.start
    next.end = this.end
    for (const k of rateKeys) {
      next.rates[k] = k === key ? value : (this.rates[k] || '')
    }
    return next
  }

  withTime(field: 'start' | 'end', value: string): PriceTier {
    const next = new PriceTier({}, false, this.uid)
    next.start = field === 'start' ? value : this.start
    next.end = field === 'end' ? value : this.end
    for (const k of rateKeys) {
      next.rates[k] = this.rates[k] || ''
    }
    return next
  }

  payload(window: boolean): Obj {
    const rates: Obj = {}
    for (const key of rateKeys) {
      const field = this.rates[key].trim()
      if (!field) continue
      const err = rateError(field)
      if (err) throw new Error(err)
      rates[key] = Number(field)
    }
    if (window) {
      if (!timeValid(this.start) || !timeValid(this.end) || this.start === this.end) {
        throw new Error('请检查计费时段，起止时间不能相同')
      }
      if (!Object.keys(rates).length) throw new Error('每个计费时段至少要填写一项单价')
      rates['start'] = this.start
      rates['end'] = this.end
    }
    return rates
  }
}

function compactMap(source: Obj, ids: string[]): Obj {
  const result: Obj = {}
  for (const key of ids) {
    if (Object.hasOwnProperty.call(source, key)) result[key] = source[key]
  }
  return result
}

export class ProviderDraft {
  id: string = ''
  kind: string = 'custom'
  label: string = ''
  key: string = ''
  base: string = ''
  models: string = ''
  parameters: string = ''
  pricing: string = ''

  modelIds(): string[] {
    const result: string[] = []
    this.models.split(/[,，\n]/).forEach((item: string) => {
      const value = item.trim()
      if (value && !result.includes(value)) result.push(value)
    })
    return result
  }

  setModel(model: string, params: string, base: PriceTier, windows: PriceTier[]): void {
    if (!this.modelIds().includes(model) || model === '__proto__') throw new Error('请检查模型 ID')
    const parameters = parseSettings(this.parameters, '模型参数')
    const pricing = parseSettings(this.pricing, '计费')
    const rates = base.payload(false)
    if (windows.length > 24) throw new Error('每个模型最多设置 24 个计费时段')
    if (windows.length) rates['windows'] = windows.map((tier: PriceTier) => tier.payload(true))
    if (Object.keys(rates).length) pricing[model] = rates
    else delete pricing[model]
    parameters[model] = modelParameters(params)
    this.parameters = JSON.stringify(parameters)
    this.pricing = JSON.stringify(pricing)
  }

  payload(): Obj {
    if (!this.label.trim()) throw new Error('请填写服务商名称')
    if (!this.id && !this.key.trim()) throw new Error('请填写 API Key')
    const ids = this.modelIds()
    if (ids.includes('__proto__') || ids.some((id: string) => id.length > 128)) {
      throw new Error('请检查模型 ID，每项最多 128 个字符')
    }
    if (this.label.trim().length > 64) throw new Error('服务商名称最多 64 个字符')
    if (ids.length === 0 || ids.length > 50) throw new Error('请选择或填写 1 至 50 个模型')
    const data: Obj = {
      label: this.label.trim(), models: ids,
      modelParameters: compactMap(parseSettings(this.parameters, '模型参数'), ids),
      modelPricing: compactMap(parseSettings(this.pricing, '模型价格'), ids)
    }
    if (this.kind === 'custom') {
      if (!/^https?:\/\/\S+$/i.test(this.base.trim())) throw new Error('请检查自定义 API 地址')
      data['baseUrl'] = this.base.trim()
    }
    if (!this.id) data['providerId'] = this.kind
    if (this.key.trim()) data['apiKey'] = this.key.trim()
    return data
  }
}


// A profile restored from an older session may not contain newer notification fields.
export function notificationDraft(saved: Obj): Obj {
  const draft: Obj = {
    taskRemind: true, taskDue: true, dayRemind: true, agentInsights: true, morningBrief: true,
    meetingPrep: true, weeklyObserve: true, agentErrand: true, scheduleSuggest: true,
    morningBriefTime: '07:30', allDayNotifyTime: '09:00', workHoursStart: '09:00', workHoursEnd: '18:00',
    quietHoursStart: null, quietHoursEnd: null, scheduleDayCapMinutes: 540
  }
  for (const key of Object.keys(draft)) {
    if (Object.hasOwnProperty.call(saved, key)) draft[key] = saved[key]
  }
  return draft
}

export function notificationPayload(draft: Obj, cap: string, timeKeys: string[]): Obj {
  const out: Obj = {}
  for (const key of Object.keys(draft)) out[key] = draft[key]
  for (const key of timeKeys) {
    const time = String(draft[key] || '').trim()
    if (key.startsWith('quietHours') && time === '') {
      out[key] = null
    } else {
      if (!timeValid(time)) throw new Error('请按 09:00 的格式填写通知时间')
      out[key] = time
    }
  }
  if (!!out['quietHoursStart'] !== !!out['quietHoursEnd']) throw new Error('免打扰的起止时间应一起设置或清空')
  if (out['workHoursStart'] && out['workHoursEnd'] && clean(out, 'workHoursStart') >= clean(out, 'workHoursEnd')) {
    throw new Error('工作结束时间应晚于开始时间')
  }
  const minutes = Number(cap)
  if (!Number.isInteger(minutes) || minutes < 30 || minutes > 1440) throw new Error('每日排程上限为 30 至 1440 分钟')
  out['scheduleDayCapMinutes'] = minutes
  return out
}

export function notificationChanges(saved: Obj, changes: Obj, timeKeys: string[]): Obj {
  // Validate against persisted values. A partially typed cap must not block a switch.
  const candidate = notificationDraft(saved)
  for (const key of Object.keys(changes)) candidate[key] = changes[key]
  const normalized = notificationPayload(candidate, String(candidate['scheduleDayCapMinutes']), timeKeys)
  return compactMap(normalized, Object.keys(changes))
}

export function withTime(draft: Obj, key: string, value: string): Obj {
  const next: Obj = {}
  for (const field of Object.keys(draft)) next[field] = draft[field]
  next[key] = value
  if (key === 'quietHoursStart' || key === 'quietHoursEnd') {
    if (!value) {
      next['quietHoursStart'] = null
      next['quietHoursEnd'] = null
    } else {
      if (!next['quietHoursStart']) next['quietHoursStart'] = '22:00'
      if (!next['quietHoursEnd']) next['quietHoursEnd'] = '08:00'
    }
  }
  return next
}

export function preferredSection(entity: string): string {
  if (entity === 'llm') return 'AI 模型'
  if (entity === 'inwit') return 'Inwit'
  if (entity === 'notifications') return '通知'
  return '偏好'
}

// Settings follows Android's device-local midnight. The calendar and task dates
// keep using the account timezone. An explicit zone makes boundary tests portable.
export function executionCount(items: Obj[], zone: string = '', now: Date = new Date()): number {
  if (!zone) {
    const midnight = new Date(now.getTime())
    midnight.setHours(0, 0, 0, 0)
    return items.filter((item: Obj) => Date.parse(clean(item, 'createdAt')) >= midnight.getTime()).length
  }
  const date = dateAtZone(zone, now)
  return items.filter((it: Obj) => {
    const stamp = Date.parse(clean(it, 'createdAt'))
    return Number.isFinite(stamp) && dateAtZone(zone, new Date(stamp)) === date
  }).length
}

export function threadTasks(items: Obj[], group: string): Obj[] {
  const visible = items.filter((item: Obj) => ['todo', 'doing', 'done'].includes(clean(item, 'status')))
  if (group === 'milestone') return visible.filter((item: Obj) => item['isMilestone'] === true)
  if (group === 'done') {
    return visible.filter((item: Obj) => item['status'] === 'done')
      .sort((a: Obj, b: Obj) => clean(b, 'completedAt').localeCompare(clean(a, 'completedAt')))
  }
  return visible.filter((item: Obj) => item['status'] !== 'done')
}

export function threadCandidates(items: Obj[], attached: Obj[], entity: string): Obj[] {
  const ids = new Set<string>(attached.map((item: Obj) => clean(item, 'id')))
  return items.filter((item: Obj) => !!clean(item, 'id') && !ids.has(clean(item, 'id')) &&
    !clean(item, 'deletedAt') && !['converted', 'deleted'].includes(clean(item, 'status')) && clean(item, 'outcomeId') !== entity)
}

function clockTime(minutes: number): string {
  return String(Math.floor(minutes / 60)).padStart(2, '0') + ':' + String(minutes % 60).padStart(2, '0')
}

export class RhythmProfile {
  title: string = '节奏画像'
  text: string = ''

  constructor(content: string) {
    this.text = content.trim()
    const parsed = /^\[rhythm:(peak_hours|low_weekday|task_grain|defer_theme)(?:\s+([^\]]*))?\]\s*([\s\S]+)$/.exec(this.text)
    if (!parsed || !parsed[3].trim()) return
    const titles: Record<string, string> = {
      peak_hours: '高效时段', low_weekday: '低效星期', task_grain: '任务粒度', defer_theme: '推迟主题'
    }
    this.title = titles[parsed[1]]
    this.text = parsed[3].trim()
    const options = parsed[2] || ''
    const start = /(?:^|\s)start=(\d+)/.exec(options)
    const end = /(?:^|\s)end=(\d+)/.exec(options)
    if (start && end && Number(end[1]) > Number(start[1]) && Number(end[1]) <= 1440) {
      this.title += '  ' + clockTime(Number(start[1])) + '–' + clockTime(Number(end[1]))
    }
  }
}

export class HabitCell {
  day: number = 0
  date: string = ''
  done: number = 0
  state: string = 'blank'
  current: boolean = false
  description: string = ''
}

// A refresh may have replaced the row while the PATCH was in flight. Keep its latest
// progress and any other edits, and never recreate a habit removed on another device.
export function habitActivity(items: Obj[], id: string, active: boolean): Obj[] {
  return items.map((row: Obj) => {
    if (row['id'] !== id || row['active'] === active) return row
    const next: Obj = {}
    for (const key of Object.keys(row)) next[key] = row[key]
    next['active'] = active
    return next
  })
}

export function habitTickDelta(items: Obj[], id: string, delta: number): Obj[] {
  return items.map((row: Obj) => {
    if (row['id'] !== id) return row
    const next: Obj = {}
    for (const key of Object.keys(row)) next[key] = row[key]
    next['todayDone'] = Math.max(0, (Number(row['todayDone']) || 0) + delta)
    return next
  })
}

export class CatalogGroup {
  kind: string = ''
  title: string = ''
  items: Obj[] = []
}

const catalogOrder: string[] = ['statutory', 'traditional', 'international']

export function catalogGroups(entries: Obj[], query: string, labels: Record<string, string>): CatalogGroup[] {
  const term = query.trim().toLowerCase()
  const filtered = term ? entries.filter((item: Obj) => clean(item, 'name').toLowerCase().includes(term)) : entries
  const buckets = new Map<string, Obj[]>()
  for (const entry of filtered) {
    const rawKind = clean(entry, 'kind')
    const kind = catalogOrder.includes(rawKind) ? rawKind : 'other'
    const list = buckets.get(kind)
    if (list) list.push(entry)
    else buckets.set(kind, [entry])
  }
  const order = catalogOrder.concat(['other'])
  const groups: CatalogGroup[] = []
  for (const kind of order) {
    const items = buckets.get(kind)
    if (!items || !items.length) continue
    const group = new CatalogGroup()
    group.kind = kind
    group.title = labels[kind] || '其他节日'
    group.items = items
    groups.push(group)
  }
  return groups
}

export function heroDayIds(days: Obj[], max: number = 2): string[] {
  const out: string[] = []
  for (const row of days) {
    const id = clean(row, 'id')
    if (row['pinned'] === true && id) {
      out.push(id)
      if (out.length >= max) break
    }
  }
  return out
}

function copyObj(source: Obj): Obj {
  const next: Obj = {}
  for (const key of Object.keys(source)) next[key] = source[key]
  return next
}

function adjustOutcomeOpenCount(data: Obj, delta: number): Obj {
  const rawOutcome = data['outcome']
  if (!rawOutcome || typeof rawOutcome !== 'object' || delta === 0) return data
  const next = copyObj(data)
  const outcome = copyObj(rawOutcome as Obj)
  outcome['openTaskCount'] = Math.max(0, (Number(outcome['openTaskCount']) || 0) + delta)
  next['outcome'] = outcome
  return next
}

function asObj(item: Obj, key: string): Obj {
  const raw = item[key]
  return raw !== null && typeof raw === 'object' && !Array.isArray(raw) ? raw as Obj : {}
}

function isOpenTask(item: Obj): boolean {
  const status = clean(item, 'status')
  return !item['deletedAt'] && (status === 'todo' || status === 'doing')
}

export function patchThreadTask(data: Obj, id: string, nextStatus: string, nowIso: string = new Date().toISOString()): Obj {
  const rawTasks = data['tasks']
  if (!Array.isArray(rawTasks)) return data
  let delta = 0
  const tasks = (rawTasks as Obj[]).map((item: Obj) => {
    if (clean(item, 'id') !== id) return item
    const wasOpen = isOpenTask(item)
    const willBeDone = nextStatus === 'done'
    const willBeOpen = !item['deletedAt'] && (nextStatus === 'todo' || nextStatus === 'doing')
    if (wasOpen !== willBeOpen) delta = willBeOpen ? 1 : -1
    const copy = copyObj(item)
    copy['status'] = nextStatus
    copy['completedAt'] = willBeDone ? nowIso : null
    if (!willBeDone) copy['completionId'] = ''
    return copy
  })
  const next = copyObj(data)
  next['tasks'] = tasks
  return adjustOutcomeOpenCount(next, delta)
}

export function applyThreadTask(data: Obj, response: Obj): Obj {
  const rawTasks = data['tasks']
  if (!Array.isArray(rawTasks) || !response || typeof response !== 'object') return data
  const nested = asObj(response, 'task')
  const serverTask = clean(nested, 'id') ? nested : response
  const id = clean(serverTask, 'id')
  if (!id) return data
  const completionId = clean(asObj(response, 'undo'), 'completionId') || clean(response, 'completionId')
  let delta = 0
  const tasks = (rawTasks as Obj[]).map((item: Obj) => {
    if (clean(item, 'id') !== id) return item
    const wasOpen = isOpenTask(item)
    const merged = copyObj(item)
    for (const key of Object.keys(serverTask)) merged[key] = serverTask[key]
    const nowOpen = isOpenTask(merged)
    if (nowOpen && !Object.hasOwnProperty.call(serverTask, 'completedAt')) merged['completedAt'] = null
    if (completionId) merged['completionId'] = completionId
    else if (nowOpen && !clean(serverTask, 'completionId')) merged['completionId'] = ''
    if (wasOpen !== nowOpen) delta = nowOpen ? 1 : -1
    return merged
  })
  const next = copyObj(data)
  next['tasks'] = tasks
  return adjustOutcomeOpenCount(next, delta)
}

export function removeThreadTask(data: Obj, id: string): Obj {
  const rawTasks = data['tasks']
  if (!Array.isArray(rawTasks) || !id) return data
  let delta = 0
  const tasks: Obj[] = []
  for (const item of rawTasks as Obj[]) {
    if (clean(item, 'id') === id) {
      if (isOpenTask(item)) delta -= 1
    } else {
      tasks.push(item)
    }
  }
  const next = copyObj(data)
  next['tasks'] = tasks
  return adjustOutcomeOpenCount(next, delta)
}

export function rollbackThreadTask(data: Obj, original: Obj): Obj {
  const rawTasks = data['tasks']
  const id = clean(original, 'id')
  if (!Array.isArray(rawTasks) || !id) return data
  let delta = 0
  const tasks = (rawTasks as Obj[]).map((item: Obj) => {
    if (clean(item, 'id') !== id) return item
    const curOpen = isOpenTask(item)
    const origOpen = isOpenTask(original)
    if (curOpen !== origOpen) delta = origOpen ? 1 : -1
    return original
  })
  const next = copyObj(data)
  next['tasks'] = tasks
  return adjustOutcomeOpenCount(next, delta)
}

export function habitCalendar(month: string, start: number, habit: Obj, checkins: Obj[], now: string,
  zone: string): HabitCell[] {
  const created = Date.parse(clean(habit, 'createdAt'))
  const since = Number.isFinite(created) ? dateAtZone(zone, new Date(created)) : now
  const target = habit['kind'] === 'count' ? Number(habit['targetCount']) || 1 : 1
  const counts = new Map<string, number>()
  for (const check of checkins) counts.set(clean(check, 'date'), Number(check['done']) || 0)
  return monthCells(month, start).map((day: number) => {
    const cell = new HabitCell()
    if (!day) return cell
    cell.day = day
    cell.date = month.slice(0, 8) + String(day).padStart(2, '0')
    cell.current = cell.date === now
    cell.done = counts.get(cell.date) || 0
    if (cell.current) cell.done = Math.max(cell.done, Number(habit['todayDone']) || 0)
    if (cell.done >= target) cell.state = 'complete'
    else if (cell.done > 0) cell.state = 'partial'
    else if (cell.date >= since && cell.date < now) cell.state = 'missed'
    else cell.state = 'empty'
    cell.description = (cell.current ? '今天 ' : '') + cell.date +
      (cell.state === 'missed' ? ' 未打卡' : cell.done > 0 ? ' 已打卡 ' + cell.done + ' 次，目标 ' + target + ' 次' : '')
    return cell
  })
}
