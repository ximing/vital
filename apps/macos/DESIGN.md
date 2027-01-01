# Vital macOS 界面设计规范（Mineral Garden v2）

> **Surface & Whitespace Before Lines** — 用层级表面色差与克制留白建立秩序，只在结构边界需要时才出现极轻的细线。

本规范定义 Vital macOS 原生客户端（`apps/macos`，SwiftUI + AppKit，macOS 14+）的视觉语义、控件样式、Markdown 编辑器表面模式与验收标准。颜色与工具组件集中维护在 [Theme.swift](Sources/VitalMac/Design/Theme.swift)、[VitalControls.swift](Sources/VitalMac/Design/VitalControls.swift)、[VitalMarkdownEditor.swift](Sources/VitalMac/Design/VitalMarkdownEditor.swift) 与 [MarkdownView.swift](Sources/VitalMac/Design/MarkdownView.swift)。

---

## 1. 四层表面色阶（Surface Hierarchy）

明暗模式共享语义 Token，禁止在业务视图中硬编码色值或依赖纯黑白边框区分区域。

| 层级 | Token（SwiftUI / AppKit） | 浅色（Aqua） | 深色（DarkAqua） | 典型场景 |
| --- | --- | --- | --- | --- |
| Level 0 画布底色 | `Theme.canvas` / `nsCanvas` | `#F2F5F2` | `#0E1210` | 主工作区背景、卡片阵列衬底 |
| Level 1 导轨表面 | `Theme.railSurface` | `#F7F9F7` | `#111513` | 左侧主导航栏、二级清单/复盘列表栏 |
| Level 2 内容表面 | `Theme.surface` / `nsSurface` | `#FFFFFF` | `#161B18` | 卡片（`vitalCard`）、详情阅读/写作纸面、弹出菜单与弹窗 |
| Level 3 柔面容器 | `Theme.surfaceSubtle` / `nsSurfaceSubtle` | `#EAEFEA` | `#1C231F` | 无边框静息输入框/按钮/分段底轨、代码块、引用块、任务备注区 |
| Level 3+ 悬停强调面 | `Theme.surfaceMuted` / `nsSurfaceMuted` | `#E2E9E3` | `#222B26` | 静息柔面控件的悬停态、内联代码底色、开关关闭轨道 |

### 文字、强调与语义色

| 语义 | Token | 浅色 | 深色 | 用途 |
| --- | --- | --- | --- | --- |
| 主正文 | `Theme.ink` | `#1B211D` | `#ECEFEB` | 标题、正文、主要操作文字 |
| 次要信息 | `Theme.muted` | `#4F5A52` | `#ABB5AC` | 副标题、标签、非活跃控件文字 |
| 弱辅助信息 | `Theme.tertiary` | `#7A877D` | `#768279` | 占位符、时间戳、禁用态 |
| 主题强调 | `Theme.accent` / `onAccent` | `#186E47` / `#FFFFFF` | `#5FD3A1` / `#0B1D15` | 主按钮、焦点描边、选中图标、链接 |
| 选中柔底 | `Theme.selected` | `#EAF4EE` | `#1C3529` | 侧栏选中项、激活筛选/开关胶囊、今日标记 |
| 警示 / 错误 | `Theme.danger` / `dangerSoft` | `#B93834` / 12% | `#F5918A` / 16% | 逾期、删除、P0 紧急优先级、错误提示 |
| 提醒 / 高优 | `Theme.warning` / `warningSoft` | `#B4690E` / 13% | `#F2B968` / 16% | P1 高优先级、冲突/同步提醒 |

### 细线与阴影 Token

| Token | 浅色 | 深色 | 线宽 / 参数 | 用途 |
| --- | --- | --- | --- | --- |
| `Theme.paneSeparator` | `#1B211D` @ 6.5% | `#ECEFEB` @ 7.5% | `0.5pt` | 跨栏结构接缝（导航栏 \| 列表 \| 详情）、Markdown `---`（`1pt`） |
| `Theme.lineSubtle` | `#1B211D` @ 4.2% | `#ECEFEB` @ 5.0% | `0.5pt` | 日程小时网格线、Markdown 表格行线、弹窗内轻量分区 |
| `Theme.cardEdge` | `#1B211D` @ 4.5% | `#ECEFEB` @ 5.5% | `0.5pt` | `vitalCard` 与分段滑块的微弱边缘定界 |
| `Theme.cardShadow` | `#1B211D` @ 4.0% | `#000000` @ 20% | `radius: 8, y: 2` | 仅施加于卡片背景形状，避免触发子树离屏光栅化 |

---

## 2. 线条节制准则（Line Diet）

使用 `VitalDivider(style:axis:)` 统一渲染所有界面分隔线：

```swift
VitalDivider(style: .pane, axis: .vertical)   // 0.5pt Theme.paneSeparator — 主分栏接缝
VitalDivider(style: .grid)                    // 0.5pt Theme.lineSubtle    — 日程/表格网格
VitalDivider(style: .subtle)                  // 0.5pt Theme.lineSubtle    — 弹窗/步进器轻量隔断
```

**明确禁止**：
1. **禁止在布局中使用 `Divider().overlay(Theme.hairline)` 或裸 `Divider()`**。系统 `Divider()` 仅允许出现在原生 `Menu { ... }` 与 `.contextMenu { ... }` 内部（用于 `NSMenu` 原生菜单分隔项）。
2. **禁止行间横线**：任务列表、收集箱列表、习惯列表、设置项之间不画逐行水平线，统一通过 `4–8pt` 垂直间距、`vitalHover` 悬停面与卡片分组拉开层次。
3. **禁止卡片与编辑器内部硬切线**：工具栏与正文之间、卡片标题与内容之间、复盘页头与编辑区之间用留白和表面层次衔接，不拉通栏横线。

---

## 3. 安静控件规范（Quiet Chrome）

静息态控件通过填充色差表达可交互性，不堆砌 `1pt` 外描边；仅在**聚焦**、**弹出中**或**危险悬停**时给出克制反馈。

| 类别 | 组件 | 静息态 | 悬停 / 聚焦 / 激活态 |
| --- | --- | --- | --- |
| 主按钮 | `VitalPrimaryButtonStyle` | `Theme.accent` 实底 + `onAccent` 文字，无描边 | 悬停 90%、按下 80%、禁用 `opacity(0.42)` |
| 次按钮 | `VitalSecondaryButtonStyle` | `Theme.surfaceSubtle` 无描边 | 悬停 `Theme.surfaceMuted`，按下 `75%`，始终无描边 |
| 危险按钮 | `VitalDangerButtonStyle` | `Theme.dangerSoft` + `danger` 文字，无描边 | 悬停 `danger @ 22%` + `1pt` `danger @ 32%` 描边 |
| 输入框 | `VitalTextField` / `VitalSecureField` | `Theme.surfaceSubtle`（圆角 `8`），无描边 | 仅聚焦时显示 `1pt` `Theme.accent @ 45%` 聚焦环 |
| 分段控件 | `VitalSegmentedControl` | `Theme.surfaceSubtle` 无描边底轨（圆角 `9`） | 选中滑块 `Theme.surface` + 微阴影 + `0.5pt cardEdge` |
| 下拉 / 日期 / 清单 / 开关胶囊 | `VitalDropdown` / `VitalDateField` / `VitalTaskScheduleButton` / `VitalCompactListMenu` / `VitalToggleChip` | `Theme.surfaceSubtle` 无描边（圆角 `8`） | 悬停 `Theme.surfaceMuted`；激活 `Theme.selected` + `Theme.accent`；日期弹窗展开时 `accent @ 45%` 边框 |
| 优先级按钮 | `VitalPriorityMenuButton` | 普通优先级透明底，高优使用对应语义柔底，无描边 | 普通优先级悬停 `Theme.surfaceSubtle` |
| 快速新建条 | `VitalTaskQuickAddBar` | `.vitalCard(cornerRadius: 12)`，内部控件全无描边 | 保持与今日/待办卡片统一阴影与微边 |
| 卡片与柔面 | `.vitalCard(cornerRadius:)` / `.vitalSubtleSurface(cornerRadius:)` | `surface` + 柔影 + `0.5pt cardEdge` / 无描边 `surfaceSubtle` | 阴影严格绑定背景 `RoundedRectangle` |

---

## 4. Markdown 编辑器与阅读视图

### `VitalMarkdownEditor` 双表面模式（Option 1A）

通过 `surfaceStyle: VitalMarkdownSurfaceStyle`（默认 `.subtle`，位于非状态参数末尾）切换两种写作体验；两种模式均禁止工具栏下方或查找栏下方的水平分割线，内部 `NativeTextView` 始终保持透明底色（`drawsBackground = false` / `backgroundColor = .clear`）。

- **`.subtle`（任务备注、侧边抽屉）**：
  - 整体为 `Theme.surfaceSubtle` 圆角 `10` 容器；静息无外框，仅聚焦时显示 `1pt` `Theme.accent @ 38%` 描边。
  - 格式化工具栏直接栖息在容器顶部同一柔面上，工具分组隔断为 `1 × 11pt` `Theme.lineSubtle`；查找/替换条使用 `Theme.surface @ 55%` 内嵌柔条与无边框输入框。
  - 文本内边距 `horizontal: 12, vertical: 10`。
- **`.paper`（复盘、收集箱长文编辑）**：
  - 外层完全透明（`Color.clear`），无任何外边框（聚焦亦不加框），正文直接落于详情页 `Theme.surface` 纸面。
  - 格式化工具栏呈现为悬浮感圆角 `9` 柔条（`Theme.surfaceSubtle @ 75%`，水平内边距 `6`、垂直 `4`、底部留白 `10pt`），不拉通栏线。
  - 文本内边距 `horizontal: 2, vertical: 6`（保留 `2pt` 避免列 0 光标裁切），视觉左边缘与上方文档标题对齐。

### `MarkdownDocumentView` 阅读渲染

- **代码块与引用块（Callout）**：无边框 `Theme.surfaceSubtle` 圆角 `10` 块（引用块左侧带 `3pt` `Theme.accent @ 65%` 竖条）。
- **表格**：`Theme.surfaceSubtle` 表头、`VitalDivider(style: .grid)`（`0.5pt` `lineSubtle`）行线、`0.5pt` `lineSubtle` 圆角 `10` 外框、隔行 `surfaceSubtle @ 45%` 轻斑马纹。
- **分隔线（`---`）**：`1pt` `Theme.paneSeparator` + 上下 `6pt` 呼吸间距。
- **实体引用胶囊**：无边框 `Theme.selected` 圆角 `9`。

---

## 5. 字号、间距与圆角标尺

| 维度 | 常用刻度（pt） | 应用规则 |
| --- | --- | --- |
| 字体 | `22–20` 页面/文档标题、`16–15` 卡片/分组标题、`14.5–14` 正文与 Markdown、`13` 表单/列表主行、`12–12.5` 紧凑控件与元信息、`11–10.5` 微标签与快捷键提示 | 数字/时间/计数一律使用 `.monospacedDigit()`，代码使用 `.monospaced` |
| 间距 | `4` 图标与微调、`6–8` 同组控件与列表行距、`10–12` 表单行与区块内距、`14–16` 卡片内边距、`20–24` 栏边距与页面大区块 | 优先用间距和对齐替代线条 |
| 圆角 | `6–6.5` 滑块与微标签、`8` 输入框/按钮/下拉胶囊、`9` 分段底轨/悬浮工具条、`10` 备注容器/代码块/引用块/表格、`12` 快速新建与 Toast、`14` 顶层卡片 | 统一使用 `.continuous` 连续曲率圆角 |

---

## 6. 视觉与交互验收清单

每次调整视觉层或新增业务页后，按以下顺序验收：

1. **编译与单测零警告**：`swift build` 与 `swift test` 全绿（含 `MarkdownEditorTests` 中文 IME 组合、选区写回与多编辑器作用域测试）。
2. **双主题截图核对**：设置 `VITAL_PREVIEWS=/tmp/vital-previews` 运行 `WindowTests`，逐张审阅浅色与深色下的 `today`、`todos`、`schedule`、`inbox`、`reports`、`settings`、`quick-create`、`widget`、`sticky-alert`。
3. **线条体检**：确认布局代码中无新增 `Divider().overlay(Theme.hairline)`、无行间横线、静息控件无冗余 `1pt` 外框。
4. **明暗对比度与层级**：浅色下 `canvas → railSurface → surface → surfaceSubtle` 层次柔和清晰；深色下 `surfaceSubtle` 与 `surface`、分段滑块、焦点环和文本对比度均清晰可辨。
5. **交互回归**：确认中文拼音 IME 在标题与 `VitalMarkdownEditor` 中无吞字/抢焦点，窗口缩放（940px 窄窗到 1360px 宽窗）下无截断与重叠。
