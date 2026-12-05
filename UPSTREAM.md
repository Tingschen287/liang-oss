# 上游来源

数据层 fork 自 [tddworks/ClaudeBar](https://github.com/tddworks/ClaudeBar)（Apache-2.0）的 ClaudeBarKit。

| 项 | 值 |
|---|---|
| 上游提交 | `5f16691f153d139188bddead39c0f63b60d021d6`（2026-10-23） |
| 取用模块 | `Modules/{Quotas,Diagnostics,DataSources,Providers}`、`Vendor/{CQuickJS,CSQLite}` |
| 未取用 | App 外壳（Tuist/SwiftUI）、`AWSClients`、`Leaderboard`、`Sources/` |
| 许可 | 上游 `LICENSE`、`NOTICE` 原样保留；本仓对这些文件的修改见 git 历史 |

首个提交是上游原样代码，之后的每处改动都能在 diff 里看到。
