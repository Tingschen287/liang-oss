# Liang 安装说明（给 AI agent）

> 把这份文件交给你的 Claude Code / Codex 等 agent，说一句“按这份说明帮我装 Liang”。
> 下面是写给 agent 的执行步骤。人看的版本是《安装说明.md》。

## 你要做的事

在这台 Mac 上安装 Liang（菜单栏里看 AI agent token 用量和额度的小工具），让它正常运行，最后向用户报告结果。

Liang 只读本机文件，不需要任何账号、key 或网络配置。它会自动识别本机的 Claude Code、Codex、Grok、Kimi Code、Antigravity、OpenCode。

## 规则

- 不要永久删除任何文件。要替换旧版本时，移到废纸篓（`~/.Trash`）。
- 第 6 步会改用户自己的 Claude Code 状态栏脚本，属于全局配置：先把改动给用户看，得到同意再改。用户没有状态栏脚本时跳过这一步，不要新建。
- 任何一步失败，停下来把完整报错告诉用户，不要自己换别的办法绕过。

## 步骤

### 1. 检查系统

```bash
sw_vers -productVersion
```

需要 15.0 或更高。低于 15 就停下，告诉用户 Liang 需要 macOS 15。

### 2. 找到安装包

```bash
ls -t ~/Downloads/Liang-v*.zip 2>/dev/null | head -1
```

找不到就问用户安装包放在哪里。下面用 `ZIP` 指这个路径。

### 3. 处理旧版本（没有就跳过）

```bash
if [ -d /Applications/Liang.app ]; then
  osascript -e 'quit app "Liang"' 2>/dev/null; sleep 2
  mv /Applications/Liang.app ~/.Trash/"Liang $(date +%Y%m%d-%H%M%S).app"
fi
```

### 4. 安装并解除隔离

```bash
ditto -x -k "$ZIP" /Applications/
xattr -dr com.apple.quarantine /Applications/Liang.app
codesign --verify --deep --strict /Applications/Liang.app && echo ok
```

Liang 没有经过 Apple 公证，`xattr` 这一行是为了让系统允许它打开。`codesign` 应输出 `ok`（这是本机签名，验证包没有损坏）。

### 5. 打开并确认在运行

```bash
open /Applications/Liang.app
sleep 5
pgrep -x Liang && echo running
```

打开后会弹窗问“让 Liang 开机自动启动吗？”，提醒用户自己选择。

确认 `running` 后，告诉用户：屏幕右上角菜单栏会出现一个“量”字，点开是用量面板；屏幕边上会出现一个悬浮胶囊，每个识别到的 agent 一个圆环。

### 6. 可选：让 Claude 额度更及时

只在用户用 Claude Code 且有 Pro / Max 订阅时有意义。Claude Code 只在打开用量页时才把额度存到本机，加上这段之后，Liang 能拿到每次对话后的最新额度。

先看用户有没有自定义状态栏：

```bash
python3 -c "import json,os;print(json.load(open(os.path.expanduser('~/.claude/settings.json'))).get('statusLine'))"
```

- 输出 `None`，或者状态栏命令不是 Python 脚本：跳过这一步，告诉用户可以不做。
- 是 Python 脚本：在脚本读到 stdin JSON（通常是 `data = json.load(sys.stdin)`）之后，加入下面的函数并调用 `keep_rate_limits(data)`。**改之前把改动给用户看，同意后再改**。

```python
import json, os, time
from pathlib import Path

def keep_rate_limits(data):
    """把 Claude Code 传给状态栏的 rate_limits 存到本机，供 Liang 读取。只写本地文件，不联网。"""
    try:
        limits = data.get("rate_limits") or {}
        kept = {"capturedAtMs": int(time.time() * 1000)}
        for key in ("five_hour", "seven_day"):
            w = limits.get(key) or {}
            if w.get("used_percentage") is not None:
                kept[key] = {"used_percentage": w["used_percentage"], "resets_at": w.get("resets_at")}
        if len(kept) > 1:
            folder = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
            tmp = folder / f"liang-rate-limits.json.{os.getpid()}.tmp"
            tmp.write_text(json.dumps(kept))
            os.replace(tmp, folder / "liang-rate-limits.json")
    except Exception:
        pass
```

改完检查语法：`python3 -m py_compile <脚本路径>`。用户在 Claude Code 里再发一条消息后，`~/.claude/liang-rate-limits.json` 应该出现。

### 7. 向用户报告

用几句话说清：

1. 装好的版本：`/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" /Applications/Liang.app/Contents/Info.plist`
2. 是否在运行。
3. 第 6 步做了还是跳过了，为什么。
4. 提醒：圆环按额度**剩余**显示，绿色充足、黄色过半、红色快用完；超过 6 小时没更新的数据会变淡。

## 卸载

```bash
osascript -e 'quit app "Liang"'
mv /Applications/Liang.app ~/.Trash/
```

想清掉历史数据，再把 `~/.liang` 移到废纸篓。
