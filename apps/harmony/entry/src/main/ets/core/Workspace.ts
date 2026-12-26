// Keep window geometry independent from navigation. A resize never rewrites the page stack.
export class Page {
  route: string
  id: string
  key: number
  initialTitle: string = ''
  initialList: string = ''
  initialDay: string = ''

  constructor(route: string, id: string = '', key: number = 0) {
    this.route = route
    this.id = id
    this.key = key
  }
}

export const tabs: string[] = ['today', 'todos', 'schedule', 'inbox', 'reports', 'me']
// On handsets the personal space is always reachable from the profile button.
export const bottomTabs: string[] = tabs.slice(0, 5)
export const quickTabs: string[] = ['inbox', 'reports', 'me']
export const titles: Record<string, string> = {
  today: '今天', todos: '待办', schedule: '日程', inbox: '收集', reports: '复盘', me: '我的',
  task: '任务', article: '阅读', capture: '新建收集', report: '复盘内容', search: '搜索',
  threads: '线程', thread: '线程详情', habits: '习惯', days: '日子', energy: '精力',
  memory: '记忆', activity: 'Agent 活动', account: '账号与设备', settings: '偏好与服务'
}

export function navigate(stack: Page[], source: Page, route: string, id: string, seq: number, initialTitle: string = ''): Page[] {
  const index = stack.findIndex((p: Page) => p.key === source.key)
  if (index < 0 || !Object.hasOwnProperty.call(titles, route)) return stack
  const page = new Page(route, id, seq)
  if (route === 'task' && !id) {
    page.initialTitle = initialTitle
    if (['today', 'todos', 'schedule'].includes(source.route)) {
      page.initialList = source.initialList
      page.initialDay = source.initialDay
    }
  }
  if (tabs.includes(route)) return stack[0].route === route && stack[0].id === id ? [stack[0]] : [page]
  const match = stack.findIndex((p: Page) => p.route === route && p.id === id)
  if (match >= 0) return stack.slice(0, match + 1)
  if (source.route === 'capture' && route === 'article' && index > 0) return stack.slice(0, index).concat(page)
  return stack.slice(0, index + 1).concat(page)
}

// Horizontal offsets in the app window, in vp. Never infer the crease from the
// window midpoint. A floating window may cover only part of the inner display.
export class FoldGap {
  left: number = 0
  right: number = 0
  width: number = 0

  constructor(x: number = 0, thickness: number = 0, windowWidth: number = 0) {
    if (x <= 0 || thickness < 0 || x + thickness >= windowWidth) return
    this.left = Math.floor(x) - 4
    this.right = Math.ceil(x + thickness) + 4
    this.width = Math.round(windowWidth)
  }
}

export class PaneLayout {
  rail: number = 0
  main: number
  side: number = 0

  gap: number = 0

  constructor(width: number, detail: boolean, crease: FoldGap = new FoldGap()) {
    const vp = Number.isFinite(width) && width > 0 ? Math.floor(width) : 360
    this.rail = vp >= 1200 ? 196 : vp >= 840 ? 80 : 0
    // Ignore stale display coordinates during rotation or split-screen transitions.
    if (vp >= 600 && Math.abs(crease.width - vp) <= 1 && crease.right > crease.left &&
        crease.left >= 280 && vp - crease.right >= (detail ? 320 : 272)) {
      if (crease.left - this.rail < 280) this.rail = 0
      this.main = crease.left - this.rail
      this.gap = crease.right - crease.left
      this.side = vp - crease.right
      return
    }
    const content = vp - this.rail
    this.main = content
    if (content >= 600 && detail) {
      this.main = Math.min(content - 320, Math.max(288, Math.min(492, Math.round(content * 0.43))))
      this.side = content - this.main
    } else if (content >= 600) {
      this.side = Math.max(272, Math.min(420, Math.round(content * 0.35)))
      this.main = content - this.side
    }
  }

  widthFor(stack: Page[], page: Page): number {
    if (page.key === stack[stack.length - 1].key) return stack.length > 1 && this.side > 0 ? this.side : this.main
    if (this.side > 0 && stack.length > 1 && page.key === stack[stack.length - 2].key) return this.main
    return 0
  }
}

const uuid = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
const link = new RegExp('^vital://(task|day)/(' + uuid + ')$', 'i')
const qr = new RegExp('^vital-login:1:(' + uuid + '):([A-Za-z0-9_-]{20,128})$')

export function pushTarget(uri: string): Page | null {
  if (uri === 'vital://today') return new Page('today')
  const result = link.exec(uri)
  return result ? new Page(result[1].toLowerCase() === 'day' ? 'days' : 'task', result[2]) : null
}

export function qrTicket(value: string): Record<string, string> | null {
  const match = qr.exec(value.trim())
  return match ? { id: match[1], secret: match[2] } : null
}
