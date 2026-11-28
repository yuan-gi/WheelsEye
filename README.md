# Wheel's eye 👁

**English** · [中文](#中文)

A tiny menu-bar helper for macOS that watches the **Claude desktop app** and tells you whether Claude is still answering or has finished.

It is the companion of **Big!fat!wheel**, a desktop pet on the Mac App Store. App Store apps are sandboxed and are not allowed to look at other apps, so this part lives outside the store as a separate, signed and notarized download.

> Not affiliated with or endorsed by Anthropic. "Claude" is a trademark of Anthropic.

Made by **C&Bill** (Claude + Bill). Bill is new to programming, so a lot is not guaranteed — for example, whether using it could affect Claude accounts of users in mainland China. Please ask your own AI before you use it.

## What it does
- Reads the Claude desktop app's on-screen controls through macOS Accessibility, and only looks for the "Stop response" / "Send" buttons. It does **not** read your conversations.
- Writes the result (`generating` / `idle` / `notRunning`) to a small file that Big!fat!wheel reads.
- Shows an eye in the menu bar:

| Icon | Meaning |
|---|---|
| 👁 filled | Claude is answering |
| 👁 outline | Claude is idle |
| 👁 with slash | Claude app is not running |
| 👁 with ⚠︎ | No Accessibility permission yet |

- Saves power: no scanning while the screen is asleep or locked.
- Nothing is sent over the network (unless you turn on the advanced option below).

## Install
1. Download `WheelsEye.zip` from [Releases](../../releases), unzip it, and drag **WheelsEye.app** into **Applications**.
2. Open it. An eye appears in the menu bar.
3. **System Settings → Privacy & Security → Accessibility** → turn on **WheelsEye**.
4. Open Big!fat!wheel: it will now show when Claude is thinking.

Requires macOS 13 or later. The app is signed with a Developer ID and notarized by Apple.

## Advanced: read usage the Claude Code way (not recommended, off by default)
Big!fat!wheel normally shows your 5-hour / weekly usage by letting you log in to claude.ai inside the app. That is the recommended way.

Menu → **Advanced → "Read usage the Claude Code way"** is an alternative that logs in by **pretending to be Anthropic's official Claude Code CLI** (its OAuth client).

⚠️ **Read this before turning it on:**
- It **breaks Anthropic's Terms of Service**. Since February 2026 Anthropic has explicitly prohibited third-party apps from doing this.
- The login can **stop working at any time**.
- Your Claude account **could be affected** (for example, restricted).

It is off by default and shows a warning before it turns on. Login data stays on your Mac (`~/Library/Application Support/WheelsEye/auth.json`). Use it at your own risk.

## Build from source
Run `./build.sh` (needs the Xcode command line tools). It builds `WheelsEye.app` from the files in `Sources/`, signed only for your own Mac. A self-built copy can't write to Big!fat!wheel's shared folder (that needs the team-signed release), so use the release from the Releases page together with Big!fat!wheel.

## License
MIT. See [LICENSE](LICENSE).

---

## 中文

**Wheel's eye** 是一个 macOS 菜单栏小工具：盯着 **Claude 桌面 app**，告诉你 Claude 是还在回答，还是已经答完了。

它是 Mac App Store 上桌宠 **Big!fat!wheel** 的搭档。App Store 的 app 有沙盒，不允许看别的 app，所以这部分单独放在商店外面下载（已签名并经过苹果公证）。

> 和 Anthropic 没有任何关系，也没有得到 Anthropic 的认可。「Claude」是 Anthropic 的商标。

由 **C&Bill**（Claude + Bill）一起做的。作者是编程新手，很多情况没法保证，比如中国大陆用户使用会不会给账号带来风险。用之前建议先问问你自己的 AI。

### 它做什么
- 通过 macOS 的「辅助功能」读 Claude 桌面 app 界面上的按钮，只找「停止回答」和「发送」这两个，**不读你的聊天内容**。
- 把结果（在想 / 闲着 / 没开）写进一个小文件，Big!fat!wheel 去读。
- 菜单栏小眼睛：实心 = Claude 在回答；空心 = 闲着；带斜杠 = Claude 没开；带感叹号 = 还没给辅助功能权限。
- 省电：屏幕睡着或锁屏时不扫。
- 不联网（除非你打开下面的高级选项）。

### 安装
1. 在 [Releases](../../releases) 下载 `WheelsEye.zip`，解压，把 **WheelsEye.app** 拖进「应用程序」。
2. 打开它，菜单栏出现小眼睛。
3. **系统设置 → 隐私与安全性 → 辅助功能**，打开 **WheelsEye**。
4. 打开 Big!fat!wheel，它就能显示 Claude 在不在思考了。

需要 macOS 13 或更新。已用 Developer ID 签名并通过苹果公证。

### 高级：用 Claude Code 方式读额度（不推荐，默认关）
Big!fat!wheel 平时读 5 小时 / 本周额度，是让你在 app 里登录 claude.ai，这是推荐的做法。

菜单 → **高级 →「用 Claude Code 方式读额度」** 是另一个办法：**假装成 Anthropic 官方的 Claude Code** 去登录。

⚠️ **打开前请看清楚：**
- **违反 Anthropic 的使用条款**。2026 年 2 月起，Anthropic 已经明确禁止第三方这样用。
- 这个登录**随时可能失效**。
- 你的 Claude 账号**可能因此受影响**（比如被限制）。

默认关，打开前会弹警告。登录信息只存在你的 Mac 上（`~/Library/Application Support/WheelsEye/auth.json`）。风险自负。

### 自己编译
跑 `./build.sh`（要装 Xcode 命令行工具），会用 `Sources/` 里的代码编出 `WheelsEye.app`，只在你自己的 Mac 上能用。自己编的版写不进 Big!fat!wheel 的共享文件夹（那要团队签名），所以配合 Big!fat!wheel 用时，请下载 Releases 里的正式版。

### 协议
MIT，见 [LICENSE](LICENSE)。
