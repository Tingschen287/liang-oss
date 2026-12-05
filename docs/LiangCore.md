# 共享额度模型 LiangCore

`LiangCore` 提供量 App 和其他 macOS 应用共用的额度刷新、账号归属、快照恢复与本地用量历史。界面仍由 `LiangUI` 画；库不会自动启动定时器，调用方决定刷新频率。项目依赖量仓时，添加 `LiangCore`、`LiangKit` 和 `LiangUI` 产品；需要构造替身来源时，`LiangCore` 产品也提供 `LiangSupport` 的内存设置实现。

```swift
import LiangCore

// 必须在 MainActor 上构造和调用。
let model = QuotaModel()
await model.refresh() // 自动刷新；用户点击时用 refresh(manual: true)
let rows = model.rows                  // 每行的额度、过时状态和最近 30 天/今日小时记录
await model.showYear()                 // 按需读取近一年；后续刷新也会更新
```

`QuotaModel` 是可观察对象；`rows` 是 `LiangUI.QuotaRow`，可交给自己的 `QuotaDataSource` 适配。`lastRefresh` 仅在至少一个来源成功时更新；`lastAttempt` 每次完成刷新后更新；`isRefreshing` 和 `wantsYear` 表示当前进度。并发刷新调用等待同一次刷新。

生产初始化与量 App 共用 `ProviderFactory`、来源顺序、实际应答来源的归属及磁盘存储。默认快照位于 `~/.liang/quota-snapshots.json`；通常冷启动恢复的额度带过时标记，Go 在最后成功未满 15 分钟且没有真实失败时保持新鲜；失败时只尝试本轮确认仍持有的账号。已存账号指纹是摘要而非匿名化，已知候选账号仍可能被比对。无凭证来源按本机用户名归属，不区分该本机用户下切换的 Antigravity Google 账号。

Go 的共享模型自动额度刷新最多每 15 分钟一轮（`QuotaRefreshPolicy.automaticInterval`）。`refresh()` 用于启动和定时，`refresh(manual: true)` 用于用户点击；手动刷新可绕过此间隔，不能绕过 429 退避。间隔从最近一次额度尝试计算（手动尝试也重置间隔），不影响本地用量历史刷新。未到点直接复用当前凭据归属的快照，不制造失败或过时状态；最近 15 分钟内的持久化成功快照可在冷启动直接复用。已有真实失败仍保留失败标记，换 key 或删 key 不复用原快照。

## 离线注入

使用 `QuotaModel(providers:sourceIDs:snapshots:now:)` 注入来源、顺序、存储与模型时钟。`LastSuccessfulSnapshots(url:)` 可指向测试临时目录，传 `nil` 则只放内存。只会为 `sourceIDs` 中的 provider 查询归属和读取数据。

每个 `Providers.Provider` 可通过其 `makeDataSource` 闭包注入 `DataSources.make` 的测试重载：传入替身 `NetworkClient`、`CLIExecutor`、RPC transport 和 `security` 命令，指定临时 `homeDirectory`、空的 `environment` 及替身 `now`。`security` 替身接收命令参数并返回模拟结果，无须读取真实钥匙串。`usageHistory` 可注入使用 `DataSources.makeUsageLog` 构造的 `UsageHistory`，为日志指定临时 home、时钟及可选的测试账本。模型时钟控制 `lastAttempt` / `lastRefresh` 和自动额度刷新间隔；来源映射和历史也要分别传入相同测试时钟。按六小时时限判断一行是否过时，可调用 `QuotaRow.isStale(at:)` 并传入替身时钟时间；原有 `isStale` 属性仍使用系统时间。完整的可运行示例见 `Tests/LiangTests/SharedQuotaModelTests.swift`。

`LastSuccessfulSnapshots` 同时公开存取 API。直接调用 `merging` 时，失败行里的快照必须为空，除非调用方已经确认它属于当前仍持有的账号；一般应调用 `QuotaModel.refresh()`，由共享模型完成归属与合并。

`QuotaModel(syntheticRows:lastRefresh:wantsYear:)` 用于不构造来源的预览及离屏渲染。生产的 Claude 用量仍遵守仓库约束，只读本机文件；共享库不会改变原有来源定义和钥匙串服务规则。

## OpenCode Go

`opencode-go` 同时提供本地用量历史和网络额度，已不在 `usageOnly` 集合。它使用同一个来源 id 保存 Go 三窗口快照。`QuotaRow.quotaUnavailable` 区分“已有本地用量，但没有额度凭据”，卡片此时显示「本机未配置」。

Go 的 `credential.openCodeGo` 查找由数据层执行，读取 OpenCode v2 SQLite 的当前启用账号，未迁移的旧版才读 `auth.json`；不会运行 CLI、复制或写回 key。与其它来源一样，可通过 `DataSources.make` 注入临时 home、空环境、替身网络和时钟。Go 复用同一套带文件锁的 429 退避，独立记录 `~/Library/Application Support/Liang/opencode-go-throttle.json`，只存时间戳。`liang-probe opencode-go` 只报告已用百分比与重置时间，失败区分未配置、凭据读取失败、网络或 DNS 失败（仅数字错误码）、HTTP 状态码、解析失败；不报告账号、凭据、URL 或原始异常。
