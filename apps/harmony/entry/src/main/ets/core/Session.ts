import type { Obj } from './Json'

export class ApiError extends Error {
  status: number
  code: string
  details: Obj

  constructor(status: number, code: string, message: string, details: Obj = {}) {
    super(message)
    this.status = status
    this.code = code
    this.details = details
  }
}

export type Transport = (method: string, path: string, token: string, body?: Obj) => Promise<Obj>

export interface Vault {
  read(): string
  write(refresh: string): void
  clear(): void
}

const ERROR_MESSAGES: Record<string, string> = {
  INVALID_CREDENTIALS: '邮箱或密码不正确，请检查后重试',
  EMAIL_TAKEN: '该邮箱已被注册',
  INVALID_TOKEN: '登录状态已失效，请重新登录',
  FORBIDDEN: '没有权限执行此操作',
  NOT_FOUND: '未找到对应内容，可能已被删除',
  RATE_LIMITED: '操作过于频繁，请稍后再试',
  VALIDATION_ERROR: '输入内容格式有误，请检查后重试',
  TASK_VERSION_CONFLICT: '任务已在其他设备更新，请刷新后重试',
  REPORT_REVISION_CONFLICT: '报告已在其他设备更新，请刷新后重试',
  NETWORK_ERROR: '无法连接 Vital，请检查网络后重试'
}

function hasChinese(text: string): boolean {
  return /[\u4e00-\u9fff]/.test(text)
}

export function errorMessage(code: string, raw: string, status: number): string {
  const trimmed = raw.trim()
  if (trimmed && hasChinese(trimmed)) return trimmed
  const mapped = ERROR_MESSAGES[code]
  if (mapped) return mapped
  if (trimmed) return trimmed
  return '请求失败（' + status + '）'
}

function matchPrefix(path: string, prefixes: string[]): boolean {
  for (const prefix of prefixes) {
    if (path.startsWith(prefix)) return true
  }
  return false
}

export function changeScope(path: string): string {
  const clean = path.split('?')[0]
  if (clean.startsWith('/inbox/') && clean.endsWith('/convert')) return 'inbox+tasks'
  if (matchPrefix(clean, ['/auth', '/llm', '/integrations/inwit', '/inwit', '/notification-channels', '/agent/memory', '/memories'])) {
    return 'personal'
  }
  if (matchPrefix(clean, ['/tasks', '/lists', '/tags', '/habits', '/days', '/energy', '/outcomes', '/agent', '/today'])) {
    return 'tasks'
  }
  if (matchPrefix(clean, ['/inbox'])) return 'inbox'
  if (matchPrefix(clean, ['/reports'])) return 'reports'
  return 'all'
}

export function parseResponse(status: number, text: string): Obj {
  let data: Obj = {}
  if (text.length > 0) {
    try {
      const decoded: Object | null = JSON.parse(text)
      if (Array.isArray(decoded)) data = { items: decoded }
      else if (decoded !== null && typeof decoded === 'object') data = decoded as Obj
      else data = { value: decoded }
    } catch {
      if (status >= 200 && status < 300) throw new ApiError(0, 'INVALID_RESPONSE', '服务返回了无法解析的内容')
    }
  }
  if (status >= 200 && status < 300) return data
  const error = data.error as Obj | undefined
  const code = typeof error?.code === 'string' ? error.code : 'HTTP_' + status
  const rawMessage = typeof error?.message === 'string' ? error.message : ''
  const message = errorMessage(code, rawMessage, status)
  throw new ApiError(status, code, message, (error?.details as Obj) ?? {})
}

export class Session {
  user: Obj = {}
  private changeSlot: (scope?: string) => void = () => {}
  private expiredSlot: (manual?: boolean) => void = () => {}
  private changeListeners: Set<(scope?: string) => void> = new Set()
  private expiredListeners: Set<(manual?: boolean) => void> = new Set()
  private access: string = ''
  private refresh: string = ''
  private generation: number = 0
  private renewing: Promise<void> | null = null
  private send: Transport
  private vault: Vault

  constructor(send: Transport, vault: Vault) {
    this.send = send
    this.vault = vault
  }

  get onChange(): (scope?: string) => void {
    return (scope?: string) => {
      this.notifyChange(scope)
    }
  }

  set onChange(fn: (scope?: string) => void) {
    this.changeSlot = fn
  }

  get onExpired(): (manual?: boolean) => void {
    return (manual?: boolean) => {
      this.notifyExpired(manual)
    }
  }

  set onExpired(fn: (manual?: boolean) => void) {
    this.expiredSlot = fn
  }

  addChangeListener(fn: (scope?: string) => void): () => void {
    this.changeListeners.add(fn)
    return () => {
      this.changeListeners.delete(fn)
    }
  }

  addExpiredListener(fn: (manual?: boolean) => void): () => void {
    this.expiredListeners.add(fn)
    return () => {
      this.expiredListeners.delete(fn)
    }
  }

  private notifyChange(scope?: string): void {
    this.changeSlot(scope)
    this.changeListeners.forEach((listener: (s?: string) => void) => {
      try { listener(scope) } catch {}
    })
  }

  private notifyExpired(manual?: boolean): void {
    this.expiredSlot(manual)
    this.expiredListeners.forEach((listener: (m?: boolean) => void) => {
      try { listener(manual) } catch {}
    })
  }

  // The refresh token is the only persisted field. Never persist passwords or signed URLs.
  async restore(): Promise<boolean> {
    this.refresh = this.vault.read()
    if (!this.refresh) return false
    await this.renew(this.generation)
    return true
  }

  async exchangeSignIn(code: string, verifier: string): Promise<void> {
    const epoch = ++this.generation
    const body: Obj = { code: code, verifier: verifier }
    this.accept(epoch, await this.send('POST', '/auth/oidc/mobile-exchange', '', body))
  }

  async authenticate(email: string, password: string, displayName: string | null): Promise<void> {
    const epoch = ++this.generation
    const input: Obj = { email: email.trim().toLowerCase(), password: password }
    if (displayName !== null) input.displayName = displayName.trim()
    const path = displayName === null ? '/auth/login' : '/auth/register'
    this.accept(epoch, await this.send('POST', path, '', input))
  }

  private assertLive(epoch: number): void {
    if (epoch !== this.generation) throw new ApiError(401, 'SESSION_CHANGED', '账号已切换')
  }

  private accept(epoch: number, response: Obj): void {
    this.assertLive(epoch)
    const user = response.user as Obj
    const tokens = response.tokens as Obj
    if (!user || typeof user.id !== 'string' || !tokens ||
        typeof tokens.accessToken !== 'string' || !tokens.accessToken ||
        typeof tokens.refreshToken !== 'string' || !tokens.refreshToken) {
      throw new ApiError(0, 'INVALID_RESPONSE', '登录信息不完整，请重试')
    }
    this.vault.write(tokens.refreshToken)
    this.access = tokens.accessToken
    this.refresh = tokens.refreshToken
    this.user = user
  }

  hello(): string {
    return this.access ? JSON.stringify({ type: 'hello', token: this.access }) : ''
  }

  private invalidate(manual: boolean = false): void {
    this.generation++
    this.renewing = null
    this.access = ''
    this.refresh = ''
    this.user = {}
    try {
      this.vault.clear()
    } finally {
      this.onExpired(manual)
    }
  }

  async logout(): Promise<void> {
    const previous = this.refresh
    try {
      this.invalidate(true)
    } finally {
      // Still revoke the server session when secure storage reports a local error.
      if (previous) {
        try {
          await this.send('POST', '/auth/logout', '', { refreshToken: previous })
        } catch {
          // Revocation is best effort when offline.
        }
      }
    }
  }

  private async renew(epoch: number): Promise<void> {
    if (this.renewing) return this.renewing
    this.renewing = this.send('POST', '/auth/refresh', '', { refreshToken: this.refresh })
      .then((res: Obj) => this.accept(epoch, res))
      .catch((error: Error) => {
        if (epoch === this.generation && error instanceof ApiError && error.status === 401) this.invalidate()
        throw error
      }).finally(() => {
        if (epoch === this.generation) this.renewing = null
      })
    return this.renewing
  }

  async request(method: string, path: string, body?: Obj): Promise<Obj> {
    if (!this.access) throw new ApiError(401, 'INVALID_TOKEN', '请重新登录')
    const epoch = this.generation
    const original = this.access
    let result: Obj
    try {
      result = await this.send(method, path, original, body)
    } catch (error) {
      this.assertLive(epoch)
      if (!(error instanceof ApiError) || error.status !== 401) throw error
      // A late 401 may arrive after a different request already rotated the token.
      if (this.access === original) await this.renew(epoch)
      // Logout or account changes during refresh cancel the replay.
      this.assertLive(epoch)
      try {
        result = await this.send(method, path, this.access, body)
      } catch (again) {
        if (epoch === this.generation && again instanceof ApiError && again.status === 401) this.invalidate()
        throw again
      }
    }
    this.assertLive(epoch)
    if ((path === '/auth/me' || path === '/auth/onboarding') && typeof result.id === 'string') {
      this.user = result
    }
    // The public model catalog also has a 'providers' list. Only settings writes
    // return the account's own provider list and routing table.
    if (method !== 'GET' && (path === '/llm/routing' || path.startsWith('/llm/providers')) &&
      !path.endsWith('/test') && Array.isArray(result.providers) && result.routing &&
      typeof result.routing === 'object' && !Array.isArray(result.routing)) {
      this.user.llm = result
    }
    // POST search and device registration are not workspace edits. Avoid refresh loops.
    if (method !== 'GET' && !path.startsWith('/search') && !path.startsWith('/uploads') &&
        !path.startsWith('/push-devices') && !path.startsWith('/auth/qr') &&
        !path.startsWith('/today/layout') && path !== '/tasks/device-calendar') this.onChange(changeScope(path))
    return result
  }

  get(path: string): Promise<Obj> { return this.request('GET', path) }
  post(path: string, body?: Obj): Promise<Obj> { return this.request('POST', path, body) }
  patch(path: string, body?: Obj): Promise<Obj> { return this.request('PATCH', path, body) }
  put(path: string, body?: Obj): Promise<Obj> { return this.request('PUT', path, body) }
  del(path: string): Promise<Obj> { return this.request('DELETE', path) }
}
