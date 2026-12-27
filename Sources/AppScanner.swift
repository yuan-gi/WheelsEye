import Cocoa
import ApplicationServices

// 12-23 pet1.6：ChatGPT / Gemini / DeepSeek 在不在思考（Claude 的在 ClaudeScanner.swift，一行没动）。
// 12-23 17:47~18:00 在 Bill 的 Mac 上一个个看过它们的界面：
//   ChatGPT（com.openai.codex，网页壳子）：在答 = 输入框旁边是「停止」；这时打字它就换成「发送」；闲着是「开始语音」。
//     对话名在网页那一层的标题里（窗口标题永远是 ChatGPT）；新对话在答的时候会改两次名，第二次正好是答完那一刻。
//     窗口全被盖住就停住不刷新，要带参数重开（跟 Claude 一样，见 AppRestart）。
//   Gemini（com.google.GeminiMacOS，原生）：在答 = 「停止回答」，打字它也在；盖住了照样刷新。第一次答完那一刻对话改名。
//   DeepSeek Harness（com.deepseek.dsh，网页壳子）：在答 = 「停止生成」，打了字换成「排队发送」。
//     盖住就停住，所以它不在最前面时看它自己记的会话文件（11-02 pet 里就是这么做的）。
// 「页面上是哪个对话就报哪个」：名字会自己变，也有重名的，所以认的是「刚才那些话还在不在页面上」。这些话只放在内存里，不写日志、不存。

struct AppProfile {
    let key: String             // 跟桌宠 AXScanner.targets 里的一样
    let name: String
    let bundles: [String]       // 新的在前
    let file: String            // 状态写在哪个文件
    let field: [String]         // 聊天输入框的名字里有这些字（小写）
    let stops: [String]         // 停止按钮，整个名字一样才算（小写）
    let queues: [String]        // 这些也算在想
    let acts: [String]          // 输入框旁边那几个按钮，用来认是哪一圈
    let typingHides: Bool       // 打字会把停止按钮挤掉
    let webTitle: Bool          // 对话名在网页那一层
    let web: Bool               // 网页壳子，要先请它把界面结构给出来

    static let all = every.filter { !closed.contains($0.key) }
    /// 先关着的几家：桌宠叫它盯也不盯（12-26 Bill：Gemini 先关掉，代码留着）。开回来 = 改成 []
    static let closed: Set<String> = ["gemini"]
    static let every: [AppProfile] = [
        AppProfile(key: "chatgpt", name: "ChatGPT", bundles: ["com.openai.codex", "com.openai.chat"], file: "gpt_status.json",
                   field: ["chatgpt", "codex"],
                   stops: ["停止", "停止生成", "停止回答", "stop", "stop generating", "stop streaming", "stop answering", "stop response"], queues: [],
                   acts: ["停止", "发送", "语音", "听写", "stop", "send", "voice", "dictate"],
                   typingHides: true, webTitle: true, web: true),
        AppProfile(key: "gemini", name: "Gemini", bundles: ["com.google.GeminiMacOS"], file: "gemini_status.json",
                   field: ["gemini"],
                   stops: ["停止回答", "停止生成", "停止", "stop response", "stop generating", "stop answering", "stop"], queues: [],
                   acts: ["停止", "提交", "发送", "麦克风", "stop", "submit", "send", "microphone"],
                   typingHides: false, webTitle: false, web: false),
        AppProfile(key: "deepseek", name: "DeepSeek", bundles: ["com.deepseek.dsh"], file: "ds_status.json",
                   field: ["调用指令", "发消息", "command", "message"],
                   stops: ["停止生成", "停止", "stop generating", "stop"], queues: ["排队发送", "queue"],
                   acts: ["停止", "发送", "stop", "send", "queue"],
                   typingHides: false, webTitle: false, web: true),
    ]
}

final class AppScanner {
    let p: AppProfile
    // 要在 start() 之前设置好
    var onStatus: ((AXScanner.Status) -> Void)?
    /// true = 刚才变成闲着不是答完了，是换到了一个没在想的对话。在主线程上改，onStatus 之前就改好
    private(set) var quiet = false

    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?

    // 下面这些只在 queue 上用
    private var targetPid: pid_t = 0
    private var currentPid: pid_t = 0
    private var appEl: AXUIElement?

    /// 一个窗口里的聊天输入框，和装着它跟停止按钮的那一圈（按钮在那一圈往下 depth 层以内）
    private struct Pane { let win: AXUIElement; let web: AXUIElement?; let field: AXUIElement; let ring: AXUIElement; let depth: Int }
    private var panes: [Pane] = []
    private var roots: [AXUIElement] = []       // 上次列得出的窗口（在别的桌面时系统列不出来，但还读得到）
    private var page = ""                       // 眼前这个对话的名字
    private var lastLook = Date.distantPast
    private var lastFull = Date.distantPast
    private var cost = 0.0                      // 上次全扫花了几秒：对话越长越慢，越慢就越少扫
    private var slow = false                    // 它卡住了，这一拍没看完 → 不算数
    private var met = false                     // 这次打开以后见过输入框
    private var wakes = 0
    private var lastWake = Date.distantPast

    private var reported: AXScanner.Status?
    private var generating = false
    private var lastStop = Date.distantPast     // 最后一次看到停止按钮
    private var idleSince: Date?                // 从什么时候起看着像答完了，满 2 秒才报
    private var goneSince: Date?                // 从什么时候起找不到输入框
    private var emptySeen = false               // 停止按钮没了以后，看到过一次输入框空着 = 不是打字挤掉的
    private var genTitle = ""                   // 在答的那个对话的名字
    private var genTexts: Set<String> = []      // 在答的那个对话里的话

    init(_ p: AppProfile) {
        self.p = p
        queue = DispatchQueue(label: "wheelseye.app.\(p.key)", qos: .utility)
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: .milliseconds(800), leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func setPid(_ p: pid_t) {
        queue.async { [weak self] in self?.targetPid = p }
    }

    private func report(_ s: AXScanner.Status, quiet q: Bool = false) {
        if let r = reported, r == s { return }
        reported = s
        let names: [AXScanner.Status: String] = [.notRunning: "没开/没勾", .noPermission: "没有权限", .idle: "闲着", .generating: "在思考"]
        debugLog("思考检测（\(p.name)）→ \(names[s] ?? "")\(q ? "（换了对话，不是答完）" : "")")
        let cb = onStatus
        DispatchQueue.main.async { [weak self] in
            self?.quiet = q
            cb?(s)
        }
    }

    // MARK: - 每 0.8 秒一次

    private func tick() {
        guard AXIsProcessTrusted() else {
            forget()
            report(.noPermission)
            return
        }
        if ScreenState.shared.idle { return }
        guard targetPid != 0 else {
            appEl = nil
            forget()
            report(.notRunning)
            return
        }
        if appEl == nil || currentPid != targetPid {
            if generating { report(.idle, quiet: true) }      // 它重开了
            forget()
            currentPid = targetPid
            let el = AXUIElementCreateApplication(targetPid)
            AXUIElementSetMessagingTimeout(el, 0.5)
            appEl = el
            wakes = 0
            wake(el)
        }
        guard let app = appEl else { return }
        let now = Date()
        let front = NSRunningApplication(processIdentifier: currentPid)?.isActive ?? false

        // DeepSeek 不在最前面时界面是冻住的，看它自己记的
        if let open = fileSays(front) {
            if open {
                think(now)
            } else if generating {
                idleSince = idleSince ?? now
                if now.timeIntervalSince(idleSince!) >= 2 { done(quiet: false) }
            } else {
                report(.idle)
            }
            return
        }

        // 闲着、又不在最前面：3 秒看一次就够（要问它话总得先切过去）
        if !generating && !front && reported == .idle && now.timeIntervalSince(lastLook) < 3 { return }
        lastLook = now

        var look = lookAll()
        if slow { return }
        var t = title(look?.pane)
        let sinceFull = now.timeIntervalSince(lastFull)
        let gap = look == nil ? max(generating ? 1.5 : 3, cost * 20) : max(generating ? 6 : 20, cost * 40)
        var texts: Set<String>?
        var listed = false
        var count = -1      // 这一拍全扫了多少个；没扫 = -1
        if t != page && look != nil || sinceFull > gap {
            let s = fullScan(app)
            count = s.windows == 0 ? 0 : s.count
            if s.windows > 0 && s.count < 60 && p.web && now.timeIntervalSince(lastWake) > 3 { wake(app) }
            look = lookAll()
            if slow { return }
            t = title(look?.pane)
            if let i = look?.index { texts = s.texts[i] ?? [] }
            listed = s.listed
            if look != nil && !met {
                met = true
                debugLog("思考检测（\(p.name)）：看到输入框了。整个界面 \(s.count) 个元素，看一遍 \(Int(cost * 1000))ms\(p.web ? "，叫了 \(wakes) 次" : "")")
            }
        }
        page = t

        guard let l = look else {
            // 没有聊天输入框：设置、资料库这种页面；窗口关了；或者界面结构还没给出来
            guard generating else { report(.idle); return }
            let g = goneSince ?? now
            goneSince = g
            idleSince = nil
            if now.timeIntervalSince(g) >= (count >= 60 ? 4 : 10) { done(quiet: true) }
            return
        }
        goneSince = nil

        if l.stop {
            think(now)
            if genTexts.isEmpty && texts == nil && sinceFull > max(0.7, cost * 20) { texts = fullScan(app).texts[l.index] ?? [] }      // 刚开始答，马上记下来
            if let x = texts {
                if x.isEmpty {
                    if t != genTitle { genTexts = [] }      // 换到了另一个也在答的对话，内容还没出来
                } else {
                    // 同一个对话就攒着（往上翻的时候，看得见的话会变），换了对话就重新记
                    genTexts = genTexts.count < 400 && Self.overlap(genTexts, x) ? genTexts.union(x) : x
                }
            }
            genTitle = t
            return
        }
        guard generating else { report(.idle); return }
        // ChatGPT：答的时候打字，停止按钮会换成发送。先当还在想，最多 45 秒（跟 Claude 一样）
        if p.typingHides && l.text && !l.finished && !emptySeen && now.timeIntervalSince(lastStop) < 45 {
            if t != genTitle, let x = texts, sameChat(x, t, listed) == true { genTitle = t }      // 它自己改了名，还是这个对话
            if t == genTitle {
                idleSince = nil
                return
            }
        }
        if !l.text { emptySeen = true }
        let since = idleSince ?? now
        idleSince = since
        guard now.timeIntervalSince(since) >= 2 else { return }
        // 停止按钮没了 2 秒：是答完了，还是换到别的对话去了
        let s = fullScan(app)
        let after = lookAll()
        if slow { return }
        if after?.stop == true { idleSince = nil; return }
        let name = title(after?.pane)
        let words = after.flatMap { s.texts[$0.index] } ?? []
        if let same = sameChat(words, name, s.listed) {
            debugLog("思考检测（\(p.name)）：停止按钮没了 2 秒。记下 \(genTexts.count) 句，现在 \(words.count) 句，名字\(name == genTitle ? "没变" : "变了") → \(same ? "答完了" : "换了对话")")
            done(quiet: !same)
        } else if now.timeIntervalSince(since) >= 6 {      // 内容还没加载出来，等过了，看名字
            done(quiet: name != genTitle)
        }
    }

    private func think(_ now: Date) {
        generating = true
        lastStop = now
        idleSince = nil
        goneSince = nil
        emptySeen = false
        report(.generating)
    }

    private func done(quiet q: Bool) {
        generating = false
        idleSince = nil
        goneSince = nil
        genTexts = []
        genTitle = ""
        report(.idle, quiet: q)
    }

    private func forget() {
        generating = false
        idleSince = nil
        goneSince = nil
        emptySeen = false
        panes = []
        roots = []
        page = ""
        genTitle = ""
        genTexts = []
        met = false
        lastFull = .distantPast
    }

    /// 网页壳子的 app 平时不把界面结构给别人看。Electron 的认 AXManualAccessibility；ChatGPT 的壳子要有人问它「你是谁」才给
    private func wake(_ app: AXUIElement) {
        lastWake = Date()
        guard p.web else { return }
        wakes += 1
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var names: CFArray?
        AXUIElementCopyAttributeNames(app, &names)
        for a in ((names as? [String]) ?? []) + [kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute] {
            var v: AnyObject?
            AXUIElementCopyAttributeValue(app, a as CFString, &v)
        }
        if wakes == 3 { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        if wakes == 2 || wakes == 3 || wakes % 20 == 0 { debugLog("思考检测（\(p.name)）：界面结构还没给出来，叫第 \(wakes) 次") }
    }

    // MARK: - 是不是还在刚才那个对话

    /// true = 是，false = 换了，nil = 内容还没画出来，看不出。listed = 刚才那个名字还在侧边栏里（自己改名的话就没有了）
    private func sameChat(_ now: Set<String>, _ title: String, _ listed: Bool) -> Bool? {
        if genTexts.isEmpty {
            if title == genTitle || !listed { return true }
            // 12-24 pet1.6 沙发2：Gemini 新对话先拿你问的那句当名字，第一次答完才起正式名字。答的时候读不到正文，
            // 问的那句又还在页面上（所以 listed = true），以前就误当成换了对话。页面上还看得到那句 = 还是这个对话
            let asked = bare(genTitle).trimmingCharacters(in: CharacterSet(charactersIn: "….")).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let a = Self.usable(asked) else { return false }
            return Self.overlap([a], now)
        }
        if now.isEmpty { return nil }
        if Self.overlap(genTexts, now) { return true }
        return title == genTitle && (genTexts.count < 3 || now.count < 3)
    }

    /// 有没有同一句话。正在往外蹦的那句，后面会变长，所以开头一样也算
    private static func overlap(_ a: Set<String>, _ b: Set<String>) -> Bool {
        if !a.isDisjoint(with: b) { return true }
        return a.contains { x in b.contains { x.hasPrefix($0) || $0.hasPrefix(x) } }
    }

    /// 哪些话能拿来认对话：太短的、每个对话都有的不要
    private static func usable(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= (s.utf8.count > s.count ? 4 : 10) else { return nil }
        for x in ["正在思考", "已思考", "思考了", "已完成", "已处理", "Thinking", "Thought for", "Worked for", "Working for"] where s.hasPrefix(x) { return nil }
        for x in ["会犯错", "未必正确", "AI 生成", "make mistakes", "AI-generated"] where s.contains(x) { return nil }
        return String(s.prefix(80))
    }

    // MARK: - 看界面

    private struct Info {
        let role: String, desc: String, title: String, help: String, value: String, frame: CGRect, kids: [AXUIElement]
        var names: [String] { [desc, title, help].filter { !$0.isEmpty }.map { AppScanner.plain($0) } }
        var isButton: Bool { role == kAXButtonRole || role == kAXPopUpButtonRole || role == kAXMenuButtonRole }
    }

    private static let attrs = [kAXRoleAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, kAXValueAttribute,
                                kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray

    /// 「停止回答 (⌘.)」→「停止回答」
    private static func plain(_ s: String) -> String {
        let cut = s.firstIndex { $0 == "(" || $0 == "（" } ?? s.endIndex
        return s[..<cut].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func fetch(_ el: AXUIElement) -> Info? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, Self.attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let a = values as? [AnyObject], a.count >= 8 else { return nil }
        var o = CGPoint.zero
        var z = CGSize.zero
        if CFGetTypeID(a[5]) == AXValueGetTypeID() { AXValueGetValue(a[5] as! AXValue, .cgPoint, &o) }
        if CFGetTypeID(a[6]) == AXValueGetTypeID() { AXValueGetValue(a[6] as! AXValue, .cgSize, &z) }
        func s(_ i: Int) -> String { (a[i] as? String) ?? "" }
        return Info(role: s(0), desc: s(1), title: s(2), help: s(3), value: s(4), frame: CGRect(origin: o, size: z), kids: (a[7] as? [AXUIElement]) ?? [])
    }

    private func parent(_ el: AXUIElement) -> AXUIElement? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &v) == .success, let p = v,
              CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
        return (p as! AXUIElement)
    }

    private func titleOf(_ el: AXUIElement) -> String? {
        var t: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    private func title(_ pane: Pane?) -> String {
        guard let q = pane else { return "" }
        if p.webTitle, let w = q.web, let i = fetch(w) { return i.title.isEmpty ? i.desc : i.title }
        return titleOf(q.win) ?? ""
    }

    /// 从 root 一层一层往下看，最多 depth 层、250 个。body 收到第几层和那个元素，返回 true = 不用再看了。root 已经不在了返回 false
    @discardableResult
    private func walk(_ root: AXUIElement, _ depth: Int, _ body: (Int, Info) -> Bool) -> Bool {
        guard let first = fetch(root) else { return false }
        if body(0, first) { return true }
        let t0 = Date()
        var level = first.kids
        var n = 1
        for d in 1...max(depth, 1) {
            var next: [AXUIElement] = []
            for k in level {
                n += 1
                if n > 250 { return true }
                if Date().timeIntervalSince(t0) > 0.8 { slow = true; return true }
                guard let i = fetch(k) else { continue }
                if body(d, i) { return true }
                if i.role != kAXTextAreaRole { next += i.kids }
            }
            level = next
        }
        return true
    }

    private struct Look { var index = 0; var pane: Pane; var stop = false; var text = false; var finished = false }

    /// 看每个窗口的输入框那一圈。哪个在答就要哪个，都没有就要第一个；一个都没有 = nil
    private func lookAll() -> Look? {
        slow = false
        var first: Look?
        for (i, q) in panes.enumerated() {
            guard let f = fetch(q.field) else { continue }
            var l = Look(index: i, pane: q)
            l.text = !f.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let ok = walk(q.ring, q.depth) { _, x in
                if x.role == kAXButtonRole {
                    if x.names.contains(where: { n in p.stops.contains(n) || p.queues.contains { n.hasPrefix($0) } }) { l.stop = true }
                } else if x.role == kAXStaticTextRole && (x.value.hasPrefix("回复已完成") || x.value.lowercased().hasPrefix("response complete")) {
                    l.finished = true      // ChatGPT 藏在输入框边上、给读屏软件念的那句
                }
                return l.stop
            }
            guard ok else { continue }
            if l.stop { return l }
            if first == nil { first = l }
        }
        return first
    }

    /// 从输入框往上，找到旁边有发送 / 停止 / 语音那几个按钮的那一层
    private func ring(_ field: AXUIElement) -> (el: AXUIElement, frame: CGRect, depth: Int)? {
        var root = field
        var spare: (AXUIElement, CGRect, Int)?
        let t0 = Date()
        for _ in 0..<7 {
            guard Date().timeIntervalSince(t0) < 1, let up = parent(root) else { break }
            root = up
            var n = 0
            var act = 0
            var frame = CGRect.zero
            walk(root, 3) { d, x in
                if d == 0 { frame = x.frame }
                guard d > 0, x.isButton else { return false }
                n += 1
                if x.names.contains(where: { s in p.acts.contains { s.contains($0) } }) { act = d }
                return act > 0
            }
            if act > 0 { return (root, frame, act + 1) }      // 多看一层，免得在答的时候按钮外面多套了一层
            if n >= 2 && spare == nil { spare = (root, frame, 3) }
        }
        return spare
    }

    private struct Scan { var windows = 0; var count = 0; var texts: [Int: Set<String>] = [:]; var listed = false }

    /// 对话名：「Gemini - 名字」「名字 — DeepSeek Harness」里的「名字」
    private func bare(_ t: String) -> String {
        if t.hasPrefix("Gemini - ") { return String(t.dropFirst(9)) }
        return t.components(separatedBy: " — ").first ?? t
    }

    /// 整个界面看一遍：找输入框、记下对话里的话。最多 2 秒、8000 个
    private func fullScan(_ app: AXUIElement) -> Scan {
        let t0 = Date()
        var v: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success, let w = v as? [AXUIElement], !w.isEmpty {
            roots = w
        } else {
            roots = roots.filter { titleOf($0) != nil }
        }
        if roots.isEmpty {
            for a in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
                var m: AnyObject?
                if AXUIElementCopyAttributeValue(app, a as CFString, &m) == .success, let x = m, CFGetTypeID(x) == AXUIElementGetTypeID() {
                    roots = [x as! AXUIElement]
                    break
                }
            }
        }
        var r = Scan(windows: roots.count)
        let old = bare(genTitle)
        var found: [Pane] = []
        for win in roots {
            var good: [(AXUIElement, AXUIElement?, CGRect)] = []
            var other: [(AXUIElement, AXUIElement?, CGRect)] = []
            var words: [(String, CGRect)] = []
            var top = CGFloat(0)
            var stack: [(AXUIElement, AXUIElement?)] = [(win, nil)]
            var n = 0
            while let (el, web) = stack.popLast() {
                n += 1
                if n > 8000 || Date().timeIntervalSince(t0) > 2 { break }
                guard let i = fetch(el) else { continue }
                if n == 1 { top = i.frame.minY } else if !old.isEmpty && (i.title == old || i.desc == old || i.value == old) { r.listed = true }
                if i.role == kAXTextAreaRole || i.role == kAXTextFieldRole {
                    let l = i.names.joined(separator: " ")
                    if l.contains("search") || l.contains("搜索") { continue }
                    if p.field.contains(where: { l.contains($0) }) { good.append((el, web, i.frame)) } else if other.count < 12 { other.append((el, web, i.frame)) }
                    continue      // 打的字在它下面，不算对话里的话
                }
                if i.role == kAXStaticTextRole {
                    if i.frame.height >= 8, words.count < 1500, let s = Self.usable(i.value) { words.append((s, i.frame)) }
                    continue
                }
                let w = i.role == "AXWebArea" && web == nil ? el : web
                for k in i.kids.reversed() { stack.append((k, w)) }
            }
            r.count += n
            // 名字认得出来的先要；有好几个就要最靠下的
            guard let f = (good.isEmpty ? other : good).max(by: { $0.2.minY < $1.2.minY }), let g = ring(f.0) else { continue }
            let lo = max(f.2.minX - 200, g.frame.minX - 20)
            let hi = min(f.2.maxX + 200, g.frame.maxX + 20)
            var set: Set<String> = []
            for (s, box) in words where box.midX > lo && box.midX < hi && box.minY >= top + 64 && set.count < 250 { set.insert(s) }
            r.texts[found.count] = set
            found.append(Pane(win: win, web: f.1, field: f.0, ring: g.el, depth: g.depth))
        }
        if !found.isEmpty || r.count >= 60 { panes = found }      // 界面结构没给全（只有几个元素）时，上次记下的先留着
        lastFull = Date()
        cost = lastFull.timeIntervalSince(t0)
        return r
    }

    // MARK: - DeepSeek：它自己记的

    // 12-23：一个会话一个文件，record.rows.title.val 是对话名，turnBoundary.val.openTurnStartSeq 有数 = 这一轮还没答完。
    // 页面上是哪个对话就看哪个的；对不上名字（刚开的新对话）就看有没有哪个还没答完
    private static let dsDir = NSHomeDirectory() + "/.dsh/storages/session_projcache/sessions"
    private var fileMode = false
    private var frontSince = Date.distantPast
    private var fileAt = Date.distantPast
    private var fileOpen: Bool?

    /// nil = 不看文件，看按钮
    private func fileSays(_ front: Bool) -> Bool? {
        guard p.key == "deepseek" else { return nil }
        let now = Date()
        if !front { frontSince = .distantFuture } else if frontSince == .distantFuture { frontSince = now }
        // 刚切回来那一两秒，界面还是旧的，也先看文件
        if front && now.timeIntervalSince(frontSince) > 2 {
            if fileMode { fileMode = false; debugLog("思考检测（\(p.name)）：回到前台，改回看按钮") }
            return nil
        }
        if now.timeIntervalSince(fileAt) > 1.5 {
            fileAt = now
            var v: AnyObject?
            if roots.isEmpty, let app = appEl, AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success { roots = (v as? [AXUIElement]) ?? [] }
            let t = roots.first.flatMap { titleOf($0) } ?? ""
            fileOpen = Self.dsOpen(t.components(separatedBy: " — ").dropLast().joined(separator: " — "))
        }
        guard let open = fileOpen else { return nil }
        if !fileMode { fileMode = true; debugLog("思考检测（\(p.name)）：不在前台，改看它自己记的（\(open ? "在答" : "没在答")）") }
        return open
    }

    private static func dsOpen(_ name: String) -> Bool? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dsDir) else { return nil }
        var any = false
        var mine: Bool?
        for n in names where n.hasSuffix(".json") {
            let path = dsDir + "/" + n
            guard let m = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, Date().timeIntervalSince(m) < 1800,
                  let d = fm.contents(atPath: path),
                  let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let rows = (j["record"] as? [String: Any])?["rows"] as? [String: Any],
                  let tb = (rows["turnBoundary"] as? [String: Any])?["val"] as? [String: Any] else { continue }
            let open = tb["openTurnStartSeq"].map { !($0 is NSNull) } ?? false
            if open { any = true }
            if !name.isEmpty, (rows["title"] as? [String: Any])?["val"] as? String == name { mine = (mine ?? false) || open }
        }
        return mine ?? any
    }
}
