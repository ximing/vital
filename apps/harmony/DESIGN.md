# Vital 鸿蒙端界面规范

应用以内容为主。列表中先看到标题与时间，打开详情后再展示编辑操作。一个区域只突出一个提交动作，能在一行表达的设置保持一行。对齐和留白先于分隔线，连续的内容共用背景。

| 待办 | 编辑 | 快速新建 |
| --- | --- | --- |
| ![按日期分组的待办](../../docs/screenshots/harmony-todos.jpg) | ![标题、状态与时间](../../docs/screenshots/harmony-editor.jpg) | ![快速新建面板](../../docs/screenshots/harmony-quick.jpg) |

## 尺寸与层级

从 [Tokens.ts](entry/src/main/ets/design/Tokens.ts) 取值。尺寸使用 vp，字体使用 fp。[应用字号配置](AppScope/resources/base/profile/configuration.json)按[华为应用配置说明](https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/app-configuration-file/)开启跟随系统，当前最大放大到 130%。下表中的可见高度是默认字体下的最小值。长文案和大字号需要额外空间时允许控件增高。

| 控件 | 可见部分 | 最小触控范围 | 用法 |
| --- | --- | --- | --- |
| 主操作与次操作 | 36 高，圆角 9 | 44 高 | 完成编辑、保存、返回上一步 |
| 轻量操作 | 30 高，圆角 9 | 40 × 40 | 筛选、编辑、切换日期 |
| 互斥选项 | 选中面 28 高，底轨 34 高 | 每项 40 × 40 | 任务状态、优先级、复盘周期 |
| 图标按钮 | 图标 18，主操作底色直径 36 | 44 × 44 | 添加、查找、关闭、提交 |
| 设置行 | 图标 18，标题 15 fp | 整行至少 46 高 | 导航、当前值、次要说明 |

可点击区域由外层原生按钮占位，内层绘制文字和底色。相邻操作各自占位，避免扩大响应区域导致重叠。触控尺寸取舍可参阅[华为关于点击热区的说明](https://developer.huawei.com/consumer/cn/forum/topic/0203202123897851534?fid=0102104600515103427)。

- **字体**　24 用于重点日期，20 用于页面标题，17 用于分组标题，15 用于正文，14 用于操作标签，13 用于紧凑控件，12 和 11 用于时间与辅助信息。阅读页按正文阅读场景调整字级和行距。
- **间距**　4 用于组件内部微调，8 用于相关项，12 用于图标与文字，16 用于手机页边，20 和 24 用于大区块。控件所在的透明热区本身已经包含部分间距。
- **圆角**　小标识 6，操作 9，输入框 10，容器 14。圆形留给头像、完成状态、单图标提交按钮。连续表单按字段分组，避免每项单独包卡。

## 颜色与状态

浅色与深色共用资源名。调整时同时更新[浅色](entry/src/main/resources/base/element/color.json)和[深色](entry/src/main/resources/dark/element/color.json)，业务视图通过 `$r('app.color.…')` 读取。

| 语义 | 资源 | 浅色 | 深色 |
| --- | --- | --- | --- |
| 窗口背景 | canvas | #F3F5F2 | #0F1210 |
| 内容表面 | surface | #FFFFFF | #161B18 |
| 正文 | ink | #1B211D | #ECEFEB |
| 辅助文字 | muted | #4F5A52 | #ABB5AC |
| 主要操作 | accent / onAccent | #186E47 / #FFFFFF | #5FD3A1 / #0B1D15 |
| 列表选中 | selected | #EAF4EE | #1C3529 |
| 警示与错误 | danger | #B93834 | #F5918A |

优先级、异常与选中状态需要配合文字、形状或无障碍描述。选中态使用浅底、字重及 `accessibilitySelected`。正在提交时禁用重复触发。错误保留在相应输入附近，保留已有草稿。阅读示例见[深色双栏](../../docs/screenshots/harmony-reader-dark.jpg)。

## 复用组件

| 模块 | 约定 |
| --- | --- |
| [Controls.ets](entry/src/main/ets/design/Controls.ets) | 用 `VAction` 表达文字操作。主要提交用 `primary`，同组次要提交用 `secondary`，普通工具用 `soft`，局部切换用 `choice`，低强调文字用 `plain`。危险动作显式传 `danger` |
| [Controls.ets](entry/src/main/ets/design/Controls.ets) | `VIconButton` 必填动作名称。互斥选择用 `VSegment`，按 `VSegmentMetrics` 计算最小宽度。四项至少占 176 vp，更窄的容器需把标签移到选择器上方 |
| [Rows.ets](entry/src/main/ets/design/Rows.ets) | 用 `VMenuRow` 表达可进入的整行设置。头像用 `VAvatar`，无法加载时回退到名字首字符 |
| [Brand.ets](entry/src/main/ets/design/Brand.ets) | `VBrand` 引用与[共享标志](../../packages/tokens/src/logo.svg)同路径的明暗两份 SVG |
| [EntryFrame.ets](entry/src/main/ets/design/EntryFrame.ets) | 隐私提示、登录和引导共用入口布局。宽窗口并排展示品牌与表单，折痕优先于宽度断点 |
| [Scrolling.ets](entry/src/main/ets/design/Scrolling.ets) | 滚动页和列表共用原生回弹效果。独立页面用 `VScroll.page`，嵌套横排、小时格和新建面板用 `VScroll.nested` |
| [Navigation.ets](entry/src/main/ets/design/Navigation.ets) | 统一底部导航与侧栏图标、选中状态及点击处理。页面栈与会话由 [Index.ets](entry/src/main/ets/pages/Index.ets) 管理 |

新增业务页优先组合现有控件。数据请求、页面跳转和草稿保存在业务组件中，通用控件接收状态与回调。下面的按钮由页面给出禁用条件和提交动作。

```ts
VAction({
  label: '保存',
  mode: 'primary',
  disabled: this.saving,
  tap: () => { this.save() }
})
```

## 窗口与折痕

以[可用窗口](entry/src/main/ets/core/Workspace.ts)判断布局。小于 600 vp 时显示单栏，600 vp 起并排列表与详情，840 vp 起使用紧凑侧栏，1200 vp 起显示带文字的侧栏。列表和编辑区按各自可用宽度排版。展开、收起或拖动分隔线时，保留页面标识、选中项和正在输入的内容。

[快速新建](../../docs/screenshots/harmony-quick.jpg)使用 ArkUI [半模态面板](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/ts-universal-attributes-sheet-transition/)，普通窗口最大宽度 480 vp。遇到有效竖向折痕时，[输入与提交置于左栏，附加选项置于右栏](../../docs/screenshots/harmony-quick-fold.jpg)。侧栏和底栏都应在内容区之外占位。

「今天」里，同排线程卡片的高度由内容最多的卡片决定。标题顶部对齐，待办与资料数底部对齐。摘要、下一步和更新状态随文字大小自然排版。

文字变大时把标签和统计数字视作一个整体，按组换行。时间列预留至少 44 vp，允许随字宽增长。日程块的高度表示时长，按实际行高决定能显示几行。高度不足 24 vp 的短时段用 12 vp 单行摘要，完整标题可在下方列表、任务详情或通过无障碍描述查看。示例见[放大文字后的双栏](../../docs/screenshots/harmony-typography.jpg)。

## 系统栏与滚动

窗口使用 [ArkUI 组件安全区](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-guides/arkts-develop-apply-immersive-effects/)。用 `expandSafeArea` 延伸背景，标题、正文和点击区域留在安全区内。状态栏透明，图标和时间随应用实际配色使用黑色或白色。不要给页面写死状态栏高度。

隐私政策、联系反馈和注销说明共用[全屏模态页面](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/ts-universal-attributes-modal-transition/)，显式打开 `enableSafeArea`。标题和关闭按钮放在滚动区域外，避免阅读长文时丢失退出入口。

`Scroll` 与 `List` 统一使用[原生边缘反馈](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/ts-container-scrollable-common/)。独立页面即使内容较短也可以回弹。横排筛选、日程时间格和快速新建面板只在内容超过容器时启用，避免抢占外层手势。

## 更改后的检查

在 `apps/harmony` 运行以下命令。预览在临时工程使用示例数据，输出图片仅用于布局与交互检查。

```bash
node --test tests/*.test.mjs
node scripts/preview.mjs policy /tmp/vital-policy.jpg 280x620 360x780 720x900 840x780 1200x800
DARK=1 VITAL_TEXT_SCALE=1.3 node scripts/preview.mjs policyFold /tmp/vital-policy-fold.jpg 720x900
node scripts/preview.mjs support /tmp/vital-support.jpg 360x780 840x780 1200x800
node scripts/preview.mjs task /tmp/vital-task.jpg 280x620 360x780 840x780 1200x800
DARK=1 node scripts/preview.mjs task /tmp/vital-dark.jpg 360x780 840x780
node scripts/preview.mjs navigation /tmp/vital-path.jpg 360x780 720x900 1200x800
node scripts/preview.mjs resize /tmp/vital-resize.jpg
node scripts/preview.mjs quickFold /tmp/vital-crease.jpg 720x900
VITAL_TEXT_SCALE=1.3 node scripts/preview.mjs today /tmp/vital-today-large.jpg 280x620 720x900
node scripts/preview.mjs todayThreads /tmp/vital-threads.jpg 360x780 720x900 1600x960
DARK=1 VITAL_TEXT_SCALE=1.3 node scripts/preview.mjs todayThreads /tmp/vital-threads-large.jpg 280x620 720x900
DARK=1 VITAL_TEXT_SCALE=1.15 node scripts/preview.mjs navigation /tmp/vital-flow-lg.jpg 280x620 840x780
```

`VITAL_TEXT_SCALE` 只在预览副本中放大文字尺寸与 fp 行高。支持 1、1.15 和 1.3，保持 vp 布局和点击范围不变。它用于排查挤压和截断。系统字号切换和辅助功能仍在真机验收。

[设计测试](tests/design.test.mjs)检查明暗主题常用文字组合的对比度、控件最小尺寸、分段选项宽度、组件复用与标志路径。[预览隔离测试](tests/preview.test.mjs)验证各入口只在副本使用示例账号与模拟点击。再逐帧核对任务草稿和选中状态，检查主要操作在窄窗下能否完整展示。正式发布前按[真机清单](PARITY.md#尚需验收的场景)复核软键盘、大字号、物理折叠和分屏。
