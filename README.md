# Wheel's eye 👁

**English** · [中文](#中文)

A tiny menu-bar helper for macOS that watches the **Claude, ChatGPT and DeepSeek desktop apps** and tells you whether each one is still answering or has finished.

It is the companion of **Big!fat!wheel**, a desktop pet on the Mac App Store. App Store apps are sandboxed and are not allowed to look at other apps, so this part lives outside the store as a separate, signed and notarized download.

> Not affiliated with or endorsed by Anthropic, OpenAI or DeepSeek. All product names belong to their owners.

Made by **C&Bill** (Claude + Bill). Bill is new to programming, so a lot is not guaranteed — for example, whether using it could affect Claude accounts of users in mainland China. Please ask your own AI before you use it.

## What it does
- Watches Claude, plus ChatGPT and DeepSeek Harness if you tick them in Big!fat!wheel. An app you did not tick is not looked at. (Gemini is switched off for now; the code is still here.)
- Writes the result (`generating` / `idle` / `notRunning`) to small files on your Mac that Big!fat!wheel reads. When it cannot tell whether an answer has finished, it says so instead of guessing.
- Restarts Claude or ChatGPT in a way that keeps their windows updating in the background, so it can tell when they finish. You choose: only remind me, restart once automatically, or neither.
- Restarts the AI apps you picked when you click "restart" in Big!fat!wheel.
- Reads your ChatGPT usage (5-hour and weekly) if you choose to see it in Big!fat!wheel. Off by default.
- Tells Big!fat!wheel the title of the front window, so the pet can lie on the sofa while you watch a video. Only while that feature is on.
- Shows an eye in the menu bar:

| Icon | Meaning |
|---|---|
| 👁 filled | An AI is answering |
| 👁 outline | Idle |
| 👁 with slash | Claude app is not running |
| 👁 with ⚠︎ | No Accessibility permission, or a restart is suggested |

- Saves power: no scanning while the screen is asleep or locked.
- Wheel's eye itself sends nothing over the network (unless you turn on the advanced option below). When you choose to see ChatGPT usage, OpenAI's own program inside the ChatGPT app asks OpenAI for the numbers.

## What it reads
Everything stays on your Mac.
- **Claude**: the buttons around the input box (such as "Stop response"), whether the box is empty, and the window title.
- **ChatGPT, DeepSeek**: the same, plus the text visible in the open chat. It is compared in memory, only to tell "you switched to another chat" from "it finished", and is never saved or sent.
- **DeepSeek Harness**: while its window is in the background, its own local session files (`~/.dsh`), for the chat name and whether a turn is still open.
- **ChatGPT usage** (only if you choose it in Big!fat!wheel): every 5 minutes, and right after ChatGPT finishes, it starts the `codex app-server` program that ships inside the ChatGPT Mac app, asks whether you are signed in and how much of your limits is used, then closes it. It keeps the percentages, the reset times and the plan name. It never sees your password or login token, and does not save your email.
- **Front window title**: only the latest one is kept, for Big!fat!wheel to read.
- **Browser address**: off by default. If you turn on "read browser URL" in the menu, it reads the address of the current tab, so the pet can recognize sites you picked.

## Install
1. Download `WheelsEye.zip` from [Releases](../../releases), unzip it, and drag **WheelsEye.app** into **Applications** (replace the old one if you are updating).
2. Open it. An eye appears in the menu bar.
3. **System Settings → Privacy & Security → Accessibility** → turn on **WheelsEye**.
4. Open Big!fat!wheel: it will now show when your AI is thinking.

Requires macOS 13 or later. The app is signed with a Developer ID and notarized by Apple. ChatGPT and DeepSeek need Big!fat!wheel 1.1 or later. ChatGPT usage needs Big!fat!wheel 1.1.1 or later and the ChatGPT Mac app, signed in.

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

**Wheel's eye** 是一个 macOS 菜单栏小工具：盯着 **Claude、ChatGPT、DeepSeek 的桌面 app**，告诉你它们是还在回答，还是已经答完了。

它是 Mac App Store 上桌宠 **Big!fat!wheel** 的搭档。App Store 的 app 有沙盒，不允许看别的 app，所以这部分单独放在商店外面下载（已签名并经过苹果公证）。

> 和 Anthropic、OpenAI、DeepSeek 都没有任何关系，也没有得到它们的认可。各产品名归各自的公司所有。

由 **C&Bill**（Claude + Bill）一起做的。作者是编程新手，很多情况没法保证，比如中国大陆用户使用会不会给账号带来风险。用之前建议先问问你自己的 AI。

### 它做什么
- 盯 Claude；在 Big!fat!wheel 里勾了 ChatGPT、DeepSeek Harness 的话也一起盯。没勾的不看。（Gemini 先关了，代码还在。）
- 把结果（在想 / 闲着 / 没开）写进你电脑上的小文件，Big!fat!wheel 去读。看不清答完没有的时候会直说，不瞎猜。
- 用「后台也照常刷新」的方式重启 Claude 或 ChatGPT，这样它们在后台答完也看得到。可以选：只提醒、自动重启一次、都不要。
- 你在 Big!fat!wheel 里点「一键重启」时，替它重启你勾的那几个 AI。
- 你在 Big!fat!wheel 里选了看 GPT 的额度时，读 ChatGPT 的 5 小时和本周额度。默认不读。
- 告诉 Big!fat!wheel 最前面的窗口叫什么，看视频时小人好躺沙发。开着那个功能才看。
- 菜单栏小眼睛：实心 = 有 AI 在回答；空心 = 闲着；带斜杠 = Claude 没开；带感叹号 = 没给辅助功能权限，或者建议重启一下。
- 省电：屏幕睡着或锁屏时不扫。
- Wheel's eye 自己不联网（除非你打开下面的高级选项）。选了看 GPT 额度时，是 ChatGPT app 里 OpenAI 自己的程序去问 OpenAI 要数字。

### 它会读什么
都只在你的电脑上。
- **Claude**：输入框旁边的按钮（比如「停止回答」）、输入框是不是空的、窗口标题。
- **ChatGPT、DeepSeek**：除了上面这些，还有当前打开的对话里看得见的文字。只放在内存里比一比，用来分清「你换了个对话」和「它答完了」，不保存，不上传。
- **DeepSeek Harness**：它的窗口在后台时，看它自己存在本机的会话文件（`~/.dsh`），只看对话名和这一轮答完没有。
- **ChatGPT 的额度**（在 Big!fat!wheel 里选了才读）：每 5 分钟、以及 ChatGPT 刚答完时，打开 ChatGPT 的 Mac app 自带的 `codex app-server`，问一句登录了没有、额度用了多少，问完就关掉。只留百分比、重置时间和套餐名。看不到密码和登录凭证，也不保存你的邮箱。
- **最前面窗口的标题**：只留最新一条，给 Big!fat!wheel 读。
- **浏览器网址**：默认关。在菜单里打开「读浏览器网址」以后，读当前标签页的网址，用来认你自选的网站。

### 安装
1. 在 [Releases](../../releases) 下载 `WheelsEye.zip`，解压，把 **WheelsEye.app** 拖进「应用程序」（更新的话替换掉旧的）。
2. 打开它，菜单栏出现小眼睛。
3. **系统设置 → 隐私与安全性 → 辅助功能**，打开 **WheelsEye**。
4. 打开 Big!fat!wheel，它就能显示你的 AI 在不在思考了。

需要 macOS 13 或更新。已用 Developer ID 签名并通过苹果公证。ChatGPT、DeepSeek 要配 Big!fat!wheel 1.1 或更新的版本。看 GPT 的额度要 Big!fat!wheel 1.1.1 或更新的版本，还要装着 ChatGPT 的 Mac app 并且登录了。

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
