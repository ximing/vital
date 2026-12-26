# Vital 安卓与鸿蒙功能对照

对照同仓 [Android 0.34.6](../mobile/package.json) 与 [HarmonyOS 0.1.0](AppScope/app.json5)。[入口测试](tests/android.test.mjs)核对安卓应用目录中的 18 个页面。登录和注册共用鸿蒙账号表单，部分安卓弹层在鸿蒙上是独立详情页。入口覆盖只说明存在对应去向，实际操作按下表和真机清单验收。

## 从入口核对功能

| 安卓入口 | 鸿蒙实现 | 已覆盖流程和验证 |
| --- | --- | --- |
| 登录、注册、引导 | [登录](entry/src/main/ets/features/Login.ets) · [引导](entry/src/main/ets/features/Welcome.ets) | 邮箱、密码、昵称、下一步、跳过和直达周报。隔离服务端验证注册、登录、刷新、个人资料和退出 |
| 今天 | [今日速览](entry/src/main/ets/features/tasks/Today.ets) | 逾期、当日任务、习惯、线程、精力、天气与建议。验证看板接口、快速新建、完成与撤销 |
| 待办 | [清单与看板](entry/src/main/ets/features/Tasks.ets) · [详情](entry/src/main/ets/features/tasks/Editor.ets) | 清单、子清单、分区、排序、周视图、长按改期、置顶、移动、优先级和删除。详情支持标签、子任务、线程、里程碑、提醒、重复、委托与 Markdown。验证仅提交改动字段、连续输入、冲突与导航保护 |
| 日程 | [日周月视图](entry/src/main/ets/features/tasks/Schedule.ets) | 全天和时段、重叠事件、跨日拖选、拖动起止、当前时间线。滑动条按 15 分钟调整，确认后保存。验证跨日、月末、时区和设备日历隔离 |
| 收集、正文 | [收集箱](entry/src/main/ets/features/library/Inbox.ets) · [阅读](entry/src/main/ets/features/library/Article.ets) | 文本和链接采集、阅读字号、已读、收藏、归档、分享、标签、关联线程、助手阅读、转存和转任务。验证正文与列表分离、转任务和资料候选过滤 |
| 复盘、内容 | [概览](entry/src/main/ets/features/library/Reports.ets) · [编辑](entry/src/main/ets/features/library/ReportEditor.ets) | 日周月年切换、热力图、记录与全文、插入待办或收集、图片、填充、生成、回顾分组和版本冲突。验证选区插入、表格、引用、草稿保存和冲突 |
| 搜索 | [搜索与插入](entry/src/main/ets/features/library/Search.ets) | 待办、收集、复盘，支持分页与跳转。复盘插入可限制结果类型。实际服务端验证搜索请求 |
| 线程、线程详情 | [线程](entry/src/main/ets/features/personal/Threads.ets) | 新建、改名、下一步、里程碑、关联资料与习惯、关闭和重新打开。验证详情里的关联记录和状态切换 |
| 习惯、日子、精力 | [个人记录](entry/src/main/ets/features/personal/Routines.ets) | 月历、打卡、习惯编辑、节日库、农历与纪念日、精力和心情预设。验证打卡记录、日子置顶和精力写入 |
| 记忆、Agent 活动 | [助手面板](entry/src/main/ets/features/personal/AssistantPanel.ets) | 记忆增删改、节奏画像、提议正文、反馈、执行和调度。验证记忆读写和画像解析 |
| 我的、设置 | [账号](entry/src/main/ets/features/Account.ets) · [偏好](entry/src/main/ets/features/personal/Preferences.ets) · [模型](entry/src/main/ets/features/personal/Providers.ets) | 头像、昵称、扫码确认、外观、周起始日、时区、通知、模型目录与计价、路由、Inwit、更新。验证表单、深链、二维码格式与更新检查逻辑 |

## 可复现的界面场景

[构建、测试与预览命令](README.md#验证)会在工程副本注入样例数据。下列图片来自 DevEco 原生预览。

| 场景 | 通过条件 |
| --- | --- |
| policy / policyFold | 从隐私提示打开政策，正文滚动时标题和关闭按钮保持可见。两端越界后均回到原位置，误差小于 1 vp。覆盖 280、360、720、840、1200 vp，另在深色 130% 字号下模拟 720 vp 竖向折痕 |
| support | 登录页分别打开联系反馈和注销说明，两页右上角均可关闭并回到原登录表单。预览不触发复制或发信 |
| [resize](../../docs/screenshots/harmony-unfolded.jpg) | 同一编辑页从 360 变为 840、600、360 vp，始终显示「未保存 · 改走山脊线」。双栏可见左侧选中项 |
| [fold](../../docs/screenshots/harmony-fold.jpg) | 720 vp 窗口中模拟宽 12 vp 的竖向折痕，左右内容和底栏按钮分开。另有单元测试覆盖非居中折痕、分屏与旧坐标 |
| [quick](../../docs/screenshots/harmony-quick.jpg) | 点收集页标题栏的加号打开底部面板，能看到智能解析开关、输入框、提交和详细编辑 |
| [quickFold](../../docs/screenshots/harmony-quick-fold.jpg) | 有竖向折痕时左侧输入、提交，右侧开关和详细编辑均不穿过折痕 |
| [navigation](../../docs/screenshots/harmony-selection.jpg) | 触发底部或侧边导航、加号、详细编辑、状态及优先级的点击回调。浅色 360、720、1200 vp 和深色 280、840 vp 的末帧都显示「周日去取胶卷」「进行中」「紧急」，未提交到后端 |
| [字体与行高](../../docs/screenshots/harmony-typography.jpg) | 在预览副本将文字与行高放大到 130%。窄窗下今日统计按组换行，时间保持完整，短日程只显示完整行，习惯达标数与新增按钮互不遮挡。另用 115% 深色预览验证任务编辑 |
| [autosave](../../docs/screenshots/harmony-autosave.jpg) | 模拟写请求延迟 450 毫秒，期间再次修改，底部应显示第二次输入和 v3。模拟接口会拒绝旧版本 |
| [conflict](../../docs/screenshots/harmony-conflict.jpg) | 第二次写请求返回 409。保留输入，提供重新加载和应用本机修改，等待用户选择 |
| [markdown](../../docs/screenshots/harmony-report.jpg) | 检查表格对齐、任务引用、加粗、勾选项和缩进。窄栏下列宽随空间收缩，超宽表格可横向滚动 |
| [habits](../../docs/screenshots/harmony-habits.jpg) | 平板上在右侧并排查看两张打卡月历，窄屏收为单列 |
| [article](../../docs/screenshots/harmony-reader-dark.jpg) | 深色双栏中，收集列表保留选中项，右侧能读正文和使用底部操作 |

## 平板真机验证

以下交互结果来自改版前的客户端。新版的窗口与交互预览见上表，实机交互需另行复核。

2026-12-26 在华为 MatePad DMG-W00（API 24，2800 × 1840，深色）上用调试 Profile 安装。功能测试使用隔离的 Fastify、私有 PostgreSQL 和临时账号。仅推送投递经过真实 Push Kit。界面截图、设备标识、签名、服务账号和测试凭据均不入库。

| 环节 | 真机结果 |
| --- | --- |
| 安装与登录 | 用含日历权限的签名包覆盖安装，保留临时会话。登录、引导跳过、切换页面和退出均正常。系统日历保持关闭 |
| 待办与精力 | 新建任务，选择进行中及高优先级，自动保存两次后重新打开。检查数据库内容和选中态。精力写入后今天页同步更新 |
| 收集与阅读 | 右侧填写 Markdown、预览、保存、收藏，转为待办后在双栏同时查看正文和任务。切换预览时确认软键盘收起、保存按钮可见，放弃草稿前有提示 |
| 文件导入 | 调试副本只将文件选择步骤换成向应用缓存写入合成 .ics，使用原生文件读取和摘要接口。预览两条单次日程、跳过一条重复日程。首次新增 2 项，再次提交新增 0 项，库内仍为两条独立记录。未读取个人系统日历 |
| 通知 | 允许系统通知并登记鸿蒙设备。V3 接受一条测试消息，平板通知中心显示，点按后打开对应任务并恢复状态及优先级。关闭推送、重新开启和退出账号后，服务端有效登记数依次为 0、1、0 |

## 尚需验收的场景

- [ ] 在明暗主题下打开隐私政策、反馈和注销说明，切换系统与应用外观。检查标题和关闭按钮与时钟、电池、摄像头区域互不遮挡，末行避开导航条。折叠和展开后再用手指滑到两端，确认正常回弹并能关闭页面。
- [ ] 手机上放大系统字号，使用软键盘输入长标题和备注，分别测试返回、切后台、息屏、解锁和异常断网。后台保存是尽力提交，系统强制终止进程后没有本地草稿恢复保证。
- [ ] 折叠屏实机展开、收起和旋转，平板拖动分屏分隔线。检查所选内容、焦点、滚动位置、软键盘、折痕与返回路径。当前针对竖向折痕处理主从布局，横向悬停使用普通窗口布局。
- [ ] 测试授权后的系统日历同步、系统文件选择器、扫码、定位、图片选择与分片上传、分享、通知权限拒绝后重新授权。
- [ ] 在具备相应授权的测试设备进一步覆盖锁屏和前台收件、角标、日子和今天页跳转。日常部署按[部署说明](../../docs/deploy.md#鸿蒙原生推送)检查服务配置。
- [ ] 用已授权服务验证模型解析、生成复盘、Inwit、喵提醒、天气及应用市场更新。检查短时重复回前台不重复弹窗。鸿蒙通过应用市场更新，安卓 APK 安装流程保留在安卓端。
- [ ] 用实际长文检查非常规 Markdown。当前采用 ArkUI 原生排版，支持应用常用格式，未对完整 GFM 语法和嵌入 HTML 逐项验证。
