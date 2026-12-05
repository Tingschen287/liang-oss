# Liang 量

**English** · [简体中文](README.zh-CN.md)

Liang tracks AI usage from your Mac’s menu bar. While you’re coding with Claude Code, Codex or another tool, the rings at the edge of your screen show how much quota you have left. Open the dashboard to see which models and projects you used most.

<p align="center"><img src="docs/screenshots/quota-rings.png" alt="Floating bar showing the remaining quota or daily usage for each tool" width="720"></p>

## How much quota is left?

Click a ring to see when each limit resets. In this example, Codex has 91% of its five-hour allowance and 64% of its weekly allowance left. Each bar in the chart represents an hour, so you can spot the busiest part of your day.

<p align="center"><img src="docs/screenshots/codex-detail.png" alt="Codex’s five-hour and weekly allowances above a chart of today’s usage by hour" width="350"></p>

## Where did my usage go?

The dashboard brings your tools together. Each square is one day, and darker squares mean heavier usage. Rank usage by model, project or tool to see what accounted for the most. Costs marked as estimates use the model’s listed price.

![Usage totals, daily heatmaps and a ranking of models in the dashboard](docs/screenshots/usage-dashboard.png)

These screenshots show the Mac app with sample data.

## Which tools does it track?

Liang reads local usage records for Claude Code, Codex, Grok, Kimi Code, Antigravity and OpenCode. The quotas you can see depend on your plan. You can also track a coding plan or VPS bandwidth, and check your Mac’s CPU and memory usage from the menu bar.

For Claude, Liang reads usage and quota information only from local files. For other plans, it can query the provider you configure. Keys for those requests are stored in macOS Keychain. [Data sources (Chinese)](docs/data-inventory.md)

## Install on Mac

Liang runs on Intel and Apple silicon Macs with macOS 15 or later. To build from source, you’ll need the Xcode 26 Command Line Tools, the macOS 26 SDK and Swift 6.2. Run this command from the repository directory.

```sh
./scripts/install.sh
```

The script installs Liang in Applications and opens it. If you already have the ZIP package, unzip it and drag `Liang.app` into Applications. [Setup guide (Chinese)](docs/安装说明.md) · [Setup for AI assistants (Chinese)](docs/agent安装说明.md)

## About Liang

This is the public source edition of Liang. If you use a Grok team plan, replace the team and user IDs in its configuration with your own. The data layer is based on ClaudeBar and is licensed under Apache 2.0. [Upstream](UPSTREAM.md) · [Notices](NOTICE) · [License](LICENSE)

[Changelog](CHANGELOG.md) · [UI components](docs/LiangUI.md) · [Shared data model](docs/LiangCore.md) · [Development guidelines](AGENTS.md)
