import type { Obj } from '../../core/Json'

export function dateAtZone(zone: string, date: Date = new Date()): string {
  return new Intl.DateTimeFormat('sv-SE', {
    timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit'
  }).format(date)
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

  payload(): Obj {
    if (!this.name.trim()) throw new Error('请填写日子名称')
    const data: Obj = {
      name: this.name.trim(), note: this.note.trim(), displayMode: this.mode,
      coverPreset: this.cover, coverAttachmentId: this.uploadId || null,
      reminderOffsets: this.reminders, pinned: this.pinned
    }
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

const rateKeys: string[] = ['input', 'output', 'cacheRead', 'cacheWrite']

export class PriceTier {
  start: string = ''
  end: string = ''
  rates: Record<string, string> = {}

  constructor(row: Obj = {}, window: boolean = false) {
    if (window) {
      this.start = String(row['start'] || '00:00')
      this.end = String(row['end'] || '08:00')
    }
    for (const k of rateKeys) {
      this.rates[k] = typeof row[k] === 'number' ? String(row[k]) : ''
    }
  }

  payload(window: boolean): Obj {
    const rates: Obj = {}
    for (const key of rateKeys) {
      const field = this.rates[key].trim()
      if (!field) continue
      const price = Number(field)
      if (!Number.isFinite(price) || price < 0 || price > 1000000) {
        throw new Error('单价应为 0 至 1000000 的数字')
      }
      rates[key] = price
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
    parameters[model] = parseSettings(params, '模型参数')
    this.parameters = JSON.stringify(parameters)
    this.pricing = JSON.stringify(pricing)
  }

  payload(): Obj {
    if (!this.label.trim()) throw new Error('请填写服务商名称')
    if (!this.id && !this.key.trim()) throw new Error('请填写 API Key')
    const ids = this.modelIds()
    if (ids.includes('__proto__')) throw new Error('请检查模型 ID')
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
  const minutes = Number(cap)
  if (!Number.isInteger(minutes) || minutes < 30 || minutes > 1440) throw new Error('每日排程上限为 30 至 1440 分钟')
  out['scheduleDayCapMinutes'] = minutes
  return out
}
