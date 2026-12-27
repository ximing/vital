import type { Obj } from '../../core/Json'

// Keep editable number fields as strings so a temporarily empty input survives a refresh.
export function profileFields(user: Obj): Obj {
  return {
    timezone: String(user['timezone'] || 'Asia/Shanghai'),
    weekStartsOn: user['weekStartsOn'] === 0 ? 0 : 1,
    dailyModelCallLimit: String(user['dailyModelCallLimit'] ?? 100),
    convertArchiveOnComplete: user['convertArchiveOnComplete'] === true
  }
}

function has(record: Obj, key: string): boolean {
  return Object.hasOwnProperty.call(record, key)
}

// On refresh, untouched controls follow the server. A field edited while a previous save
// was in flight stays dirty, even when it was changed back to its original value.
export function mergeFields(previous: Obj, local: Obj, remote: Obj, submitted: Obj = {}): Obj {
  const next: Obj = {}
  const paired = ['quietHoursStart', 'quietHoursEnd']
  const quietChanged = paired.some((key: string) => has(previous, key) && has(local, key) &&
    local[key] !== (has(submitted, key) ? submitted[key] : previous[key]))
  for (const key of Object.keys(remote)) {
    const baseline = has(submitted, key) ? submitted[key] : previous[key]
    const changed = has(previous, key) && has(local, key) && local[key] !== baseline
    next[key] = changed || (quietChanged && paired.includes(key)) ? local[key] : remote[key]
  }
  return next
}

export function changedFields(previous: Obj, local: Obj, field: string = ''): Obj {
  const patch: Obj = {}
  for (const key of Object.keys(previous)) {
    if (field && key !== field) continue
    if (has(local, key) && local[key] !== previous[key]) patch[key] = local[key]
  }
  // Both ends form one setting. Never clear just one end or accidentally restore the other.
  if (has(patch, 'quietHoursStart') || has(patch, 'quietHoursEnd')) {
    patch['quietHoursStart'] = local['quietHoursStart'] || null
    patch['quietHoursEnd'] = local['quietHoursEnd'] || null
  }
  return patch
}

export function validTimezone(zone: string): boolean {
  const trimmed = zone.trim()
  if (!trimmed) return false
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: trimmed })
    return true
  } catch {
    return false
  }
}

export function preferencePayload(changes: Obj): Obj {
  const patch: Obj = {}
  if (has(changes, 'dailyModelCallLimit')) {
    const text = String(changes['dailyModelCallLimit']).trim()
    const limit = Number(text)
    if (!/^\d+$/.test(text) || !Number.isInteger(limit) || limit < 1 || limit > 10000) {
      throw new Error('每日模型调用额度应为 1 至 10000')
    }
    patch['dailyModelCallLimit'] = limit
  }
  if (has(changes, 'timezone')) {
    const zone = String(changes['timezone'] || '').trim()
    if (!zone) throw new Error('请填写所在时区')
    if (!validTimezone(zone)) throw new Error('无效的时区名称，例如 Asia/Shanghai')
    patch['timezone'] = zone
  }
  if (has(changes, 'weekStartsOn')) patch['weekStartsOn'] = changes['weekStartsOn']
  if (has(changes, 'convertArchiveOnComplete')) patch['convertArchiveOnComplete'] = changes['convertArchiveOnComplete']
  return patch
}

// The catalog also exposes a 'providers' array. It lacks routing and must never be shown
// as the account's configured providers while cached account information is being refreshed.
export function configuredModels(value: Obj, fallback: Obj = {}): Obj {
  const routing = value['routing']
  return Array.isArray(value['providers']) && routing !== null && typeof routing === 'object' &&
    !Array.isArray(routing) ? value : fallback
}

// The provider PATCH replaces entire parameter/pricing maps when supplied. Omitting
// untouched maps avoids undoing a change made on another device.
export function providerChanges(before: Obj, after: Obj): Obj {
  const changes: Obj = {}
  for (const key of Object.keys(after)) {
    const map = key === 'modelParameters' || key === 'modelPricing'
    if (map) {
      const prior: Obj = before[key] ? before[key] as Obj : {}
      const next = after[key] as Obj
      if (Object.keys(next).length !== Object.keys(prior).length ||
        Object.keys(next).some((id: string) => JSON.stringify(next[id]) !== JSON.stringify(prior[id]))) {
        changes[key] = next
      }
    } else if (JSON.stringify(before[key]) !== JSON.stringify(after[key])) {
      changes[key] = after[key]
    }
  }
  return changes
}

export function invalidRoutes(routing: Obj, providers: Obj[]): string[] {
  return Object.keys(routing).filter((key: string) => {
    const target = routing[key] as Obj
    if (!target) return false
    const owner = providers.find((item: Obj) => item['id'] === target['providerId'])
    return !owner || !Array.isArray(owner['models']) || !(owner['models'] as string[]).includes(String(target['model']))
  })
}

// PUT replaces all assignments and rejects any stale target. Keep untouched route
// parameters and remove only invalid entries explicitly confirmed by the user.
export function routeUpdate(routing: Obj, remove: string[], key: string, provider: string, model: string): Obj {
  const next: Obj = {}
  for (const field of Object.keys(routing)) {
    if (!remove.includes(field)) next[field] = routing[field]
  }
  if (key) {
    const target: Obj = { providerId: provider, model: model }
    next[key] = model ? target : null
  }
  return next
}

export function inwitSettings(address: string, previous: string, connected: boolean, key: string, topic: string): Obj {
  const next = address.trim()
  const token = key.trim()
  if (!/^https?:\/\/\S+$/i.test(next)) throw new Error('请检查 Inwit 服务地址')
  if (connected && previous !== next && !token) throw new Error('更换服务地址时请重新输入访问令牌')
  if (token && !/^iwt_[A-Za-z0-9_-]{40,}$/.test(token)) throw new Error('请检查 Inwit 访问令牌格式')
  const data: Obj = { baseUrl: next, defaultTopicId: previous === next ? topic || null : null }
  if (token) data['accessKey'] = token
  return data
}
