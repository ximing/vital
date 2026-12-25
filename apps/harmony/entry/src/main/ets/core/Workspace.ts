// Keep window geometry independent from navigation. A resize never rewrites the page stack.
export class Page {
  route: string
  id: string
  key: number

  constructor(route: string, id: string = '', key: number = 0) {
    this.route = route
    this.id = id
    this.key = key
  }
}

export const tabs: string[] = ['today', 'todos', 'schedule', 'inbox', 'reports', 'me']
export const titles: Record<string, string> = {
  today: '今天', todos: '待办', schedule: '日程', inbox: '收集', reports: '复盘', me: '我的',
  task: '任务', article: '阅读', capture: '新建收集', report: '复盘内容', search: '搜索',
  threads: '线程', thread: '线程详情', habits: '习惯', days: '日子', energy: '精力',
  memory: '记忆', activity: 'Agent 活动', account: '账号与设备', settings: '偏好与服务'
}

export function navigate(stack: Page[], source: Page, route: string, id: string, seq: number): Page[] {
  const index = stack.findIndex((p: Page) => p.key === source.key)
  if (index < 0 || !Object.hasOwnProperty.call(titles, route)) return stack
  const page = new Page(route, id, seq)
  if (tabs.includes(route)) return stack[0].route === route && stack[0].id === id ? [stack[0]] : [page]
  const match = stack.findIndex((p: Page) => p.route === route && p.id === id)
  if (match >= 0) return stack.slice(0, match + 1)
  return stack.slice(0, index + 1).concat(page)
}

export class PaneLayout {
  rail: number = 0
  main: number
  side: number = 0

  constructor(width: number, detail: boolean) {
    const vp = Number.isFinite(width) && width > 0 ? Math.floor(width) : 360
    this.rail = vp >= 1200 ? 176 : vp >= 712 ? 76 : 0
    const content = vp - this.rail
    this.main = content
    if (content >= 600 && detail) {
      this.main = Math.min(content - 320, Math.max(284, Math.min(472, Math.round(content * 0.42))))
      this.side = content - this.main
    } else if (content >= 600) {
      this.side = Math.max(272, Math.min(390, Math.round(content * 0.35)))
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
