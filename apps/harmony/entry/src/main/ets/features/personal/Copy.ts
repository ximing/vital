export const CATALOG_NAMES: Record<string, string> = {
  statutory: '法定节假日', traditional: '传统节日', international: '国际节日'
}

export const ZONES: string[] = [
  'Asia/Shanghai', 'Asia/Hong_Kong', 'Asia/Tokyo', 'Asia/Singapore', 'UTC',
  'Europe/London', 'America/New_York', 'America/Los_Angeles'
]

export const COVERS: Record<string, string> = {
  mist: '雾', night: '夜', blossom: '花', paper: '纸', lantern: '灯', silk: '绸',
  moon: '月', willow: '柳', river: '江', field: '田', tea: '茶', snow: '雪'
}
export const MODES: Record<string, string> = { auto: '自动', countdown: '倒数', countup: '正计时' }

export const KINDS: Record<string, string> = { preference: '偏好', pattern: '规律', correction: '纠正' }
export const SCOPES: Record<string, string> = {
  all: '全部', headline: '看板', cluster: '聚类', decompose: '拆解', draft: '起草', reflect: '反思',
  distill: '提炼', notify: '提醒', report: '回顾'
}
export const LABELS: Record<string, string> = {
  'outcome.create': '创建线程', 'outcome.headline': '线程状态', 'outcome.suggestion': '线程建议',
  'outcome.refresh': '更新线程', 'outcome.cluster': '整理线程', 'task.decompose': '任务拆解',
  'task.draft': '方案起草', 'task.followup': '推迟追问', 'task.parse': '任务解析', 'report.generate': '日报生成',
  'habit.create': '新增习惯', 'habit.adjust': '调整习惯', 'habit.nudge': '习惯提醒', 'habit.spawn': '习惯任务',
  'errand.summarize': '代办摘要', 'errand.organize': '代办整理', 'errand.propose': '代办提案',
  'memory.distill': '提炼记忆', 'reflect.daily': '每日反思', 'reflect.weekly': '每周洞察',
  'today.layout': '今天页排布', 'notify.scan': '通知检查', 'agent.chat': '对话', 'agent.critic': '结果复核',
  'agent.briefing': '晨报', 'agent.errand': '数字代办', 'agent.observe': '每周洞察',
  pending: '待处理', accepted: '已采纳', edited: '已编辑', dismissed: '已忽略', undone: '已撤销',
  running: '执行中', succeeded: '已完成', failed: '失败', skipped: '已跳过',
  waiting: '等待中', idle: '空闲', due: '已到期', cooldown: '冷却中'
}


export const NOTIFICATIONS: Record<string, string> = {
  taskRemind: '任务提醒', dayRemind: '日子提醒', taskDue: '任务到期', agentInsights: '助手洞察',
  morningBrief: '晨报', meetingPrep: '会前准备', weeklyObserve: '每周观察', agentErrand: '数字代办',
  scheduleSuggest: '推荐日程'
}

export const TIMES: Record<string, string> = {
  morningBriefTime: '晨报', allDayNotifyTime: '全天通知', workHoursStart: '开始工作', workHoursEnd: '结束工作',
  quietHoursStart: '免打扰开始', quietHoursEnd: '免打扰结束'
}

export const ROUTES: Record<string, string> = {
  default: '默认模型', 'task.parse': '任务解析', 'agent.headline': '看板状态', 'agent.cluster': '整理线程',
  'agent.decompose': '任务拆解', 'agent.draft': '方案起草', 'agent.report': '回顾生成', 'agent.reflect': '反思',
  'agent.distill': '记忆提炼', 'agent.notify': '提醒', 'agent.critic': '结果复核', 'agent.chat': '对话',
  'agent.briefing': '晨报', 'agent.observe': '每周观察', 'agent.errand': '数字代办'
}


export const ROUTE_HINTS: Record<string, string> = {
  default: '未单独指定模型的功能会使用这个模型',
  'task.parse': '从自然语言提取任务和日期',
  'agent.headline': '概括线程状态，建议下一步',
  'agent.cluster': '发现相关任务并创建线程',
  'agent.decompose': '将反复推迟的任务拆分成小步骤',
  'agent.draft': '为可委派的任务起草执行方案',
  'agent.report': '根据完成、结转和收集情况生成日报',
  'agent.reflect': '回顾所有线程并更新状态',
  'agent.distill': '从反馈中提炼偏好',
  'agent.notify': '撰写主动提醒',
  'agent.critic': '再次检查生成结果，会额外调用模型',
  'agent.chat': '手动对话不占用后台调用额度',
  'agent.briefing': '每天早晨总结今日要事',
  'agent.observe': '总结一周的趋势和变化',
  'agent.errand': '阅读和整理收集箱条目'
}

export const RATES: Record<string, string> = {
  input: '输入', output: '输出', cacheRead: '读取缓存', cacheWrite: '写入缓存'
}
