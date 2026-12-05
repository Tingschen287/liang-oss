# 量 Liang

[English](README.md) · **简体中文**

量是 Mac 菜单栏里的 AI 用量表。用 Claude Code、Codex 等工具写代码时，看一眼屏幕边上的圆环，就知道套餐还剩多少。想知道用量花在哪个模型、哪个项目上，再打开完整看板。

<p align="center"><img src="docs/screenshots/quota-rings.png" alt="悬浮条上的圆环显示各工具的剩余额度或今日用量" width="720"></p>

## 今天还剩多少额度？

点一下圆环，就能看到各档额度还剩多少、什么时候重置。图里 Codex 的 5 小时额度还剩 91%，本周额度还剩 64%。下面每根柱子代表一个小时，可以看出今天什么时候用得最多。

<p align="center"><img src="docs/screenshots/codex-detail.png" alt="Codex 的 5 小时和每周剩余额度，下方是今天每小时的用量" width="350"></p>

## 最近用量花在哪儿？

完整看板把不同工具的记录放在一起。日历里每一格是一天，颜色越深，用量越高。旁边的排行可以按模型、项目或工具切换。看费用时，标为估算的数字是按模型价格算出的参考值。

![完整看板，包含用量汇总、每日热力图和模型排行](docs/screenshots/usage-dashboard.png)

以上截图均由量的 Mac 界面生成，使用示例数据。

## 支持哪些工具？

Claude Code、Codex、Grok、Kimi Code、Antigravity 和 OpenCode。用量来自本机记录，能看到哪些额度取决于各家的套餐。还可以按需配置 Coding Plan 和 VPS 流量，或在菜单栏面板查看本机 CPU 和内存。

Claude 的用量和额度只读本机记录。其他套餐可按配置向对应服务查询，查询用的密钥保存在 macOS 钥匙串。[数据来源](docs/data-inventory.md)

## 在 Mac 上安装

支持 macOS 15 或更新版本，Intel 和 Apple 芯片都可以用。从源码安装需要 Xcode 26 命令行工具、macOS 26 SDK 和 Swift 6.2。在仓库目录运行下面的命令即可安装。

```sh
./scripts/install.sh
```

脚本会把量装进「应用程序」并打开。如果手上已有 ZIP 安装包，可以直接解压后把 `Liang.app` 拖进「应用程序」。[安装与首次设置](docs/安装说明.md) · [给 AI 助手的安装说明](docs/agent安装说明.md)

## 关于项目

这是量的公开源码版本。配置 Grok 团队套餐时，需要把配置里的团队和用户标识换成自己的。数据层基于 ClaudeBar，采用 Apache-2.0 许可。[上游来源](UPSTREAM.md) · [版权声明](NOTICE) · [许可证](LICENSE)

[更新记录](CHANGELOG.md) · [界面组件](docs/LiangUI.md) · [共享数据模型](docs/LiangCore.md) · [开发约定](AGENTS.md)
