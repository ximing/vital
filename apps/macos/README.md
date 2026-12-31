# Vital for macOS (Native)

面向 macOS 14+ 的纯原生 Vital 客户端，采用 **SwiftUI + AppKit**（纯 SwiftPM 工程，无 WebView，无第三方运行时依赖）。Windows / Linux 及原有三端 Tauri 2（`apps/desktop`）完整保留；GitHub Release 同时产出原有三端 Tauri 安装包，以及独立打包的原生 macOS 安装包 `Vital-Native-<version>-macos-{aarch64,x86_64}.dmg`（内置 `Vital Native.app`）。

## 并行共存与协议

- **Bundle ID**：`plus.aimo.vital.mac`（Tauri 版为 `plus.aimo.vital`）
- **应用名称**：`Vital Native.app`（本机默认安装至 `~/Applications/Vital Native.app`，可与 `/Applications/Vital.app` 并行共存）
- **URL Scheme**：`vital://`（与移动端保持统一，Tauri 桌面版未注册该 Scheme，macOS 上零冲突）

## 一期核心能力

- **认证与多账号隔离**：支持统一账号 OIDC 登录（`ASWebAuthenticationSession` + `client=macos` PKCE + `vital://auth/callback`，附 8 位登录码手动回退）、邮箱密码登录、手机扫码登录。会话仅存系统 Keychain，401 并发单飞静默刷新 Refresh Token；本地草稿与同步游标按 `origin + userId` 严格隔离。
- **实时同步与提醒**：原生 `URLSessionWebSocketTask` 接入 `/api/v1/sync/events`（`invalidate` 触发 `/api/v1/sync/changes` 增量拉取，`notify` 触发 macOS 系统通知与置顶跨空间 AppKit `NSPanel` 悬浮强提醒卡片），辅以本机到期任务兜底扫描去重。
- **六大日常高频模块**：
  - **今天**：逾期与今日待办、今日日程、进行中线程等高卡片（含详情查看）、今日习惯快捷打卡、精力/心情记录、完成撤销（`⌘Z`）。
  - **待办**：智能清单 + 自定义清单/子清单管理 + 任务筛选与右键菜单 + 原生 `NSTextView` 详情编辑器（子任务、标签、提醒、重复、关联线程、按账号本地草稿恢复与 409 版本冲突处理）。
  - **日程 + 原生 EventKit 日历同步**：日/周时间轴视图与当前时间线；原生 `EventKit` 只读同步未来 8 天最多 200 条系统日历事件，保持 `mac:<id>[:YYYY-MM-DD]` 去重键与跨午夜镜像保护。
  - **收集箱**：无限翻页筛选列表、主窗拖入文本/链接采集、原生 Markdown 正文阅读器、稍后读/归档/一键转待办。
  - **习惯**：习惯管理、今日一键打卡、近 35 天连续打卡热力格。
  - **复盘**：日/周/月/年复盘列表与概览热力条、原生编辑器与预览切换、填充本期汇总、AI 复盘生成、按账号草稿恢复与 409 冲突提示。
- **macOS 原生集成与低占用常驻**：
  - 顶部菜单栏图标（`NSStatusItem`）+ Dock 角标 + 下拉速览与一键完成今日待办；
  - 可开关的 AppKit `NSPanel` 桌面常驻小组件（今日待办勾选、下一条日程、桌面速建，支持多屏拔屏自动回退）；
  - 全局快捷键 `⌃⌥⌘V`、系统右键服务 **「发送到 Vital」**；
  - 关闭主窗口仅隐藏不退出并释放视图树与冗余缓存，设置页支持 GitHub Releases 手动检查更新。

## 构建、测试与安装

```sh
cd apps/macos
swift test
VITAL_PREVIEWS="$PWD/.build/review" swift test --filter WindowTests
./build.sh
./install.sh
```

- `build.sh` 自动同步 `apps/desktop/src-tauri/tauri.conf.json` 的版本号，在完整 Xcode 环境走 `swift build`，在仅 Command Line Tools 宿主自动回退 `swiftc` + VFS overlay 全模块直编；签名时自动附带 `entitlements.plist`（确保 Hardened Runtime 下 EventKit 日历权限正常弹窗），优先使用本机 `Apple Development` 证书，无则回退 ad-hoc 签名。
- `install.sh` 安装到 `~/Applications/Vital Native.app`，自动备份旧版至 `~/Library/Application Support/plus.aimo.vital.mac/Backups/`。

## 快捷键

- `⌃⌥⌘V`：全局快速新建任务
- `⌘K` / `⌘F`：命令面板与全局搜索
- `⌘N` / `⌘⇧N`：新建任务 / 快速收集
- `⌘1` ~ `⌘6`：切换 今天 / 待办 / 日程 / 收集 / 习惯 / 回顾
- `⌘Z`：撤销文本输入或撤销最近一次任务完成
- `⌘R`：刷新当前栏目
- `⌘0`：打开主窗口
- `⌥⌘W`：显示或隐藏桌面小组件
- `⌘,`：打开设置
