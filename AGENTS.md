# AGENTS.md — Liang

给 Claude Code、Codex 等 agent 读。进本仓先读 `README.md` 和 `CHANGELOG.md`，看现状。

## 硬规则

- **宪法**：Claude 的用量、额度、账号状态只读本机文件。
  - 任何代码都不许请求 Claude 或 Anthropic 的网络接口。
  - 也不许在后台跑 `claude /usage` 或 SDK 的 `get_usage` 代查。
- **key 只存钥匙串**，服务名 `Liang Coding Plan`，由用户自己用 `security` 写入。
  - 不要把 key、token 打印出来、写进文件或提交。
- **界面由用户设计**：先出设计稿让用户确认，再写 SwiftUI。
- **不要永久删除文件**：替换旧版本时移到 `~/.Trash`。`scripts/install.sh` 已经这样做。
- **回复用中文**。

## 常用命令

| 要做什么 | 命令 |
|---|---|
| 编译 | `swift build -c release` |
| 装到本机并重启 | `scripts/install.sh` |
| 出发版包（要先打标签、工作区干净） | `scripts/release.sh` |
| 重新生成图标 | `scripts/make-icon.sh` |
| 不截屏核对完整看板外观 | 见下 |

核对完整看板外观时，运行：

```bash
open -a /Applications/Liang.app --env LIANG_RENDER_FULL=/某处/full.png
```

它会画出浅色和深色两张图，深色的文件名带 `-dark.png`。

本仓接进 Package 的测试 target：`DataSourcesTests`（取数）、`LiangUITests`（界面包）、`LiangTests`（量的刷新与持久化）。`Modules/Providers/Tests` 和 `Modules/Quotas/Tests` 是上游留下的，没接进 Package，Providers 的那批已经编译不过。改完靠以下方式验证：

- 编译通过
- `liang-probe`
- 上面的离屏渲染，和 `LIANG_RENDER_SYNTHETIC`（合成数据，改界面前后逐像素比较）
- `swift test --filter LiangUITests`；本机只有 CLT 26.3 时要加参数：
  `-Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays -Xlinker -F -Xlinker <同一目录> -Xlinker -rpath -Xlinker <同一目录>`

界面（圆环、卡片、完整看板、配色）在 `Sources/LiangUI/`，是可被别的应用引入的库，只画 `QuotaRow`，**不取数**；接口见 `docs/LiangUI.md`。改它不要加任何取数、网络、钥匙串代码。

另外几个调试开关：

- `LIANG_FLOAT_OPEN=<来源 id>`：启动时直接打开那张明细卡片。
- `LIANG_HOVER=<来源 id 或 all 或 vps>:<倒数第几天>`：配合 `LIANG_RENDER_FULL`，让图里那一天处于悬停状态，用来核对冒泡。
- `LIANG_PERF_LOG`：打印卡片的位置信息。
- `LIANG_RENDER_PROMO=<目录>`：画出宣传配图用的面板、悬浮胶囊、Claude 和 Codex 卡片、水位条、完整看板，各有浅色和深色。
- `LIANG_PROMO`：隐藏只属于本机的内容（VPS、「其他」分组），出宣传图时和上一个开关一起用。
- `LIANG_RENDER_SYNTHETIC=<目录>`：用合成数据画出胶囊、悬停、卡片、面板、完整看板的浅色和深色图后退出，不读任何数据源。
- `LIANG_RENDER_SCALE=<倍数>`：离屏渲染的像素倍率，默认 2。宣传图要裁切放大时用 4，文字才清楚。

## 提交

- 格式：`[AI开发]<type>(liang): 标题`。
- 正文写“根因分析”和“修改方案”两段。
- 末尾加 `Co-Authored-By` 行。
- 每做完一步就提交并推送到 main。
- 用户可见的改动记进 `CHANGELOG.md` 的“未发布”。
- 已知问题有变化，就更新 `README.md`。

## 发版

1. 把 CHANGELOG 的“未发布”改成新版本号和日期。
2. 打标签并推送。
3. 运行 `scripts/release.sh`，得到 `build/Liang-<tag>.zip`。
