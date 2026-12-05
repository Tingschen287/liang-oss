# Liang 量

Mac 菜单栏 AI 用量看板：各 AI CLI 的 token 用量、套餐额度、Coding Plan、VPS 流量、本机性能。

> 这是个人项目「量」的公开快照（历史已重置为单个初始提交），用于展示代码；仅支持 macOS 15+。

- 上游来源：数据层 fork 自 [tddworks/ClaudeBar](https://github.com/tddworks/ClaudeBar)（Apache-2.0），见 `UPSTREAM.md`、`NOTICE`、`LICENSE`
- 版本记录：`CHANGELOG.md`；agent 规则：`AGENTS.md`
- 安装：`docs/安装说明.md`（给人）、`docs/agent安装说明.md`（给 agent）；本机用 `scripts/install.sh`
- 界面库接口：`docs/LiangUI.md`；共享数据模型：`docs/LiangCore.md`；数据清单：`docs/data-inventory.md`

## 公开版说明

- 所有 key 只存 macOS 钥匙串（服务名 `Liang Coding Plan`），仓库里没有任何凭据。
- `Modules/Providers/Resources/Providers/grok.json`、`grok-team.json` 里的团队 / 用户 ID 是占位符
  （`YOUR_CURSOR_TEAM_ID`、`YOUR_SYNCED_USER_ID`、`YOUR_XAI_TEAM_ID`），自用时换成自己的值。
- `scripts/import-coding-plan-keys.sh` 需要显式传入 key 清单文件路径。
- 与原私有仓库相比，去掉了一个只在内网可用的额度来源及其文档。

## 硬规则

Claude 的用量、额度、账号状态只读本地文件，**任何代码都不许请求 Claude/Anthropic 网络接口**，
也不许后台跑 `claude /usage` 让 CLI 代查。

## 构建

需要 Command Line Tools for Xcode 26（macOS 26 SDK + Swift 6.2）。

```bash
swift build
```
