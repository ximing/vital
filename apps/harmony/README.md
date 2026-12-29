# Vital · HarmonyOS

原生 ArkTS / ArkUI 客户端，使用 Stage 模型。手机、折叠屏和平板共用一个 entry 模块。鸿蒙包名为 `plus.aimo.vitalos`，APP ID 为 `6917625475823718320`，版本为 `0.1.0`，最低 HarmonyOS 6.0.0（API 20），目标 6.0.2（API 22）。[开发计划](PLAN.md)以同仓安卓客户端 `apps/mobile` 为基线。可按[功能对照与真机验收清单](PARITY.md)核对安卓 0.34.6 的入口和交互。

## 界面与交互

[设计规范](DESIGN.md)记录字号、色彩、触控范围、信息层级和响应式方案。导航、分段选择、操作按钮、头像、入口表单和设置行复用同一套 [ArkUI 组件](entry/src/main/ets/design/)。主界面保留轻量色块用于选中状态和关键操作，任务、文章和设置采用连续列表。

## 在不同屏幕上使用

| 可用窗口宽度 | 导航与内容 |
| --- | --- |
| 小于 600 vp | 五个常用入口放在底栏，右上角头像进入「我的」。详情单栏显示，返回原列表 |
| 600 至 839 vp | 列表和详情并排，保留更多内容宽度，主页面使用底部导航 |
| 840 至 1199 vp | 紧凑侧栏，右侧显示详情或当日日程与快捷操作 |
| 1200 vp 起 | 展开带文字的侧栏，限制列表宽度，为编辑和阅读留出空间 |

[工作区](entry/src/main/ets/pages/Index.ets)监听实际可用区域。切换横竖屏、展开或分屏时，[布局计算](entry/src/main/ets/core/Workspace.ts)仅改变栏宽和显隐。页面栈用稳定的标识保留当前页。打开嵌套详情时宽屏显示最后两页，返回仍按原顺序。未保存草稿在同一会话内跟随编辑页，进程被终止后的恢复需要单独验证。

布局参考华为的[响应式布局指南](https://developer.huawei.com/consumer/cn/doc/design-guides/design-responsive-layout-structure-0000001748539684/)。当系统提供[折痕区域](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/js-apis-display/)时，应用按屏幕编号和窗口位置换算竖向折痕。两侧宽度足够时把折痕留在分栏之间，必要时改用底栏，底栏按钮也分组避让。横向折痕、两侧宽度不足和分屏切换中的过期坐标都回到按窗口宽度布局。

以下是 DevEco 使用示例数据生成的 ArkUI 预览。左图为手机，右图为内屏正在编辑的未保存任务。

| 360 vp | 840 vp |
| --- | --- |
| ![手机今天](../../docs/screenshots/harmony-today.jpg) | ![展开后继续编辑](../../docs/screenshots/harmony-unfolded.jpg) |

[手机快速新建](../../docs/screenshots/harmony-quick.jpg) · [折痕避让](../../docs/screenshots/harmony-fold.jpg) · [复盘与表格](../../docs/screenshots/harmony-report.jpg) · [平板查看今天和日程](../../docs/screenshots/harmony-tablet.jpg) · [平板深色阅读](../../docs/screenshots/harmony-reader-dark.jpg)

## 功能范围

| 入口 | 已接入的功能 |
| --- | --- |
| 账号 | 统一账号登录（浏览器回跳或在 90 秒内输入 8 位码）、邮箱注册和登录、引导、安全存储、会话刷新、扫码确认网页登录、头像和退出 |
| 今天 | 时间速览、天气、习惯、线程、逾期任务、精力记录、智能建议 |
| 待办 | 快速新建与自然语言解析、列表与看板、周视图、清单、排序、标签、子任务、重复和提醒、完成与撤销、长按菜单、Markdown 备注与自动保存 |
| 日程 | 日、周、月视图，按 15 分钟调整、移动时段或跨天拖选，导入 .ics 文件，用户授权后同步系统日历 |
| 收集 | 文本或链接采集、正文阅读、标签、收藏、归档、转任务、分享和图片上传 |
| 复盘 | 日报、周报、月报、年报、历史统计、Markdown 编辑与预览、插入内容、自动保存、版本冲突处理 |
| 我的与搜索 | 全局搜索、线程、习惯、日子、精力、记忆、Agent 活动、模型与计价、Inwit、通知、外观和应用更新 |

在「收集」「复盘」「我的」点标题栏加号快速新建任务，手机和大屏入口一致。已配置可用的解析模型时，支持自然语言解析。可把输入带到详细编辑。任务备注与复盘支持标题、嵌套样式、引用、列表、代码、图片和表格，保留 Markdown 源文。复盘中的任务和收集引用也可以在表格内打开。

## 构建与签名

在 DevEco Studio 打开本目录。命令行脚本面向 macOS，使用 DevEco 自带的 SDK、JBR、Node 和 Hvigor。安装位置不同时，将 `DEVECO_HOME` 指向 IDE 的 `Contents` 目录。以下命令在 `apps/harmony` 运行，测试与预览脚本使用系统 Node 22.18 或更新版本。

```bash
bash scripts/build.sh
node scripts/check-hap.mjs
# 可选，使用已开通日历 ACL 的本地调试 Profile
VITAL_EXPECT_ORIGIN=https://vital.aimo.plus bash scripts/sign-debug.sh
BUILD_MODE=release bash scripts/build.sh
node scripts/check-hap.mjs
```

产物在 `entry/build/default/outputs/default/`。仓库默认不带签名，未签名 HAP 无法直接装机。在 DevEco 的 Project Structure → Signing Configs 为包名及测试设备配置[调试签名](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-signing-auto/)，再选中设备运行。签名信息只在本地维护，提交前检查 `build-profile.json5`，排除证书、口令、描述文件和机器路径。正式分发需要独立发布签名。应用版本来自 `AppScope/app.json5`，`entry/oh-package.json5` 的 1.0.0 是模块包版本。同意隐私政策后，启动和回前台会检查[应用市场更新](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-v5/store-update-V5/)，也可在「我的 → 账号与设备」手动检查。

[调试签名脚本](scripts/sign-debug.sh)使用 `VITAL_DEBUG_KEYS` 指定的私有目录，默认是 `~/.config/vital/harmony/debug`。需提供同名的 `vital-debug.p12`、`vital-debug.pwd`、`vital-debug.cer` 和 `vital-debug.p7b`。密钥别名为 `vital-debug`，密码文件仅一行，密钥库和私钥使用同一口令。目录权限设为 `700`，密钥及口令文件设为 `600`。Profile 必须包含目标设备、包名和 `READ_WHOLE_CALENDAR` 权限。脚本拒绝使用调试证书签署 Release 构建，输出前校验签名、Profile、包名和服务地址。签名包位于 `release/`，不要提交或公开分发。

## 应用市场发布

从 `apps/harmony` 执行。首次构建需要安装上方说明中的 DevEco 工具和 SDK。静态网页与应用内政策共用 [Privacy.ts](entry/src/main/ets/core/Privacy.ts)，发布时同时更新网页与客户端。隐私政策有实质变化时，递增 `PRIVACY_VERSION`，确认生效日期和首次使用提示，重新生成网页。

```sh
node scripts/privacy-page.mjs
node scripts/privacy-page.mjs --check
node --test tests/*.test.mjs
bash scripts/sign-release.sh --build
bash scripts/sign-release.sh --verify
```

[发布脚本](scripts/sign-release.sh)使用 `assembleApp` 构建 App Pack，核验版本、正式域名和设备类型，再对内层 HAP 和外层 APP 分别签名及验签。产物在 `release/market/Vital-<version>-signed.app`。未配置签名时，可对已有的发布构建运行 `bash scripts/sign-release.sh --check`。不要将调试包、签名材料、审核账号或发布产物提交到 Git。

- `VITAL_RELEASE_KEYS` 默认指向 `~/.config/vital/harmony/release`，目录权限为 `700`。`vital-release.p7b` 必须来自 Vital 的应用市场发布 Profile，并包含已获准的日历权限。
- 默认使用目录内的 `vital-release.cer` 证书链、`vital-release.p12` 和 `vital-release.pwd`。别名为 `vital-release`。口令文件为单行，私钥和密钥库口令一致，两份敏感文件权限为 `600`。
- 可以使用已关联至该 Profile 的团队发布证书。通过 `VITAL_SIGNER_DIR`、`VITAL_SIGNER_ALIAS` 指定已有签名目录和别名，必要时用 `VITAL_SIGNER_CERT`、`VITAL_SIGNER_PASSFILE` 指定该目录下的证书链和口令文件名。仅引用原目录，Profile 仍从 Vital 专用目录读取。
- 复核[线上隐私政策](https://vital.aimo.plus/harmony-privacy.html)可匿名访问且与静态文件一致。首次运行先展示离线政策。同意后才会恢复会话、检查市场更新和同步。登录页、账号页均支持查看隐私政策、联系反馈和通过邮件申请注销。
- 提交前检查最新的设备截图和审核材料。手机使用 9∶16 竖图，平板使用 3∶2 横图。示例数据不得含真实用户信息。模型功能按实际可用范围申报，生成内容需向用户标识。中国大陆还需核对该应用的备案状态、签名特征和备案号展示。

## 后端与设备能力

- [API 入口](entry/src/main/ets/core/Api.ets)默认连接 `https://vital.aimo.plus/api/v1`。前台同步在 WebSocket 收到 `ready` 后每 120 秒兜底拉取，连接未就绪或增量请求失败时每 15 秒重试。前台恢复、重连、数据失效和账号时区跨日时补拉，退后台停止。连接保活交给 [Network Kit](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-websocket/)。图片用系统选择器和分片上传，预签名 URL 不带 Vital 授权头。
- 既有任务编辑约 650 毫秒后自动保存。离开和切后台时会尝试提交剩余修改。新建任务须明确提交。新版 [PATCH 接口](../server/src/tasks/tasks.write.ts)接受可选的 `expectedUpdatedAt`，冲突返回 HTTP 409 和 `TASK_VERSION_CONFLICT`。先更新服务端才能获得多端冲突保护。旧客户端仍可以不传版本。
- 「我的 → 账号与设备 → 导入日历文件」只处理本人选取并确认的 UTF-8 文件，最大 1 MB。预览未来八天内最多 200 条单次日程，跳过重复规则和例外。同一批次再次导入会更新或去重。安装和批次各自隔离，导入无需开通系统日历读取权限。
- 日历同步默认关闭。API 20 保留文件导入，API 21 起授权后在前台每 30 秒检查未来八天。重复日程按实例时间导入。鸿蒙跨午夜日程只要与窗口相交就能创建或更新，恰在窗口起点结束的日程除外。按缺失记录清理时只检查原开始时间在窗口内的任务。超过 200 项、标识冲突、读取失败或权限中断都会放弃本轮提交，防止服务端按缺失条目删除原有任务。关闭后保留现有任务。新协议要求 `source=harmony` 携带 `installationId`，以设备安装为单位识别缺失事件。发布前核对 [READ_WHOLE_CALENDAR 的授权范围](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/restricted-permissions/)。天气支持输入城市，用户主动选择定位后才申请大致位置权限，经纬度按 0.1 度取整后查询 Open-Meteo。
- 鸿蒙与安卓推送独立注册。更新 DTO、执行数据库迁移 `0068_harmony_push.sql`，再更新 API 和 worker。按[部署说明](../../docs/deploy.md#鸿蒙原生推送)配置 `HARMONY_PUSH_ACCOUNT_FILE` 和 `HARMONY_PUSH_PROJECT_ID`。商店包和 `plus.aimo.vitalos.test` 分属两个华为项目，测试包用 `scripts/device-hap.mjs` 写入自己的 Client ID 并用带推送服务的调试 Profile 签名。源码包名保持 `plus.aimo.vitalos`。首次启用请求系统授权，回前台检查通知权限，令牌变更时换绑。关闭开关或主动退出时注销当前用户的登记。服务端未开通时会明确返回不可用。通知点击遵循[华为 Push Kit 的应用内跳转规则](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/push-send-alert/)，客户端只解析今天、任务和日子三种 Vital 链接。

### 本地状态与性能回归

- 任务编辑、复盘编辑和采集输入按账号、来源标签页与内容分别保存到应用沙箱。停止输入约 300 毫秒后异步写入，切后台和系统保存状态时立即保存尚未落盘的最新版本。复盘草稿按原始版本复用编码结果，全文输入停顿约 180 毫秒再核对来源，进入预览时才拆分正文。重新进入相应页面时可选择恢复或丢弃。远端版本变化时先确认冲突，新建任务和采集需手动提交。主动退出会清理该账号的草稿。跨设备接续不包含草稿正文。
- 标签页与详情栈继续保留。不可见页面暂停处理列表变化，重新显示时读取最新版本。今天页和看板单列超过 8 条后使用有界懒加载列表，待办列表和收集箱滚动到底按需取下一页，仍可手动加载。翻页和同步按任务 ID 与更新时间合并。普通刷新保留尾页，跨日、游标失效或下拉刷新时重新分页。
- `/today` 返回首批任务、`nextCursor`、`taskTotal` 和 `doneTodayCount`。后续页使用 `/tasks?listId=smart:today&limit=100` 加游标。两项汇总都按用户当地日期计算，排除习惯实例，计入日历镜像。旧服务端可通过任务列表补取游标，准确的跨页总数和跨午夜修复需要更新 DTO 和 API。
- 桌面卡片按登录会话隔离快照。主应用和扩展在[独占文件锁](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-file-fs/)下核对共享请求版本，锁外请求网络。部分数据获取失败时可沿用同一会话、时区和日期的上次成功值。连续点击先提交不同任务，服务端确认后才显示完成，最后合并刷新。退出、切换账号和延迟返回的刷新都要核对归属。保留系统周期更新，主界面切后台时不再发起卡片请求。
- 隐私同意后通过 [HiAppEvent](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/js-apis-hiviewdfx-hiappevent/) 订阅崩溃、冻屏、启动、滑动丢帧和主线程卡顿。用 HiLog 过滤 `Vital` 和 `[Health]`，仅记录收到的事件名和条数，无新增外部上报。
- [回归用例](tests/harmony-resilience.test.mjs) 使用模拟平台接口。发版前用真机验证跨进程退出与换号、跨日日历、断网恢复、草稿冲突、分屏切换、嵌套滚动、照片方向和重复朗读。用 Profiler 比较首屏、长帧、内存峰值、空请求和功耗。

## 验证

```bash
node --experimental-strip-types --test tests/*.test.mjs
bash scripts/build.sh
node scripts/preview.mjs app /tmp/vital-entry.jpg 360x780
node scripts/preview.mjs login /tmp/vital-login.jpg 280x620 360x780 840x780
node scripts/preview.mjs privacy /tmp/vital-consent.jpg 360x780
node scripts/preview.mjs policy /tmp/vital-policy.jpg 280x620 360x780 720x900 840x780 1200x800
DARK=1 VITAL_TEXT_SCALE=1.3 node scripts/preview.mjs policyFold /tmp/vital-policy-fold.jpg 720x900
node scripts/preview.mjs support /tmp/vital-support.jpg 360x780 840x780 1200x800
node scripts/preview.mjs taskDetail /tmp/vital-task.jpg 360x780 720x900 1200x800
node scripts/preview.mjs todayDetail /tmp/vital-today-task.jpg 360x780 720x900
node scripts/preview.mjs navigation /tmp/vital-nav.jpg 360x780 720x900 1200x800
node scripts/preview.mjs quickFold /tmp/vital-quick-fold.jpg 720x900
VITAL_TEXT_SCALE=1.3 node scripts/preview.mjs today /tmp/vital-today-lg.jpg 280x620 720x900
node scripts/preview.mjs today /tmp/vital-today.jpg 360x780 1280x800
node scripts/preview.mjs resize /tmp/vital-resize.jpg
node scripts/preview.mjs fold /tmp/vital-fold.jpg 720x800
node scripts/preview.mjs quick /tmp/vital-quick.jpg 360x780 840x780
node scripts/preview.mjs markdown /tmp/vital-report.jpg 360x780 840x780
node scripts/preview.mjs autosave /tmp/vital-save.jpg 360x780
node scripts/preview.mjs conflict /tmp/vital-conflict.jpg 720x780
DARK=1 node scripts/preview.mjs article /tmp/vital-reader.jpg 1024x768
```

`app` 使用已编译的原入口。`navigation` 在隔离预览工程中依次点击收集、加号、详细编辑、进行中和紧急，输出五帧，包括进入编辑时及切换两组选项后的截图。`navigation` 读取测试副本的状态标记，验证编辑器已接收标题、状态和优先级。`quickFold` 在 720 vp 下模拟竖向折痕坐标。`VITAL_TEXT_SCALE` 在工程副本放大文字和行高，系统字号切换需要另行实测。除 `app` 外，所有预览都在临时副本注入示例数据并隔离实际业务请求。用 `resize` 在同一会话模拟 360 → 840 → 600 → 360 vp。预览只给第一个编辑器实例写入「未保存 · 改走山脊线」，检查四帧应始终看到该标题。窄窗右侧的空白是预览器保留的画布。此项覆盖窗口重排，物理铰链和系统进程重建须在真机单独测试。

`taskDetail` 从待办列表、`todayDetail` 从今天页点击同一条示例任务。预览会核对任务标题，检查详情页返回按钮是否完整可见，点返回后确认回到原列表。每个尺寸输出列表、详情、返回三帧。

`policy` 从首次提示打开政策全文，测量越过上下边界后的滚动偏移，并点击关闭。`policyFold` 在 720 vp 下加上竖向折痕。`support` 从登录页依次打开并关闭联系反馈、注销说明。三个场景只检查页面操作。预览器无法验证真机状态栏的图标和挖孔位置。实际设备的检查步骤见[验收清单](PARITY.md#尚需验收的场景)。

集成测试需要同仓服务端依赖和 PostgreSQL 的 `initdb`、`pg_ctl`。在仓库根目录执行以下命令。若 PostgreSQL 工具不在 PATH 内，可通过 `PG_BIN` 指定目录。

```bash
pnpm install --frozen-lockfile
pnpm --filter '@vital/server^...' build
bash apps/harmony/scripts/test-server.sh
```

脚本在空白临时目录初始化仅监听 Unix 套接字的 PostgreSQL，执行迁移，再用鸿蒙会话及业务代码向真实 Fastify 应用发起 79 次进程内请求，退出时清理临时数据库。覆盖注册、刷新、任务局部更新与冲突、时间调整、完成与撤销、跨设备日历隔离、同键跨午夜改期、今天页 99/100/101 项总数与翻页、采集转待办、复盘引用与冲突、习惯打卡、日子、线程里程碑与资料、记忆、同步、推送注册、重复解绑、重新登记和退出。自动化测试不向真实用户投递。

### 本次验收记录

- Debug 和 Release 构建、HAP 清单、字节码、主入口、权限、通知跳转与手机/平板声明均通过检查。
- 本次性能和稳定性修复后，鸿蒙客户端 266 项测试、共享 DTO 121 项测试、鸿蒙推送 5 项单元测试及临时 PostgreSQL 和 Fastify 的 79 次进程内请求通过。服务端与 DTO 类型检查通过。DevEco 360 和 840 vp 预览分别复核收集箱并发翻页、今天页第 101 项和十万字周报的编辑与预览切换。
- 前次鸿蒙客户端 170 项测试通过，含 9 项设计规范校验和 4 项预览隔离测试。临时 PostgreSQL 和 Fastify 通过了 67 次进程内请求。此前基线中共享 DTO 120 项、安卓客户端 157 项、服务端 1,184 项测试通过。服务端已有 1 条假期建议用例标记为跳过。布局测试逐一覆盖 280 至 2048 vp。服务端和安卓端类型检查通过。
- DevEco 原生预览检查了隐私与支持、登录、今天、任务、日程、阅读、复盘、习惯和账号页。连续调整宽度后保留了未保存标题和任务选择。延迟保存场景显示第二次输入和 v3，冲突场景保留本机输入并显示两个解决选项。
- 改版前的 [MatePad 真机验收](PARITY.md#平板真机验证)覆盖登录、任务、精力、Markdown 收集转待办、合成日历文件导入、推送登记、单条实发收件与点击任务跳转。
- 物理折叠和旋转、系统日历真实授权与读取、扫码、相册与上传、通知权限拒绝后恢复、角标和应用市场更新仍需分别验收。外部模型、天气和 Inwit 需要具备相应服务的账号。
