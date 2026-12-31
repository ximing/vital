# Vital for macOS (Native)

面向 macOS 14+ 的纯原生 Vital 客户端，采用 **SwiftUI + AppKit**（纯 SwiftPM 工程，无 WebView，无第三方运行时依赖）。Windows / Linux 及原有三端 Tauri 2（`apps/desktop`）完整保留；GitHub Release 同时产出原有三端 Tauri 安装包，以及独立打包的原生 macOS 安装包 `Vital-Native-<version>-macos-{aarch64,x86_64}.dmg`（内置 `Vital.app`）。

## 并行共存与协议

- **Bundle ID**：`plus.aimo.vital.mac`（Tauri 版为 `plus.aimo.vital`）
- **应用名称**：`Vital.app`（显示名 `Vital`，本机默认安装至 `~/Applications/Vital.app`，与 `/Applications/Vital.app` 路径及 Bundle ID 均独立）
- **URL Scheme**：`vital://`（与移动端保持统一，Tauri 桌面版未注册该 Scheme，macOS 上零冲突）

## 核心能力

- **认证与多账号隔离**：支持统一账号 OIDC 登录（`ASWebAuthenticationSession` + `client=macos` PKCE + `vital://auth/callback`，附 8 位登录码手动回退）、邮箱密码登录、手机扫码登录。会话仅存系统 Keychain，401 并发单飞静默刷新 Refresh Token；本地草稿、同步游标、离线队列与日历筛选均按 `origin + userId` 严格隔离，草稿采用后台队列异步防抖落盘并在应用退出前同步强刷。
- **实时同步、离线队列与提醒**：原生 `URLSessionWebSocketTask` 接入 `/api/v1/sync/events`（含 35 秒客户端心跳检测半开连接、`4401` 令牌过期自动刷新重连与本机写操作自回声抑制），`invalidate` 触发 `/api/v1/sync/changes` 增量拉取，`notify` 触发 macOS 系统通知与置顶跨空间 AppKit `NSPanel` 悬浮强提醒卡片，辅以本机到期任务兜底扫描去重。任务完成与习惯打卡支持乐观更新与失败回滚；断网期间任务新建/完成/取消、习惯打卡与收集箱采集自动进入离线队列并在联网后补发。
- **六大日常高频模块**：
  - **今天**：逾期、今日待办与今日已完成三栏、今日日程、进行中线程等高卡片（含详情查看、重命名、关闭与重开）、今日习惯快捷打卡、精力/心情记录、完成撤销（`⌘Z`）。
  - **待办**：智能清单 + 自定义清单/子清单管理 + 分组任务列表（进行中 / 已逾期 / 待办 / 可折叠已完成）+ 滚底自动翻页 + 键盘导航（`↑`/`↓` 切换、`Space` 勾选完成、`⌘⌫` 删除）+ 原生 `NSTextView` 全字段详情编辑器（开始/截止时间、预估耗时、偏移/自定义提醒、重复规则、里程碑、内联新建标签、可点开详情编辑的子任务、关联线程、全字段草稿自动保存与 409 版本冲突处理）。
  - **日程 + 原生 EventKit 日历同步**：日/周时间轴视图（重叠事件自动分列排布、15 分钟吸附拖拽改期、全天折叠弹窗、遵循周起始日、实时红线、点击空白时段速建日程与右键快捷操作）；`EventKit` 后台异步只读同步未来 8 天最多 200 条系统日历事件，支持在设置页按日历勾选同步范围（默认排除订阅/节假日日历），保持 `mac:<id>[:YYYY-MM-DD]` 去重键与跨午夜镜像保护。
  - **收集箱**：滚底自动翻页、本地搜索与标签筛选、主窗拖入文本/链接/多图与视频采集及多文件串行附件上传/移除、主题与标签元信息编辑、正文内联编辑与原生 Markdown 阅读器（支持图片渲染、表格、复选框、有序列表与引用跳转）、稍后读/归档/转待办（可选目标清单与标题）。
  - **习惯**：习惯新建/编辑（名称、次数目标、时间窗、启用状态、关联线程）、今日一键打卡与乐观反馈、近 35 天连续打卡热力格。
  - **复盘**：日/周/月/年复盘列表、上/下周期切换与概览热力条、右侧可折叠「本期回顾与引用」面板一键插入 `[[task:<uuid>]]` / `[[inbox:<uuid>]]` 实体引用（预览可点击跳转）、原生编辑器自动保存、填充本期汇总、AI 复盘生成、按账号草稿恢复与 409 冲突一键复制本机内容。
- **macOS 原生集成与低占用常驻**：
  - 顶部菜单栏图标（`NSStatusItem`）+ Dock 角标 + 下拉速览与一键完成今日待办；
  - 可开关的 AppKit `NSPanel` 桌面常驻小组件（今日待办勾选、下一条日程、待办/收集双模式桌面速建，支持多屏拔屏自动回退）；
  - 可在设置页开关的全局快捷键 `⌃⌥⌘V`、系统右键服务 **「发送到 Vital」**（支持文本、链接与图片）；
  - 设置页支持昵称与周起始日同步、同步日历勾选、离线队列查看与补发、一键打开 Web 版及 GitHub Releases 手动检查更新；
  - 关闭主窗口仅隐藏不退出并释放视图树与非必要缓存，保持低内存常驻。

## 构建、测试与安装

```sh
cd apps/macos
swift test
VITAL_PREVIEWS="$PWD/.build/review" swift test --filter WindowTests
./build.sh
./install.sh
```

- `build.sh` 自动同步 `apps/desktop/src-tauri/tauri.conf.json` 的版本号，在完整 Xcode 环境走 `swift build`，在仅 Command Line Tools 宿主自动回退 `swiftc` + VFS overlay 全模块直编；签名时自动附带 `entitlements.plist`（确保 Hardened Runtime 下 EventKit 日历权限正常弹窗），优先使用本机 `Apple Development` 证书，无则回退 ad-hoc 签名。
- `install.sh` 安装到 `~/Applications/Vital.app`，自动备份旧版至 `~/Library/Application Support/plus.aimo.vital.mac/Backups/`。

## 快捷键

- `⌃⌥⌘V`：全局快速新建任务
- `⌘K` / `⌘⇧F`：命令面板与全局搜索（离线自动降级搜索本地缓存）
- `⌘F`：待办/收集箱聚焦当前页筛选框（其余页面打开命令面板）
- `⌘N` / `⌘⇧N`：新建任务（可选目标清单） / 快速收集
- `⌘1` ~ `⌘6`：切换 今天 / 待办 / 日程 / 收集 / 习惯 / 回顾
- `⌘Z`：撤销文本输入，或撤销最近一次任务完成 / 删除
- `⌘R`：刷新当前栏目
- `⌘0`：打开主窗口
- `⌥⌘W`：显示或隐藏桌面小组件
- `⌘,`：打开设置
