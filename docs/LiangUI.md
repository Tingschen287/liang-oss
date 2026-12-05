# LiangUI：可复用的额度界面包

2026-10-31 从量里拆出。别的 SwiftUI 应用（例如安排的 GUI 外壳）可以直接引入：额度圆环、悬停胶囊、来源明细卡片、「其他」分组卡片、完整看板，外观和量一致。

## 引入

```swift
// Package.swift
.package(path: "../liang"),            // 或量仓的 git 地址
// target 依赖
.product(name: "LiangUI", package: "liang"),
```

库产品 `LiangUI`（目标 `LiangUI`，`Sources/LiangUI/`），macOS 15。它只依赖 `Quotas`（额度和用量的值类型，自身没有依赖），**不依赖** `DataSources`、`Providers`，所以不会带进 SQLite、QuickJS、Subprocess、zstd。

## 边界：包里不取数

包里的视图只画现成的行（`QuotaRow`），不读文件、不读钥匙串、不发任何网络请求。数据从哪来由应用决定：

- 复用量的读取：依赖 `LiangKit`（`Providers` 等），照 `Sources/Liang/AppModel.swift` 的写法，把各家的读取结果装进 `QuotaRow`，实现 `QuotaDataSource`。
- 自己注入：任何能产出 `QuotaRow` 的东西都行（本机服务、合成数据）。`SyntheticQuotaModel` 是现成的合成数据源，供预览、测试和截图用。

Claude 的用量只读本机文件这条宪法在读取那一层，包不碰。`Tests/LiangUITests` 里有一个测试扫描包和示例的源码，出现网络、钥匙串、子进程字样就失败。

## 公开接口

数据（`QuotaData.swift`）

| 类型 | 作用 |
|---|---|
| `QuotaRow` | 一个来源的现状：`snapshot`（额度）、`staleness`（刷新失败时的过时状态）、`today`、`days`/`year`（按日）、`hours`（今天按小时）、`available`、`error`、`needsSignIn`、`isUsageOnly`、`colorsByModel` |
| `QuotaStaleness` / `QuotaRefreshFailure` | 上一次成功时间及失败原因类别（限流、超时、网络、解析、凭证、其他，或冷启动恢复的 `restored`）；界面据此变淡并显示 tooltip |
| `QuotaPlan` | 某个来源借用的外部套餐（可选，默认没有）。详情列出金额、期限和档位；圆环采用剩余比例最低的有限额度，可带 `staleness` |
| `QuotaDataSource` | 数据源协议（`@MainActor`，用 `@Observable` 类实现即可随数据刷新）：`rows`、`shownPersonal`、`showsOther`、`otherRows`、`otherTightest`、`otherStaleness`、`otherIsStale`、`otherCapturedAt`（这三个有默认实现，按「其他」分组最紧额度所在行推算）、`anyShownStale`、`shownStaleHelp`（汇总过时标记与 tooltip，有默认实现）、`tightest`、`lastRefresh`（只在至少一个来源刷新成功时推进）、`isRefreshing`、`wantsYear`、`plan(for:)`、`refresh()`、`showYear()` |
| `QuotaRingState` | 圆环状态协议：`hover`、`open`、`numbers`、`vertical` |
| `QuotaRingActions` | 圆环动作协议：`hover(_:_:)`、`toggle(_:)`、`close()`、`showFull()` |
| `UsageTotals` | 汇总条用的合计 |

视图

| 视图 | 作用 |
|---|---|
| `QuotaRings` | 一列圆环：每个来源一个，细线下是「其他」分组；**没有「量」字、没有外框、没有底色**。子视图并入外层 `VStack`/`HStack` 的布局，可以和设置、明暗按钮排在同一组里 |
| `QuotaRingStack` | `QuotaRings` 套上自己的 `VStack`/`HStack`（按 `state.vertical`），单独用时更省事 |
| `QuotaRing` | 单个圆环，来源标识在中间；`lineWidth:` 默认 3，放进侧栏的小圆环可以传更细的 |
| `QuotaDetailView` | 开着卡片就画卡片（来源明细卡片或「其他」分组卡片），只悬停就画一行额度胶囊，都没有则为空。卡片的 ⋯ 菜单由 `menu:` 传入，「完整看板」按钮调 `actions.showFull()` |
| `FullDashboardView` | 完整看板：时间范围、七格汇总、每个来源的热力图、排行。`slots:` 在排行下加自己的卡片；`showsBrandMark: false` 去掉标题里的「量」字；`minimumSize:` 默认 1100×720，传 `nil` 则铺满给定空间；`onClose:` 给了就在标题左边放返回按钮（Esc 同效），给在应用里原地换出看板、关掉回到原处的场景用，右侧的时间范围、数据时间、刷新不受挤压；`headerHeight:` 让标题行贴顶、取应用自己的栏高，标题与应用其他栏的中线对齐 |
| `LiangMark` | 「量」字标记，按最紧的额度灌满；圆环不用它 |
| `DayStats`、`Stat`、`SettingsMenu`、`SourceLogo`、`ModelLogo` | 量的面板也在用的小部件 |

样式与格式：`Theme`（配色）、`Format`、`QuotaText`、`ModelColors`、`QuietStyle`、`PillStyle`、`QuotaRingMetrics`。

配色（安排 n079）：白底、浅灰面板与细线、近黑文字、明暗中性强调色保留统一配色。按 owner 2026-11-06 真机反馈，用量图形恢复量原本的配色：完整看板热力图按来源色和四档透明度（28%、52%、76%、100%），「全部」为黏土色，空格也恢复原有暖灰；图例默认显示「全部」色阶，悬停某来源格子时跟随来源。明细小时柱及其悬停提示按来源色分深浅，OpenCode 按 `ModelColors` 模型厂商色；看板排行按模型、来源或项目原色并恢复底轨，量面板来源柱按来源色，VPS 柱按原账号色和无明细灰色。`Tests/LiangUITests/PaletteTests.swift` 检查明暗来源、模型和排行配色、空格对比度与中性外壳配色。

`QuotaText.hoverText(row:plan:)`、`QuotaText.otherHoverText(_:)` 把悬停胶囊的内容写成一行纯文本（过时说明另起一行），给想用系统 tooltip 代替胶囊的应用。

状态存哪：看板的时间范围和排行方式存在 `UserDefaults`（键 `full.range`、`full.rank`，和量原来一样）；圆环是否显示数字、悬浮窗位置由应用自己存。

## 最小用法

```swift
@State var model = SyntheticQuotaModel()            // 或你自己的 QuotaDataSource
@State var state = SyntheticRingState()             // 或你自己的 QuotaRingState
...
let actions = SyntheticRingActions(state: state)    // 或你自己的 QuotaRingActions
HStack {
    VStack { Spacer(); QuotaRingStack(model: model, state: state, actions: actions) }
    ZStack { content; QuotaDetailView(model: model, state: state, actions: actions) }
}
```

完整的一个在 `Sources/LiangUIDemo/`（`swift run LiangUIDemo`；`LIANG_UI_DEMO_RENDER=<目录>` 离屏画出各屏的浅色和深色图后退出）。

## 量里怎么用它

`Sources/Liang/` 只剩量自己的部分：`AppModel`（读取、刷新，实现 `QuotaDataSource`）、`FloatController`/`CapsuleView`（悬浮胶囊的窗口、拖动、贴边；带「量」字的头部和外框在这里）、`PanelView`（菜单栏面板）、VPS 和本机性能。`FullWindowView` 只是 `FullDashboardView` 加上 VPS 卡片。

## 外观回归怎么查

`LIANG_RENDER_SYNTHETIC=<目录>` 让量用合成数据画出胶囊、悬停、各张卡片、面板、完整看板（1280×820、2000×1100、带悬停的格子）的浅色和深色图后退出，不读任何数据源。改界面前后各跑一次，逐像素比较。拆包时 36 张图逐像素一致。
