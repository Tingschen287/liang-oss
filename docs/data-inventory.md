# Liang 数据清单（给界面设计用）

> 设计页面时以这份为准：每块数据能拿到什么、单位、多久更新一次、拿不到什么。
> 状态：✅ 本机已实测读到　🔧 数据层还在接（字段已确定）　❌ 拿不到
> 最后核对：2026-10-23，`liang-probe` 实测

## 2026-11-25 当前取数

- **Antigravity 用量**：agy 的 `transcript.jsonl` 现在按 `$.model` 分模型。日志缺 `model` 或写成 `null` 时照常计 tokens，归入「未标明的模型」。定义变了，agy 的读取键和日账本指纹随之更新；旧读键里源文件已不在盘的用量按文件回退保留。agy 不复用日账本里已结算的旧日期，同路径文件恢复后按库重算；其他来源的日账本、读取键和编码不变。不清库、不改 SQLite schema。
- **Kimi 用量**：只读 `${KIMI_CODE_HOME:-~/.kimi-code}/sessions/**/wire.jsonl` 的 `usage.record`，按日志原模型名显示在 Kimi 卡片和看板。OpenCode 自己的会话用量继续读本地 `opencode.db`。
- **「其他」组 Kimi Coding Plan**：「其他」分组里的「其他」分组卡片单独读取 `/coding/v1/usages`。只用钥匙串服务 `Liang Coding Plan` 下手动录入的 `kimi` 条目，批量导入脚本跳过 `kimi`。显示实际返回的 5 小时、本周、本月额度的剩余百分比和重置时间，随「其他」分组每 3 分钟刷新并遵守 429 退避。

## 0. 通用约定

- **主指标：增量 token = 非缓存输入 + 输出 + 缓存写入**。缓存读取占总量九成以上，单列，不参与着色。
- 数字统一 K / M / B；悬停可给精确值。
- 日期按本机时区切天。
- 额度统一表示成「剩余 %」+「重置时刻」+「窗口长度」；有金额的另带 已用 / 上限 / 剩余（美元或人民币）。
- 每块数据都带「取数时刻」，可以显示「x 分钟前」或「已过期」。

## 1. 额度（账号实时状态，不随时间窗口变）

| 来源 | 窗口 | 字段 | 刷新 | 状态 |
|---|---|---|---|---|
| **Claude** | 5 小时、每周、按模型每周（如 fable） | 剩余 %、重置时刻、套餐（claudeMax）、邮箱 | 读本地缓存，随 Claude Code 使用更新 | ✅ 48% / 84% / fable 100% |
| **Codex（ChatGPT）** | 5 小时、每周 | 剩余 %、重置时刻、邮箱 | 3 分钟 | ✅ 79% / 95% |
| **Antigravity** | 两组 × (5 小时、每周)：Gemini 组、Claude+GPT 组 | 剩余 %、重置时刻、套餐（GOOGLE AI PRO） | 3 分钟 | ✅ 全 100% |
| **Grok（团队）** | 每周 credits | 剩余 %、重置时刻；另有本月团队实付 $（Management Key） | 3 分钟 | 🔧 |
| **OpenCode Zen** | 无窗口，按量付费 | 可用余额 $、本月已花 $、本月每天 花费/token/请求数 | 3 分钟；需在 Liang 内登录一次，30 天有效 | 🔧 |

Claude 额度的说明：Liang 不联网查 Claude，只读 Claude Code 自己写在 `~/.claude.json` 里的缓存。Claude Code 不在运行时，这个数会停在最后一次的值；缓存里带抓取时刻，界面可以标「x 分钟前」。

## 2. 用量（来自本地会话日志，随时间窗口变）

每一条记录都能拆到：**日期 × 来源 × 模型 × 项目**，带 输入 / 输出 / 缓存写 / 缓存读 / 调用次数 / 估算成本。

| 来源 | 本机最早日期 | 迁移后历史可回溯到 | 状态 |
|---|---|---|---|
| Claude | 2026-10-10 | 2026-06-18（CC-Switch 时期）/ 08-25（官方） | ✅ 日志可读；历史导入 🔧 |
| Codex | 2026-06-08 | 同左 | 🔧 |
| Grok | 2026-08-25 | 更早（WSL 有 790 个会话） | 🔧 |
| Kimi CLI | 2026-08-19 | 同左 | ✅ 本地会话日志合入 OpenCode |
| OpenCode | — | — | ✅ 本地 `opencode.db`，同卡展示 Kimi CLI 用量 |
| Antigravity | 2026-10-29 | — | ✅ agy CLI 会话主文件 `transcript.jsonl`；模型取 `$.model`，缺名/null 归「未标明的模型」；`thinking` 是文字，不计入 |

能做的视图（旧看板都有）：日历热力图（一格一天）、周柱、累计；按模型排行、按项目排行（项目内按模型堆叠）；任意时间窗口（今天 / 本周 / 近 3 月 / 半年 / 一年）。

成本：Grok 用日志自带的真实花费；其余按公开价格表估算，带「≈」。订阅制（Claude、Codex、Kimi）的成本只是名义值，不是账单。

**窗口上限估计**：撞墙时刻往前一个窗口的用量均值，可放在额度条悬停里（Claude、Codex、Grok）。是估计，不是官方数字。

## 3. 部门 Coding Plan（独立弹窗）

| 平台 | 字段 | 状态 |
|---|---|---|
| MiniMax | 5 小时、每周 剩余 % + 重置时刻 | 🔧 需填 key |
| GLM | 额度窗口；有时带 MCP 额度 | 🔧 需填 key |
| DeepSeek | 各币种 可用余额 / 充值余额 / 赠金（无分母，不画百分比） | 🔧 需填 key |

## 4. VPS 流量

本计费周期 已用 GB / 套餐 GB / 百分比、重置日；每天按账号的堆叠柱。两个口径不能混：账单口径（网卡）≈ 账号口径（S-UI）× 2。10 分钟一次。🔧

## 5. 本机性能（2 秒一次）

| 指标 | 本机 | 状态 |
|---|---|---|
| CPU 使用率（总体 + 20 个逻辑核） | 可读 | 🔧 |
| 内存 已用 / 总量（对齐活动监视器）+ 内存压力（正常 / 警告 / 严重） | 可读，44.7 / 64 GB | 🔧 |
| 磁盘 读 / 写 MB/s | 可读 | 🔧 |
| CPU 温度 ℃ | 可读，约 48 ℃ | 🔧 |
| GPU 温度 ℃、显存已用（约值）/ 12 GB | 可读 | 🔧 |
| **GPU 使用率** | RTX 3060 第三方驱动不提供 | ❌ |

## 6. 拿不到或有延迟的

- GPU 使用率：拿不到（见上）。
- Grok 进行中的轮次：Grok 只在一轮结束才写用量，跑半小时的任务这半小时看不到。可以提示「N 轮进行中」。
- OpenCode Zen 余额：需要在 Liang 里登录；接口是控制台内部接口，OpenCode 改版可能失效（失效时显示「数据格式变了」，不显示 0）。
- Claude 额度：只有 Claude Code 跑过才会更新（见第 1 节）。
- Claude 的真实花费：订阅制，没有账单数，只有名义估算。

## 2026-10-26 更新

- **Kimi**：改读 Kimi Code CLI 的登录（`~/.kimi-code/credentials/kimi-code.json` 的 access_token + `device_id`），请求 `api.kimi.com/coding/v1/usages`，得 5 小时 / 本周 / 本月三个窗口与套餐名。token 只在 Kimi CLI 运行时续期，Liang 不刷新；过期时显示「登录过期 · 用一次 CLI 即恢复」。
- **Antigravity**：默认数据源改为 `agy -p /usage --output-format json`（不开对话、不耗 token，约 7 s），两组四个窗口：Gemini 5h / Gemini 周 / Claude/GPT 5h / Claude/GPT 周；失败时退回 App（本机语言服务）→ Cloud（Google）。CLI 路径没有套餐名。
- **Codex 用量**：会话日志被 Codex 压缩为 `rollout-*.jsonl.zst` 后照常读取（zstd）。
- **用量账本**：`~/.liang/logs.sqlite` 保存每个日志文件的续读位置与记录，重启只读追加部分；工具删除的旧会话记录保留。
- **24 小时按小时、按模型**：`UsageHistory.lastDay`，悬浮窗卡片的柱状图用。
- **消耗速率**：Liang 每 3 分钟的额度读数，近 1 小时内算 %/时；读数回升视为重置。

## 2026-10-26 晚：来源现状一览

| 组 | 来源 | 额度 | 用量明细（本地日志） |
|---|---|---|---|
| 个人 | Claude | `~/.claude.json` 缓存（5 小时 / 本周 / Fable，只读本地） | `~/.claude/projects/**/*.jsonl`，有价目表 |
| 个人 | Codex | app-server `account/rateLimits/read` | `rollout-*.jsonl(.zst)`，turn_context 补模型与项目，gpt-6.1-sol 价目 |
| 个人 | Grok | Grok Dashboard `usage-status?scope=user` 每周包含用量（cursor.com 会话 cookie，约 60 天） | `~/.grok/sessions/**/updates.jsonl` turn_completed，模型取 modelUsage 键 |
| 个人 | Kimi | 「其他」组 key（钥匙串）→ `/coding/v1/usages`，回落 CLI 登录 | `~/.kimi-code/sessions/**/wire.jsonl` usage.record（毫秒时间） |
| 个人 | Antigravity | `agy -p /usage`：Gemini / Claude·GPT 各 5h 与周 | `~/.gemini/antigravity-cli/**/transcript.jsonl`（只认 `.system_generated/logs/transcript.jsonl` 的 `PLANNER_RESPONSE`：input / output / cache_read，模型取 `$.model`，缺名/null 归「未标明的模型」）。不读 `chunks`、`transcript_full` |
| 个人 | OpenCode | 不接（免费） | `opencode.db`，本机暂无会话 |
| 其他 | Grok 团队 | Members 页 RSC 成员 includedPercentUsed 均值；回落 Management API 本月标价用量 | — |
| 其他 | MiniMax / GLM / DeepSeek | 「其他」组 key（钥匙串） | — |
| 本机 | 性能 | CPU / SMC 温度 / 内存 / 磁盘 / GPU（5 s） | — |
| 本机 | VPS | SSH `root@VPS` 跑 vps_probe.py：vnstat 计费流量 + 3x-ui 客户端 | — |

钥匙串服务名「Liang Coding Plan」下的条目：minimax、kimi、glm、deepseek、grok-management、grok-cursor-session。

## 历史导入（2026-10-26）

`liang-probe --import <来源> '<glob>'` 用该来源的解析规则把别处的日志读进账本（同一读取键，去重照常），并清掉它的按天缓存。

| 备份 | 范围 | 导入到 | 文件 / 记录 |
|---|---|---|---|
| 05.backup/cco/projects | 2026-08-20 – 09-29 | claude | 217 / 65,433 |
| 05.backup/windows-claude/dot-claude/projects | 2026-05-19 – 08-14 | claude | 14 / 94 |
| 05.backup/ccs/dot-claude/projects | 2026-08-13 – 10-09 | claude-code-3p（GLM / MiniMax / k3 / DeepSeek 经 Claude Code） | 127 / 18,124 |

未导入：WSL 的 `.claude`（与 Mac 本机 21,566 条消息完全重叠）、`.codex`（804 个会话全在 Mac）、`.grok`（902 轮全在 Mac）、`.kimi-code`（164 个会话全在 Mac）；ccs 的 `cache/claude-cli-nodejs`（CLI 缓存，非会话）；cc-switch.db（代理层汇总，与 ccs 会话重叠）；cco 的 `jobs/`（与本机读取范围一致，只读 projects）。
已知：ccs 中约 1,086 条 claude-* 记录（其中 463 条与 cco 同 ID）留在 claude-code-3p，跨来源不去重。
核对：按消息 ID 去重后按月汇总，账本与原始文件逐月一致（cco 8 月 11,893,778 / 9 月 125,433,178；ccs 8 月 15,210,790 / 9 月 290,190,612 / 10 月 22,499,211）。
