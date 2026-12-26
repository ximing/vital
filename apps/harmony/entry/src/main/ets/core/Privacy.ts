export const PRIVACY_VERSION: string = '2026-12-26.1'
export const PRIVACY_DATE: string = '2026 年 12 月 26 日'
export const SUPPORT_EMAIL: string = 'morningxm@hotmail.com'
export const PRIVACY_URL: string = 'https://vital.aimo.plus/harmony-privacy.html'

export class PrivacySection {
  title: string
  text: string

  constructor(title: string, text: string) {
    this.title = title
    this.text = text
  }
}

export const PRIVACY_SECTIONS: PrivacySection[] = [
  new PrivacySection('适用范围',
    '席铭提供并运营 Vital 鸿蒙版。Vital 帮助你整理任务、日程与个人记录。你可以在联网前阅读本政策。登录后，Vital 通过网络在你的设备间同步内容。可选权限可单独拒绝，不影响与其无关的功能。'),
  new PrivacySection('账号与同步',
    '注册和登录需要邮箱、密码，注册时还需填写昵称。服务端保存密码摘要用于身份校验。在 Vital 正式服务注册时，Aimo 统一账号服务（super-agent-auth.aimo.plus）也会处理邮箱、昵称、账号标识和密码摘要，用于建立登录身份。本机会在系统关键资产存储中保存会话凭据，并记录外观、授权选择和设备偏好。服务端处理账号标识、时区、同步时间和网络请求信息（如 IP 地址），用于登录验证、同步、故障排查和安全防护。'),
  new PrivacySection('你创建或选择的内容',
    '我们按你的操作保存并同步头像、任务、日程、清单、备注、提醒、收藏链接与正文、习惯、日子、精力记录、报告、对话及设置。处理收藏时，服务端可能访问你提交的网址。图片与附件通过系统选择器选取，按你的操作上传至 Vital 使用的对象存储。请避免上传与功能无关的敏感信息或他人的隐私。'),
  new PrivacySection('检索与任务去重',
    '为便于搜索、识别相似任务和查找相关记忆，Vital 服务端会建立索引。任务标题与备注的文本片段、记忆内容、查询词和相关候选文本可能通过 Vital 使用的模型网关交由向量化或排序服务处理。检索服务可在保存和更新记录时运行，独立于你自行配置的 AI 助手。'),
  new PrivacySection('日历与文件',
    '自动同步默认关闭。只有你开启并授予读取全部日历权限后，Vital 才在前台检查系统日历，将从今天起八天内日程的标题、起止时间、全天标记、日历和事件标识、本机生成的随机同步标识发至 Vital 服务端，生成并更新对应任务。关闭同步或撤销权限后停止读取，已有任务保留，可另行删除。也可手动选择日历文件，导入所选日程，无需授予系统日历权限。'),
  new PrivacySection('天气和大致位置',
    '查询天气时，你可以输入城市。选择定位时才申请大致位置权限。Vital 将城市名或取整至 0.1 度的经纬度发给 Open-Meteo 的城市检索和天气服务，用于显示天气。这些请求会向该服务提供网络地址。你可以拒绝定位并改用城市名。'),
  new PrivacySection('提醒与华为系统服务',
    '你开启本机推送后，Vital 通过华为推送服务（Push Kit）获取推送令牌，将它与账号关联。为送达提醒，华为会处理令牌、通知标题、正文和跳转标识。提醒可能显示在锁屏上，可在系统中隐藏内容或在 Vital 关闭本机推送。使用扫码功能时由华为 Scan Kit 提供扫码界面，识别的登录请求需你确认。Vital 还会通过华为应用市场服务检查版本更新，系统会处理应用标识和版本信息。'),
  new PrivacySection('可选外部服务',
    '若配置 AI 模型、Inwit 或喵提醒，Vital 会保存所需的服务地址、账号配置、访问凭据或提醒昵称。使用助手、智能整理或开启相关自动任务时，服务端会将完成该操作所需的输入、相关记录或对话上下文发送到你选择的模型服务。导出时会向所选 Inwit 服务发送相关内容，启用喵提醒后会向该服务发送相应的通知。你可以关闭相关功能或移除配置。请先了解所选服务的隐私规则，谨慎选择发送内容。'),
  new PrivacySection('存储、安全与共享',
    'Vital 通过 HTTPS 连接位于中国大陆的 Vital 服务端，使用账号权限控制访问。在实现上述目的所需期限内或法律规定的期限内保存信息，到期后删除或匿名化。我们使用云服务器和对象存储提供数据处理与保存服务。天气和你自行选择的外部服务可能在境外处理请求，涉及的数据范围见上方对应说明。我们不出售个人信息，不用于广告画像。除本政策说明、你另行同意或履行法定义务所需外，不向其他主体提供你的个人信息。'),
  new PrivacySection('查询、更正、删除与撤回同意',
    '你可以在应用内查看和编辑个人资料、管理记录，在账号页关闭推送与日历同步，或在系统设置中撤销相应权限。退出登录会清除本机登录凭据。你也可通过下方邮箱申请访问、复制、更正、删除个人信息或撤回同意。撤回不影响此前基于同意进行的处理。'),
  new PrivacySection('注销账号',
    '在账号页选择「注销账号」，或用注册邮箱向 ' + SUPPORT_EMAIL + ' 发送主题为「注销 Vital 账号」的邮件。请勿提供密码、验证码或密钥。我们会核验账号归属，并在收到申请后 15 个工作日内完成核验和注销处理。注销会删除该账号及相关数据，所有设备均无法再使用该账号，请先保存所需内容。若你还使用其他产品，注销 Vital 不会自动注销其他产品的账号。如法律要求保留部分数据，我们仅在规定范围和期限内保留并采取必要的安全措施。'),
  new PrivacySection('未成年人保护',
    'Vital 面向一般用户。未成年人请在监护人指导下阅读本政策。不满十四周岁的儿童请勿自行注册或提交个人信息。监护人如发现需要处理的相关信息，可联系我们核验并删除。'),
  new PrivacySection('政策更新与联系',
    '内容有重大变化时，我们会在应用内提示并在需要时重新征求同意。如有隐私、服务、注销或投诉问题，请联系运营者席铭，邮箱 ' + SUPPORT_EMAIL + '。')
]

export function contactUri(deletion: boolean): string {
  const subject = deletion ? '注销 Vital 账号' : 'Vital 使用反馈'
  return 'mailto:' + SUPPORT_EMAIL + '?subject=' + encodeURIComponent(subject)
}
