// ClaudePetSensor 里的 Claude 检测（11-24 从桌宠的 Detector.swift 原样拷过来，只删了 GPT / DeepSeek / 探测按钮那几段）。
// 11-01、11-02、11-13 修好的逻辑一行没改：lastRoots、连着 2 秒才报完成、快扫、全扫 2 秒上限、5 分钟兜底等。
import Cocoa
import ApplicationServices

// 盯着 Claude 桌面 app：界面里出现「Stop response」按钮 = 正在思考/回答
// 全部在后台线程跑，结果回到主线程
final class AXScanner {
    enum Status {
        case notRunning
        case noPermission
        case idle
        case generating
    }

    static let claudeBundleID = "com.anthropic.claudefordesktop"

    let bundleID: String
    let name: String

    init(bundleID: String = AXScanner.claudeBundleID, name: String = "Claude") {
        self.bundleID = bundleID
        self.name = name
    }

    // 要在 start() 之前设置好
    var onStatus: ((Status) -> Void)?
    /// 12-23 pet1.6：true = 刚才变成闲着不是答完了，是你换到了一个没在思考的对话。在主线程上改，onStatus 之前就改好
    private(set) var quiet = false
    /// 12-27 pet2.2：上次「看不清了，不知道想完没有」是什么时候。在主线程上改
    private(set) var blurAt: Date?
    private var awakeSince = Date()       // 屏幕这回亮了多久（只在 queue 上用）

    private let queue = DispatchQueue(label: "claudepet.sensor.scanner", qos: .utility)
    private var timer: DispatchSourceTimer?

    // 下面这些只在 queue 上用
    private var targetPid: pid_t = 0
    private var currentPid: pid_t = 0
    private var appEl: AXUIElement?
    private var hotSpot: AXUIElement?          // 装着发送/停止按钮的那一块界面，缓存起来省得每次全扫
    private var lastFull = Date.distantPast
    private var reported: Status?
    private var generating = false
    private var lastRoots: [AXUIElement] = []    // 上次列得出的窗口（全屏切走后系统列不出来时用）
    private var idleSince: Date?          // 在思考时第一次扫到「答完了」的时间；连着 2 秒都是答完才报
    private var lastStatsLog = Date.distantPast
    private var lastComposerLog = Date.distantPast
    private var lastStopSeen = Date.distantPast   // 最后一次真看到停止按钮
    private var lastQuickLog = Date.distantPast
    private var fullBackoffUntil = Date.distantPast   // 11-26：闲着时全扫没扫完（Claude 太慢），30 秒内不再全扫

    // 12-23 pet1.6 修想完。Claude 新界面：输入框空着时没有发送按钮（换成了语音按钮），所以答完以后停止、发送都是 0 个。
    // 以前只认「看到发送按钮」= 答完，结果要拖到你开始打下一句、或者 5 分钟兜底才报。日志：12-23 白天 34 次里 22 次晚了 1 分钟以上
    private var genTitle = ""                   // 最后一次看到停止按钮时，那个窗口的标题（用来认是不是同一个对话）
    private var stopCount = (title: "", n: 0)   // 那时整个界面有多少元素
    // 12-23 pet1.6 只看眼前（Bill 16:38）：页面上是哪个对话，就报哪个的状态。
    // 以前换到别的对话后会一直当「还在思考」，可是原来那个切走以后看不见，答完了也不会变回来
    private var page = ""                       // 眼前是哪个对话 / 页面（窗口标题）
    private var pageSince = Date.distantPast    // 什么时候换过来的
    private var hasMsgButtons = false           // 这版界面的消息下面有 Copy / Edit 按钮（见过一次就算）
    private var hasChatBox = false              // 见过名字里有 Claude / prompt 的输入框 = 聊天那个框认得出来，别的框（做题页面里的）都不算
    private var bare = false                    // 上次扫：停止、发送、聊天输入框一个都没有（右边页面铺满了、或者在项目列表）
    private var thinSince: Date?                // 从什么时候起元素少了一大截（界面在重画，停止按钮只是暂时没画出来）
    private var sendHidden = false              // 见过「输入框在、停止和发送都没有」= 这版界面空着时不放发送按钮
    // 最后一次看到「Stop response」（回答的停止按钮，不是后台任务的 Stop）
    // 12-25 pet1.8：存到硬盘。以前只在内存里，Wheel's eye 一重开就忘，又把别的 Stop 当成在回答
    private static let stopKey = "lastResponseStop"
    private var lastResponseStop = UserDefaults.standard.object(forKey: AXScanner.stopKey) as? Date ?? .distantPast
    private var stopSavedAt = Date.distantPast
    private var emptySeen = false               // 停止按钮没了以后，已经看到过一次「输入框空着」= 真的答完了（不是打字把停止按钮挤掉的）

    /// 扫一遍的结果
    private struct Scan {
        var stop = false
        var spot: AXUIElement?
        var capped = false
        var windows = 0
        var sends = 0
        var count = 0                   // 扫了多少个元素（全扫才填）
        var msgs = 0                    // 消息下面的 Copy / Edit / Retry 有几个（全扫才填）。一个都没有 = 聊天内容还没画出来
        var title: String?              // 停止按钮所在窗口的标题（全扫才填）
        var composers: [(title: String, el: AXUIElement)] = []   // 看到的输入框（全扫才填）
        var sendsAt: [(title: String, el: AXUIElement)] = []     // 每个发送按钮那一块、在哪个窗口（12-25 pet1.8）
    }

    private static let attrs = [kAXRoleAttribute, kAXChildrenAttribute, kAXDescriptionAttribute,
                                kAXTitleAttribute, kAXHelpAttribute] as CFArray

    static var hasPermission: Bool { AXIsProcessTrusted() }

    static func promptPermission() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func start() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: .milliseconds(800), leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func setPid(_ p: pid_t) {
        queue.async { [weak self] in self?.targetPid = p }
    }

    private func report(_ s: Status, quiet q: Bool = false, blur: Bool = false) {
        if let r = reported, r == s { return }
        reported = s
        let names: [Status: String] = [.notRunning: "没开/没勾", .noPermission: "没有权限", .idle: "闲着", .generating: "在思考"]
        debugLog("思考检测（\(name)）→ \(names[s] ?? "")\(blur ? "（看不清，不知道答完没有）" : q ? "（换了对话，不是答完）" : "")")
        let cb = onStatus
        DispatchQueue.main.async { [weak self] in
            self?.quiet = q
            if blur { self?.blurAt = Date() }
            cb?(s)
        }
    }

    private func tick() {
        guard AXIsProcessTrusted() else {
            generating = false
            report(.noPermission)
            return
        }
        // 11-26：屏幕睡了/锁了不扫（日志：整夜全扫描一次 15 分钟，还把 Claude 的界面进程拖得很忙）
        if ScreenState.shared.idle { awakeSince = Date(); return }
        guard targetPid != 0 else {
            appEl = nil
            hotSpot = nil
            generating = false
            report(.notRunning)
            return
        }
        if appEl == nil || currentPid != targetPid {
            // 12-23 pet1.6：Claude 重开了（pid 变了），以前「在想」会一直留着，要等 5 分钟兜底
            if generating {
                generating = false
                idleSince = nil
                report(.idle)
            }
            genTitle = ""
            stopCount = ("", 0)
            thinSince = nil
            sendHidden = false
            emptySeen = false
            hasMsgButtons = false
            hasChatBox = false
            bare = false
            currentPid = targetPid
            let el = AXUIElementCreateApplication(targetPid)
            // Claude 是 Electron 做的，要先请它把界面结构暴露出来
            AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            // 11-13：Claude 卡住时每读一个元素都要等很久；单个请求最多等 0.5 秒
            AXUIElementSetMessagingTimeout(el, 0.5)
            appEl = el
            hotSpot = nil
            lastRoots = []
            lastFull = .distantPast
        }
        guard let app = appEl else { return }

        // 11-01 下午改（Bill 报：快答完、还没答完就显示完成）。日志里查到两种误报：
        //   ① 那一下列不出 Claude 的窗口（窗口在别的桌面 / 你在全屏 app 里）→ 0 个窗口当成了「答完」；
        //   ② 列出 2 个窗口时只看到发送、没看到停止，4 秒后停止又出现了。
        // 所以：在思考时，缓存那块说「没停止按钮」不算数；只有扫全了（列得出窗口、没撞上限）而且看到发送按钮，
        // 连着 2 秒都是这样才算答完。列不出窗口时只信缓存那块（它还读得到）。
        var spotSays: Bool? = nil
        if let spot = hotSpot {
            spotSays = checkSpot(spot)
            if spotSays == nil { hotSpot = nil }
            if spotSays == true { genTitle = windowTitle(spot) ?? "" }      // 12-23 pet1.6
        }
        var emptyComposer = false          // 12-23 pet1.6：这一拍是「输入框空着、没有停止按钮」
        var unclear = false                // 12-23 pet1.6：这一拍扫过了，但说明不了
        var evidence: Bool? = nil          // true = 在思考，false = 答完了，nil = 这一拍说明不了
        let sinceFull = Date().timeIntervalSince(lastFull)
        // 已经扫到过一次「答完了」、正在确认时，每一拍（0.8 秒）都全扫一次，2 秒就能确认完
        // 11-02 夜查：闲着时缓存那块读得到（说「没停止按钮」）就不用每 1.5 秒全扫一次了，12 秒复查一次就够，省电；
        // 缓存没了（界面换了）才马上全扫。在思考时照旧：缓存说没 Stop 就全扫确认
        let titles = windowTitles(app)      // 12-23 pet1.6 只看眼前
        let p = titles.joined(separator: "」「")
        if !p.isEmpty && p != page {
            page = p
            pageSince = Date()
            thinSince = nil
        }
        let sincePage = Date().timeIntervalSince(pageSince)
        let fresh = sincePage < 6           // 刚换过来，每一拍都看，早点知道这个在不在思考
        // 刚才在思考的那个对话已经不在屏幕上了
        let away = generating && spotSays != true && !titles.isEmpty && !titles.contains { sameChat($0) }
        let justGone = Date().timeIntervalSince(lastStopSeen) < 2      // 12-23 pet1.6：停止按钮刚没，马上扫，别等 1.5 秒（你可能立刻就开始打字了）
        let needFull = generating ? (spotSays != true && sinceFull > (idleSince != nil || justGone || (away && fresh) ? 0.7 : 1.5))
                                  : ((spotSays == nil && sinceFull > (bare && !fresh ? 3 : 1.5)) || (fresh && spotSays != true && sinceFull > 0.7))
        // 12-23 pet1.6：闲着时 12 秒改 8 秒（现在闲着时平时只看输入框那一小块，省得多）。12-25 pet1.8：开着两个窗口时 4 秒，平时只盯得住其中一个
        let many = titles.count > 1
        if needFull || sinceFull > (generating || many ? 4 : 8) {
            lastFull = Date()
            // 11-13：先在输入框附近找（几百个元素、几十毫秒），找到停止/发送按钮就不用全扫。
            // 对话一长整棵树 2.5 万个元素，以前全扫一次 10 秒~18 分钟，期间检测完全停摆（12 天累计 46 小时）
            // 11-26：闲着时上次全扫没扫完，就先只快扫，30 秒后再全扫
            let allowFull = generating || Date() >= fullBackoffUntil
            let quick = quickScan(app)
            var scan = quick
            // 12-23 pet1.6：在思考时，快扫说「只有发送」要再全扫一遍才信（焦点在弹窗、别的输入框里时，停止按钮可能在别处）。
            // 刚看到过停止按钮、你又在打字的那 45 秒反正不报想完（见下面），就不多扫了
            // 12-25 pet1.8：快扫只看焦点在的那个窗口。你在另一个窗口里打字时，它看到的发送按钮不是正在答的这个对话的，不算
            let here = quick.map { onlyMine($0, titles).sends > 0 } ?? false
            let typing = !away && here && sendHidden && Date().timeIntervalSince(lastStopSeen) < 45
            if allowFull && (quick == nil || (quick?.stop == false && (generating ? !typing : many))) {
                let f = fullScan(app)
                if quick == nil || f.stop || !f.capped { scan = f }
            }
            guard var r = scan else { return }
            if generating && !away && !r.stop { r = onlyMine(r, titles) }      // 12-25 pet1.8：别的窗口里的发送按钮、输入框不算
            if r.capped && !generating { fullBackoffUntil = Date().addingTimeInterval(30) }
            bare = !r.stop && r.sends == 0 && r.composers.isEmpty
            if r.stop {
                hotSpot = r.spot
                genTitle = r.title ?? r.spot.flatMap { windowTitle($0) } ?? ""      // 12-23 pet1.6
                if r.count > 0 {
                    stopCount = (genTitle, r.count)
                } else if stopCount.title != genTitle || stopCount.n == 0 {
                    // 快扫就找到了，不知道整个界面有多少元素 → 每个对话全扫一次记下来，后面认「界面在重画」要用
                    let f = fullScan(app)
                    if f.stop && !f.capped { stopCount = (genTitle, f.count) }
                }
                thinSince = nil
                evidence = true
            } else if r.windows == 0 {
                evidence = spotSays
            } else if away {
                // 12-23 pet1.6 只看眼前：眼前这个没有停止按钮 = 没在思考
                let c = r.composers.max { bottom($0.el) < bottom($1.el) }
                if let c = c, let box = composerBox(c.el) { hotSpot = box } else if r.sends > 0 { hotSpot = r.spot }
                if c != nil && r.sends == 0 && r.msgs > 0 { sendHidden = true }
                // 换到一个正在思考的对话时，要等聊天内容加载出来才有停止按钮（日志里 2~5 秒，那时只有侧边栏和输入框）。
                // 所以看到消息按钮（内容画好了）或者发送按钮才马上信；别的先等几秒
                var wait = 4.0                                                      // 还在加载，或者是没有对话的页面（项目列表、设置）
                if r.sends > 0 || (c != nil && r.msgs > 0) { wait = 0 }
                else if let c = c, !c.title.contains(" — ") { wait = 2 }            // 新对话那一页，标题只有「Claude」
                else if c == nil && r.capped { wait = 10 }                          // 没扫完，也没看到输入框
                else if c == nil && r.count < 60 { wait = .infinity }               // 只剩一个小窗口（Claude 操作电脑时会把大窗口藏起来）→ 说明不了
                if sincePage < wait { unclear = true } else { evidence = false }
            } else if !r.capped && r.sends > 0 {
                hotSpot = r.spot
                evidence = false
            } else if spotSays != true, let c = emptyComposerIn(r), let box = composerBox(c), checkSpot(box) == false {
                // 12-23 pet1.6：输入框在、停止和发送都没有 = 答完了、输入框空着。
                // 停止按钮就在输入框那一圈里，所以对话太长没扫完（capped）也算数
                hotSpot = box
                sendHidden = true
                emptySeen = true
                emptyComposer = true
                evidence = false
            } else {
                evidence = spotSays == true ? true : nil
                unclear = evidence == nil
            }
        } else if !generating || spotSays == true {
            evidence = spotSays
        }
        // 11-13 兜底：在思考状态下，5 分钟一次停止按钮都没看到、扫描又一直说明不了 → 当答完了，不再永远卡在思考
        // 12-27 pet2.2：这不是看到它答完了，是看不清 → 不报「想完了」，桌宠说一声。屏幕睡着的时候不算在 5 分钟里
        var lost = false
        if evidence == nil && generating && Date().timeIntervalSince(max(lastStopSeen, awakeSince)) > 300 {
            debugLog("思考检测（\(name)）：5 分钟没看到停止按钮、扫描也说明不了 → 当它闲着")
            lost = !emptySeen && idleSince == nil
            evidence = false
            idleSince = Date().addingTimeInterval(-10)
        }
        guard let isStop = evidence else {
            if unclear { idleSince = nil }      // 12-23 pet1.6：中间断了就重新数 2 秒
            return
        }

        // 你在输入框里打字时，「停止」按钮会暂时变成「发送」——这时不算回答完
        // 12-15 pet1.5 修思考：只在最后一次看到停止按钮后 45 秒内算数（以前没时限：答完后输入框里有字就一直卡在「在想」）
        // 12-23 pet1.6：这版界面有发送按钮就说明输入框里有东西（拼音还没上屏、只贴了图时读不到字，以前会误报想完）
        if !isStop && generating && !emptySeen && !away, Date().timeIntervalSince(lastStopSeen) < 45, let spot = hotSpot,
           sendHidden || composerHasText(near: spot) {
            if Date().timeIntervalSince(lastComposerLog) > 30 {
                lastComposerLog = Date()
                debugLog("思考检测（\(name)）：没看到停止按钮，但输入框里有字 → 先当还在思考")
            }
            idleSince = nil
            return
        }

        if isStop {
            generating = true
            emptySeen = false      // 12-23 pet1.6
            lastStopSeen = Date()
            idleSince = nil
            report(.generating)
        } else if !generating {
            report(.idle)
        } else {
            if idleSince == nil && away { debugLog("思考检测（\(name)）：换到「\(page)」了，这个没在思考 → 再看 2 秒，还是这样就算闲着") }
            if idleSince == nil && emptyComposer { debugLog("思考检测（\(name)）：停止按钮没了、输入框空着 → 再看 2 秒，还是这样就算答完") }
            let t = idleSince ?? Date()
            idleSince = t
            if Date().timeIntervalSince(t) >= 2 {     // Bill 11-01：3 秒改 2 秒
                generating = false
                idleSince = nil
                report(.idle, quiet: away || lost, blur: lost)      // 12-23 pet1.6：换了对话不算答完
            }
        }
    }

    private func fetch(_ el: AXUIElement) -> (role: String, kids: [AXUIElement], label: String)? {
        var values: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, Self.attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        guard err == .success, let arr = values as? [AnyObject], arr.count >= 5 else { return nil }
        let role = (arr[0] as? String) ?? ""
        let kids = (arr[1] as? [AXUIElement]) ?? []
        let label = [(arr[2] as? String) ?? "", (arr[3] as? String) ?? "", (arr[4] as? String) ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        return (role, kids, label)
    }

    // 1 = 停止按钮（在思考），2 = 发送按钮（闲着），0 = 别的
    private func classify(_ label: String) -> Int {
        let l = label.lowercased()
        // 12-23 pet1.6：回答的停止按钮叫「Stop response」。只叫「Stop」/「Stop: 任务名」的是后台任务、语音的，
        // 回答早完了它还在。12 小时内见过「Stop response」就不认它们；没见过（别的版本、别的界面）照旧认
        if l.contains("stop response") || label.hasPrefix("停止回") || label.hasPrefix("停止响应") {
            let now = Date()
            lastResponseStop = now
            if now.timeIntervalSince(stopSavedAt) > 60 {      // 一分钟最多存一次
                stopSavedAt = now
                UserDefaults.standard.set(now, forKey: AXScanner.stopKey)
            }
            return 1
        }
        // 12-25 pet1.8：打断回答以后，Claude 会一直留着一个给读屏用的「Stopped」（13×1，看不见），不是停止按钮。
        // 16:07 Wheel's eye 重开后把它当成了在回答，小人一直挂着「在想」，重启 Claude 也没用。听写、录音的停止也不算
        if ["stopped", "stopping", "stop dictation", "stop recording", "stop listening", "停止听写", "停止录音"].contains(where: { l.hasPrefix($0) }) { return 0 }
        // 11-01：「停止」改成只认开头（ChatGPT 是「停止生成」），免得侧边栏里标题带「停止」的对话被当成停止按钮
        if l.hasPrefix("stop") || label.hasPrefix("停止") {
            return Date().timeIntervalSince(lastResponseStop) < 12 * 3600 ? 0 : 1
        }
        if l.hasPrefix("send") || label.contains("发送") { return 2 }
        return 0
    }

    // MARK: - 12-23 pet1.6 修想完

    private func windowTitle(_ el: AXUIElement) -> String? {
        var w: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &w) == .success, let win = w,
              CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        return titleOf(win as! AXUIElement)
    }

    private func titleOf(_ window: AXUIElement) -> String? {
        var t: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    /// 12-23 pet1.6 只看眼前：现在开着的窗口的标题。系统列不出窗口时（Claude 在别的桌面）用上次记下的。
    /// 输入法的候选框也算一个窗口，它没有标题，不要
    private func windowTitles(_ app: AXUIElement) -> [String] {
        var v: AnyObject?
        var wins = lastRoots
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success, let w = v as? [AXUIElement], !w.isEmpty { wins = w }
        return wins.compactMap { titleOf($0) }.filter { !$0.isEmpty }
    }

    /// 消息下面的按钮（复制、编辑、重试），名字长这样：「Copy | Copy」。聊天内容画出来了才有
    private func isMessageButton(_ label: String) -> Bool {
        let l = label.lowercased()
        return ["copy", "edit", "retry", "复制", "编辑", "重试"].contains { l == $0 || l.hasPrefix($0 + " | ") }
    }

    /// 还是刚才在回答的那个对话吗。标题长这样：「对话名 — Claude」；新对话一开始没名字，答的过程中才起，所以没名字的都算是。
    /// 12-25 pet1.8：单独拉出来的窗口，标题只有「对话名」，后面没有「 — Claude」，以前会当成没名字的
    private func sameChat(_ t: String) -> Bool {
        let a = chatName(genTitle), b = chatName(t)
        if a.isEmpty || b.isEmpty || a == b { return true }
        return a == "Claude" || a.hasPrefix("New ") || a.hasPrefix("Untitled")
    }

    private func chatName(_ t: String) -> String {
        let tail = " — Claude"
        return t.hasSuffix(tail) ? String(t.dropLast(tail.count)) : t
    }

    /// 12-25 pet1.8：开着两个 Claude 窗口时，只留正在回答的那个窗口里的发送按钮和输入框。
    /// 19:12 Bill：早答完了小人还在想——另一个窗口的输入框里有没发的字，那个「发送」按钮被当成他正在这边打字，每次都多等 45 秒
    private func onlyMine(_ r: Scan, _ titles: [String]) -> Scan {
        guard titles.count > 1 else { return r }
        let exact = !genTitle.isEmpty && titles.contains(genTitle)      // 同一个对话开了两个窗口时，也分得清是哪个
        let mine: (String) -> Bool = { t in exact ? t == self.genTitle : self.sameChat(t) }
        var x = r
        let s = r.sendsAt.filter { mine($0.title) }
        x.sends = s.count
        x.spot = s.first?.el
        x.composers = r.composers.filter { mine($0.title) }
        return x
    }

    /// 扫到「停止和发送都没有」时：输入框在不在。两种情况不算，返回 nil：
    ///   ① 标题换了 = 你切到别的对话去了（12-23 起在前面 away 那里处理，走不到这儿）；
    ///   ② 元素比回答时少了四成以上、或者消息按钮全没了 = 界面在重画（日志里 470 个掉到 239、93、1 个，1~9 秒就回来），超过 10 秒还这样才算
    private func emptyComposerIn(_ r: Scan) -> AXUIElement? {
        let c = r.composers.filter { !generating || emptySeen || sameChat($0.title) }
        guard !c.isEmpty else { return nil }
        let fewer = stopCount.n > 0 && stopCount.title == genTitle && r.count * 10 < stopCount.n * 6
        if generating && (fewer || (hasMsgButtons && r.msgs == 0)) {
            let t = thinSince ?? Date()
            thinSince = t
            if Date().timeIntervalSince(t) < 10 { return nil }
        } else {
            thinSince = nil
        }
        // 有好几个输入框时，要最靠下的那个
        return c.max { bottom($0.el) < bottom($1.el) }?.el
    }

    private func bottom(_ el: AXUIElement) -> CGFloat {
        var pv: AnyObject?
        var p = CGPoint.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success, let v = pv, CFGetTypeID(v) == AXValueGetTypeID() {
            AXValueGetValue(v as! AXValue, .cgPoint, &p)
        }
        return p.y
    }

    /// 输入框外面那一圈（加号、麦克风、停止 / 发送都在里面）：往上找，元素不超过 60 个的最大一层。闲着时只看这一小块就够
    private func composerBox(_ composer: AXUIElement) -> AXUIElement? {
        var best: AXUIElement?
        var root = composer
        for _ in 0..<6 {
            guard let p = parent(root) else { break }
            root = p
            var stack = [root]
            var n = 0
            var buttons = 0
            while let el = stack.popLast(), n <= 60 {
                n += 1
                guard let info = fetch(el) else { continue }
                if info.role == kAXButtonRole || info.role == kAXPopUpButtonRole || info.role == kAXMenuButtonRole { buttons += 1 }
                stack.append(contentsOf: info.kids)
            }
            if n > 60 { break }
            if buttons > 0 { best = root }
        }
        return best
    }

    // 只看缓存的那一小块：true = 有停止按钮，false = 没有，nil = 这块界面已经没了
    private func checkSpot(_ spot: AXUIElement) -> Bool? {
        let t0 = Date()
        guard let first = fetch(spot) else { return nil }
        var stack: [(AXUIElement, Int)] = first.kids.map { ($0, 1) }
        if first.role == kAXButtonRole && classify(first.label) == 1 { return true }
        var n = 0
        while let item = stack.popLast() {
            n += 1
            if n > 400 || (n % 50 == 0 && Date().timeIntervalSince(t0) > 0.5) { break }
            guard let info = fetch(item.0) else { continue }
            if info.role == kAXButtonRole && classify(info.label) == 1 { return true }
            if item.1 < 6 {
                for k in info.kids { stack.append((k, item.1 + 1)) }
            }
        }
        return false
    }

    private func parent(_ el: AXUIElement) -> AXUIElement? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &v) == .success, let p = v else { return nil }
        return (p as! AXUIElement)
    }

    // 按钮附近的输入框里有没有字
    private func composerHasText(near spot: AXUIElement) -> Bool {
        var root = spot
        for _ in 0..<2 {
            if let p = parent(root) { root = p }
        }
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var n = 0
        while let item = stack.popLast() {
            n += 1
            if n > 600 { break }
            guard let info = fetch(item.0) else { continue }
            if info.role == kAXTextAreaRole || info.role == kAXTextFieldRole {
                var v: AnyObject?
                if AXUIElementCopyAttributeValue(item.0, kAXValueAttribute as CFString, &v) == .success,
                   let text = v as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
            }
            if item.1 < 8 {
                for k in info.kids { stack.append((k, item.1 + 1)) }
            }
        }
        return false
    }

    // 诊断用：元素在屏幕上的位置和大小
    private func axFrame(_ el: AXUIElement) -> String {
        var pv: AnyObject?
        var sv: AnyObject?
        var p = CGPoint.zero
        var sz = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success, let v = pv {
            AXValueGetValue(v as! AXValue, .cgPoint, &p)
        }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success, let v = sv {
            AXValueGetValue(v as! AXValue, .cgSize, &sz)
        }
        return "位置(\(Int(p.x)),\(Int(p.y))) 大小\(Int(sz.width))×\(Int(sz.height))"
    }

    /// 11-13：从输入框（焦点所在）往上找几层，只扫那一小块。找到停止或发送按钮就返回，找不到返回 nil 再全扫
    private func quickScan(_ app: AXUIElement) -> Scan? {
        var fv: AnyObject?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &fv) == .success,
              let f = fv else { return nil }
        var root = f as! AXUIElement
        let t0 = Date()
        for level in 0..<6 {
            if level > 0 {
                guard let p = parent(root) else { break }
                root = p
            }
            var stack: [(AXUIElement, AXUIElement?, AXUIElement?)] = [(root, nil, nil)]
            var n = 0
            var stopSpot: AXUIElement?
            var sendSpot: AXUIElement?
            var sends = 0
            while let item = stack.popLast() {
                n += 1
                if n > 800 || Date().timeIntervalSince(t0) > 0.6 { break }
                guard let info = fetch(item.0) else { continue }
                if info.role == kAXButtonRole && !info.label.isEmpty {
                    let c = classify(info.label)
                    if c == 1, stopSpot == nil { stopSpot = item.2 ?? item.1 ?? item.0 }
                    if c == 2 { sends += 1; if sendSpot == nil { sendSpot = item.2 ?? item.1 ?? item.0 } }
                }
                for k in info.kids { stack.append((k, item.0, item.1)) }
            }
            if stopSpot != nil || sendSpot != nil {
                if Date().timeIntervalSince(lastQuickLog) > 300 {
                    lastQuickLog = Date()
                    debugLog("快扫（\(name)）：从输入框往上 \(level) 层找到，\(n) 个元素，\(Int(Date().timeIntervalSince(t0) * 1000))ms，\(stopSpot != nil ? "有停止按钮" : "只有发送按钮")")
                }
                var got = Scan(stop: stopSpot != nil, spot: stopSpot ?? sendSpot, windows: 1, sends: sends)
                if let s = sendSpot { got.sendsAt = [(windowTitle(s) ?? "", s)] }      // 12-25 pet1.8
                return got
            }
            if Date().timeIntervalSince(t0) > 0.6 { break }
        }
        return nil
    }

    // 11-01：不再一摸到停止按钮就停，整棵树扫完，把所有停止按钮在哪都记进日志（查「开久了卡在思考」）
    private func fullScan(_ app: AXUIElement) -> Scan {
        let t0 = Date()
        var v: AnyObject?
        var roots: [AXUIElement] = []
        var usedCached = false
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
           let w = v as? [AXUIElement], !w.isEmpty {
            roots = w
            lastRoots = w
        } else if !lastRoots.isEmpty {
            // 11-01：Claude 全屏、你切到别的桌面时，系统列不出它的窗口（日志里「窗口 0 个」），
            // 但上次记下的窗口还读得到，而且界面是实时更新的（回答一完 Stop 按钮就没了）→ 直接扫上次记下的
            roots = lastRoots.filter { fetch($0) != nil }
            usedCached = !roots.isEmpty
            if roots.isEmpty { lastRoots = [] }
        }
        if roots.isEmpty {
            // 11-02 夜查：刚启动、Claude 又全屏在别的桌面时，系统列不出窗口、也还没「记下的」→ 以前要等你切回 Claude 才开始检测。
            // 试别的路子拿窗口：app 的子元素里角色是窗口的、主窗口、焦点窗口
            var cands: [AXUIElement] = []
            var c: AnyObject?
            if AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &c) == .success, let kids = c as? [AXUIElement] {
                cands += kids.filter { fetch($0)?.role == kAXWindowRole }
            }
            for attr in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
                var m: AnyObject?
                if AXUIElementCopyAttributeValue(app, attr as CFString, &m) == .success, let mv = m {
                    cands.append(mv as! AXUIElement)
                }
            }
            for el in cands where !roots.contains(where: { CFEqual($0, el) }) { roots.append(el) }
            if !roots.isEmpty {
                lastRoots = roots
                usedCached = true
            }
        }
        // (元素, 父, 祖父, 第几个窗口)
        var stack: [(AXUIElement, AXUIElement?, AXUIElement?, Int)] = roots.enumerated().map { ($0.element, nil, nil, $0.offset) }
        var n = 0
        var capped = false
        var stopSpot: AXUIElement? = nil
        var sendSpot: AXUIElement? = nil
        var stopCount = 0
        var sendCount = 0
        var sendWin: [(Int, AXUIElement)] = []            // 12-25 pet1.8：发送按钮在第几个窗口
        var stops: [String] = []
        var winTitle: [Int: String] = [:]
        var stopWindow: Int?                              // 12-23 pet1.6
        var fields: [(Int, AXUIElement)] = []             // 12-23 pet1.6：输入框（第几个窗口, 元素）
        var others: [(Int, AXUIElement)] = []             // 别的输入框（做题页面里的那种）
        var msgs = 0                                      // 12-23 pet1.6 只看眼前
        while let item = stack.popLast() {
            n += 1
            // 11-13：最多扫 2 秒。以前只限个数（2.5 万），长对话里一次能扫 18 分钟，期间检测停摆
            // 11-26：每个元素都看一下时间（以前每 200 个才看一次，Claude 卡住时一个元素要 1.5 秒，一次扫了 16 分钟）；上限 2.5 万降到 8000
            if n > 8000 || Date().timeIntervalSince(t0) > 2.0 { capped = true; break }
            guard let info = fetch(item.0) else { continue }
            if item.1 == nil { winTitle[item.3] = info.label }      // 窗口本身
            if info.role == kAXTextAreaRole || info.role == kAXTextFieldRole {      // 12-23 pet1.6：搜索框不算
                // 聊天输入框叫「Write your prompt to Claude」。右边开着做题页面时，里面的小框跟它一样高，以前会认错
                let l = info.label.lowercased()
                if l.contains("search") || l.contains("搜索") {
                } else if l.contains("claude") || l.contains("prompt") {
                    fields.append((item.3, item.0))
                    hasChatBox = true
                } else if others.count < 12 {
                    others.append((item.3, item.0))
                }
            }
            if info.role == kAXButtonRole && !info.label.isEmpty {
                if isMessageButton(info.label) { msgs += 1; hasMsgButtons = true }
                let c = classify(info.label)
                if c == 1 {
                    stopCount += 1
                    if stopSpot == nil { stopSpot = item.2 ?? item.1 ?? item.0; stopWindow = item.3 }
                    if stops.count < 4 {
                        stops.append("窗口\(item.3)「\(winTitle[item.3] ?? "")」第\(n)个元素 \(axFrame(item.0)) \(info.label)")
                    }
                } else if c == 2 {
                    sendCount += 1
                    sendWin.append((item.3, item.2 ?? item.1 ?? item.0))
                    if sendSpot == nil { sendSpot = item.2 ?? item.1 ?? item.0 }
                }
            }
            for k in info.kids { stack.append((k, item.0, item.1, item.3)) }
        }
        let titles = roots.map { titleOf($0) ?? "" }      // 12-23 pet1.6
        if !hasChatBox { fields = others }                  // 别的版本、别的语言认不出来，就跟以前一样都算
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        // 在思考 / 看到停止按钮时每次都记（以前 60 秒才记一条，会把「没看到」的扫描藏起来）
        if generating || stopCount > 0 || Date().timeIntervalSince(lastStatsLog) > 60 {
            lastStatsLog = Date()
            let at = roots.count > 1 && sendCount > 0 ? "（在窗口" + sendWin.map { String($0.0) }.joined(separator: "、") + "）" : ""
            var line = "全扫描（\(name)）：窗口 \(roots.count) 个\(usedCached ? "（用上次记下的，系统列不出）" : "")，元素 \(n) 个\(capped ? "（撞上限没扫完）" : "")，用时 \(ms)ms，停止按钮 \(stopCount) 个，发送按钮 \(sendCount) 个\(at)，输入框 \(fields.count) 个（别的 \(others.count) 个），消息按钮 \(msgs) 个"
            if generating && stopCount == 0 { line += "，标题「\(titles.joined(separator: "」「"))」，刚才在答的是「\(genTitle)」" }
            for st in stops { line += "\n    " + st }
            debugLog(line)
        }
        return Scan(stop: stopSpot != nil, spot: stopSpot ?? sendSpot, capped: capped, windows: roots.count, sends: sendCount,
                    count: n, msgs: msgs, title: stopWindow.map { titles[$0] }, composers: fields.map { (titles[$0.0], $0.1) },
                    sendsAt: sendWin.map { (titles[$0.0], $0.1) })
    }
}
