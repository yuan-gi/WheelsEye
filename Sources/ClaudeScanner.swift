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

    private func report(_ s: Status) {
        if let r = reported, r == s { return }
        reported = s
        let names: [Status: String] = [.notRunning: "没开/没勾", .noPermission: "没有权限", .idle: "闲着", .generating: "在思考"]
        debugLog("思考检测（\(name)）→ \(names[s] ?? "")")
        let cb = onStatus
        DispatchQueue.main.async { cb?(s) }
    }

    private func tick() {
        guard AXIsProcessTrusted() else {
            generating = false
            report(.noPermission)
            return
        }
        // 11-26：屏幕睡了/锁了不扫（日志：整夜全扫描一次 15 分钟，还把 Claude 的界面进程拖得很忙）
        if ScreenState.shared.idle { return }
        guard targetPid != 0 else {
            appEl = nil
            hotSpot = nil
            generating = false
            report(.notRunning)
            return
        }
        if appEl == nil || currentPid != targetPid {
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
        }
        var evidence: Bool? = nil          // true = 在思考，false = 答完了，nil = 这一拍说明不了
        let sinceFull = Date().timeIntervalSince(lastFull)
        // 已经扫到过一次「答完了」、正在确认时，每一拍（0.8 秒）都全扫一次，2 秒就能确认完
        // 11-02 夜查：闲着时缓存那块读得到（说「没停止按钮」）就不用每 1.5 秒全扫一次了，12 秒复查一次就够，省电；
        // 缓存没了（界面换了）才马上全扫。在思考时照旧：缓存说没 Stop 就全扫确认
        let needFull = generating ? (spotSays != true && sinceFull > (idleSince != nil ? 0.7 : 1.5))
                                  : (spotSays == nil && sinceFull > 1.5)
        if needFull || sinceFull > (generating ? 4 : 12) {
            lastFull = Date()
            // 11-13：先在输入框附近找（几百个元素、几十毫秒），找到停止/发送按钮就不用全扫。
            // 对话一长整棵树 2.5 万个元素，以前全扫一次 10 秒~18 分钟，期间检测完全停摆（12 天累计 46 小时）
            // 11-26：闲着时上次全扫没扫完，就先只快扫，30 秒后再全扫
            let allowFull = generating || Date() >= fullBackoffUntil
            guard let r = quickScan(app) ?? (allowFull ? fullScan(app) : nil) else { return }
            if r.capped && !generating { fullBackoffUntil = Date().addingTimeInterval(30) }
            if r.stop {
                hotSpot = r.spot
                evidence = true
            } else if r.windows == 0 {
                evidence = spotSays
            } else if !r.capped && r.sends > 0 {
                hotSpot = r.spot
                evidence = false
            } else {
                evidence = spotSays == true ? true : nil
            }
        } else if !generating || spotSays == true {
            evidence = spotSays
        }
        // 11-13 兜底：在思考状态下，5 分钟一次停止按钮都没看到、扫描又一直说明不了 → 当答完了，不再永远卡在思考
        if evidence == nil && generating && Date().timeIntervalSince(lastStopSeen) > 300 {
            debugLog("思考检测（\(name)）：5 分钟没看到停止按钮、扫描也说明不了 → 按答完处理")
            evidence = false
            idleSince = Date().addingTimeInterval(-10)
        }
        guard let isStop = evidence else { return }

        // 你在输入框里打字时，「停止」按钮会暂时变成「发送」——这时不算回答完
        if !isStop && generating, let spot = hotSpot, composerHasText(near: spot) {
            if Date().timeIntervalSince(lastComposerLog) > 30 {
                lastComposerLog = Date()
                debugLog("思考检测（\(name)）：没看到停止按钮，但输入框里有字 → 先当还在思考")
            }
            return
        }

        if isStop {
            generating = true
            lastStopSeen = Date()
            idleSince = nil
            report(.generating)
        } else if !generating {
            report(.idle)
        } else {
            let t = idleSince ?? Date()
            idleSince = t
            if Date().timeIntervalSince(t) >= 2 {     // Bill 11-01：3 秒改 2 秒
                generating = false
                idleSince = nil
                report(.idle)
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
    private static func classify(_ label: String) -> Int {
        let l = label.lowercased()
        // 11-01：「停止」改成只认开头（ChatGPT 是「停止生成」），免得侧边栏里标题带「停止」的对话被当成停止按钮
        if l.hasPrefix("stop") || l.contains("stop response") || label.hasPrefix("停止") { return 1 }
        if l.hasPrefix("send") || label.contains("发送") { return 2 }
        return 0
    }

    // 只看缓存的那一小块：true = 有停止按钮，false = 没有，nil = 这块界面已经没了
    private func checkSpot(_ spot: AXUIElement) -> Bool? {
        let t0 = Date()
        guard let first = fetch(spot) else { return nil }
        var stack: [(AXUIElement, Int)] = first.kids.map { ($0, 1) }
        if first.role == kAXButtonRole && Self.classify(first.label) == 1 { return true }
        var n = 0
        while let item = stack.popLast() {
            n += 1
            if n > 400 || (n % 50 == 0 && Date().timeIntervalSince(t0) > 0.5) { break }
            guard let info = fetch(item.0) else { continue }
            if info.role == kAXButtonRole && Self.classify(info.label) == 1 { return true }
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
    private func quickScan(_ app: AXUIElement) -> (stop: Bool, spot: AXUIElement?, capped: Bool, windows: Int, sends: Int)? {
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
                    let c = Self.classify(info.label)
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
                if let s = stopSpot { return (true, s, false, 1, sends) }
                return (false, sendSpot, false, 1, sends)
            }
            if Date().timeIntervalSince(t0) > 0.6 { break }
        }
        return nil
    }

    // 11-01：不再一摸到停止按钮就停，整棵树扫完，把所有停止按钮在哪都记进日志（查「开久了卡在思考」）
    private func fullScan(_ app: AXUIElement) -> (stop: Bool, spot: AXUIElement?, capped: Bool, windows: Int, sends: Int) {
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
        var stops: [String] = []
        var winTitle: [Int: String] = [:]
        while let item = stack.popLast() {
            n += 1
            // 11-13：最多扫 2 秒。以前只限个数（2.5 万），长对话里一次能扫 18 分钟，期间检测停摆
            // 11-26：每个元素都看一下时间（以前每 200 个才看一次，Claude 卡住时一个元素要 1.5 秒，一次扫了 16 分钟）；上限 2.5 万降到 8000
            if n > 8000 || Date().timeIntervalSince(t0) > 2.0 { capped = true; break }
            guard let info = fetch(item.0) else { continue }
            if item.1 == nil { winTitle[item.3] = info.label }      // 窗口本身
            if info.role == kAXButtonRole && !info.label.isEmpty {
                let c = Self.classify(info.label)
                if c == 1 {
                    stopCount += 1
                    if stopSpot == nil { stopSpot = item.2 ?? item.1 ?? item.0 }
                    if stops.count < 4 {
                        stops.append("窗口\(item.3)「\(winTitle[item.3] ?? "")」第\(n)个元素 \(axFrame(item.0)) \(info.label)")
                    }
                } else if c == 2 {
                    sendCount += 1
                    if sendSpot == nil { sendSpot = item.2 ?? item.1 ?? item.0 }
                }
            }
            for k in info.kids { stack.append((k, item.0, item.1, item.3)) }
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        // 在思考 / 看到停止按钮时每次都记（以前 60 秒才记一条，会把「没看到」的扫描藏起来）
        if generating || stopCount > 0 || Date().timeIntervalSince(lastStatsLog) > 60 {
            lastStatsLog = Date()
            var line = "全扫描（\(name)）：窗口 \(roots.count) 个\(usedCached ? "（用上次记下的，系统列不出）" : "")，元素 \(n) 个\(capped ? "（撞上限没扫完）" : "")，用时 \(ms)ms，停止按钮 \(stopCount) 个，发送按钮 \(sendCount) 个"
            for st in stops { line += "\n    " + st }
            debugLog(line)
        }
        if let s = stopSpot { return (true, s, capped, roots.count, sendCount) }
        return (false, sendSpot, capped, roots.count, sendCount)
    }
}
