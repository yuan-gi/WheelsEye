import Cocoa

// 12-25 pet1.8（1.2）：GPT 额度。
// ChatGPT 的 Mac app 自带 codex，`codex app-server` 是 OpenAI 写了文档的本机接口（learn.chatgpt.com/docs/app-server）：
// 一行一个 JSON，initialize → initialized → account/rateLimits/read，用的是 ChatGPT 自己的登录，我们看不到密码也拿不到 token。
// 只问额度这一件事，问完就把它关掉。2026-12 起聊天、Work、Codex 共用一份额度，读到的就是它（Instant 的文字聊天不算；还没合并的 Plus 账号只算 Work 和 Codex）。
// 桌宠要了才读（watch_apps.json 里 "gpt": 1；"gptAt" 变大了 = 点了立即刷新），写进 usage_gpt.json：
//   {"v":1, "updated":秒, "plan":"plus", "five":{"pct","mins","resetsAt"}, "week":{…}}；读不到时 {"v":1, "updated":秒, "error":"noapp / login / fail"}
//   five / week 可能没有（有的套餐没有 5 小时上限）

final class GPTUsage {
    static let name = "usage_gpt.json"
    static let bundleID = "com.openai.codex"
    static let every: TimeInterval = 300

    struct Window { var pct: Double; var mins: Int; var resetsAt: Double }
    struct Snap { var plan = ""; var five: Window?; var week: Window? }
    enum Outcome { case ok(Snap), login, fail(String) }

    // 下面这些只在主线程用
    private var on = false
    private var busy = false
    private var next = Date.distantPast
    private var fails = 0
    private var lastLog = ""
    private var asked = 0.0      // 桌宠上次点「立即刷新」的时间
    private let queue = DispatchQueue(label: "wheelseye.gptusage", qos: .utility)

    /// 每 3 秒叫一次（和别的 sync 一起）
    func sync(_ want: Bool, askedAt: Double) {
        if want != on {
            on = want
            fails = 0
            next = Date()
            log(want ? "桌宠要看 GPT 额度，开始读" : "桌宠不看 GPT 额度了")
        }
        if askedAt > asked {
            asked = askedAt
            next = Date()
        }
        guard on, !busy, Date() >= next, !ScreenState.shared.idle else { return }
        guard let exe = Self.binary() else {
            next = Date().addingTimeInterval(600)
            log("没找到 ChatGPT 自带的 codex")
            Self.write(["error": "noapp"])
            return
        }
        busy = true
        queue.async { [weak self] in
            let r = Self.ask(exe)
            DispatchQueue.main.async { self?.got(r) }
        }
    }

    /// ChatGPT 刚答完：过几秒读一次，别等 5 分钟
    func soon() {
        guard on, fails == 0 else { return }
        next = min(next, Date().addingTimeInterval(4))
    }

    private func got(_ r: Outcome) {
        busy = false
        guard on else { return }
        switch r {
        case .ok(let s):
            fails = 0
            next = Date().addingTimeInterval(Self.every)
            func j(_ w: Window?) -> [String: Any]? { w.map { ["pct": $0.pct, "mins": $0.mins, "resetsAt": $0.resetsAt] } }
            var o: [String: Any] = ["plan": s.plan]
            if let f = j(s.five) { o["five"] = f }
            if let w = j(s.week) { o["week"] = w }
            Self.write(o)
            log("GPT 额度：5 小时 \(s.five.map { "\(Int($0.pct))%" } ?? "没有")，本周 \(s.week.map { "\(Int($0.pct))%" } ?? "没有")")
        case .login:
            next = Date().addingTimeInterval(600)
            Self.write(["error": "login"])
            log("GPT 额度：ChatGPT 没登录")
        case .fail(let why):
            fails += 1
            next = Date().addingTimeInterval(min(1800, 60 * pow(2, Double(min(fails, 5)))))      // 2 分钟、4 分钟……最多半小时
            if fails >= 3 { Self.write(["error": "fail"]) }      // 偶尔一次不算，桌宠继续显示上次的
            log("GPT 额度没读到：\(why)")
        }
    }

    private func log(_ s: String) {
        guard s != lastLog else { return }      // 一样的不重复记
        lastLog = s
        debugLog(s)
    }

    // MARK: - 找它、问它

    /// 12-25 在 Bill 的 Mac 上（26.1218.51550）是第一个；换过地方，所以留着老位置
    static func binary() -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        for p in ["Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "Contents/Resources/codex"] {
            let u = app.appendingPathComponent(p)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), !dir.boolValue, FileManager.default.isExecutableFile(atPath: u.path) { return u }
        }
        return nil
    }

    /// 收它说的话：一行一个 JSON
    private final class Inbox {
        private let lock = NSLock()
        private var buf = Data()
        private var replies: [Int: [String: Any]] = [:]
        private var ended = false
        let bell = DispatchSemaphore(value: 0)

        func feed(_ d: Data) {
            lock.lock()
            if d.isEmpty { ended = true }
            buf.append(d)
            while let nl = buf.firstIndex(of: 10) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                buf.removeSubrange(buf.startIndex...nl)
                if let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                   let id = (o["id"] as? NSNumber)?.intValue, o["result"] != nil || o["error"] != nil { replies[id] = o }
            }
            lock.unlock()
            bell.signal()
        }

        func wait(_ id: Int, _ seconds: Double) -> [String: Any]? {
            let end = DispatchTime.now() + seconds
            while true {
                lock.lock()
                let r = replies[id]
                let over = ended
                lock.unlock()
                if r != nil || over { return r }
                if bell.wait(timeout: end) == .timedOut { return nil }
            }
        }
    }

    /// 在后台线程跑，一般一两秒
    private static func ask(_ exe: URL) -> Outcome {
        let p = Process()
        let input = Pipe()
        let output = Pipe()
        let box = Inbox()
        p.executableURL = exe
        p.arguments = ["app-server"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        let w = input.fileHandleForWriting
        _ = fcntl(w.fileDescriptor, F_SETNOSIGPIPE, 1)      // 它要是自己退了，往里写不能把 Wheel's eye 也带走
        output.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            box.feed(d)
        }
        do { try p.run() } catch { return .fail("打不开：\(error.localizedDescription)") }
        defer {
            try? w.close()
            for _ in 0..<20 where p.isRunning { usleep(100_000) }
            if p.isRunning { p.terminate() }
            for _ in 0..<10 where p.isRunning { usleep(100_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            output.fileHandleForReading.readabilityHandler = nil
        }
        func send(_ o: [String: Any]) -> Bool {
            guard var d = try? JSONSerialization.data(withJSONObject: o) else { return false }
            d.append(10)
            return (try? w.write(contentsOf: d)) != nil
        }
        let me: [String: Any] = ["name": "wheels_eye", "title": "Wheel's eye", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"]
        guard send(["method": "initialize", "id": 1, "params": ["clientInfo": me]]), let a = box.wait(1, 20), a["result"] != nil else { return .fail("没答应 initialize") }
        guard send(["method": "initialized", "params": [String: Any]()]), send(["method": "account/read", "id": 2, "params": ["refreshToken": false]]) else { return .fail("说到一半断了") }
        guard let b = box.wait(2, 20) else { return .fail("没回 account") }
        if let r = b["result"] as? [String: Any], (r["account"] as? [String: Any])?["type"] as? String != "chatgpt" { return .login }
        guard send(["method": "account/rateLimits/read", "id": 3]), let c = box.wait(3, 30) else { return .fail("没回额度") }
        guard let r = c["result"] as? [String: Any], let s = parse(r) else {
            return .fail(String(((c["error"] as? [String: Any])?["message"] as? String ?? "看不懂").prefix(120)))
        }
        return .ok(s)
    }

    static func parse(_ r: [String: Any]) -> Snap? {
        let by = r["rateLimitsByLimitId"] as? [String: Any]
        guard let l = (by?["codex"] as? [String: Any]) ?? (r["rateLimits"] as? [String: Any]) else { return nil }
        var s = Snap()
        s.plan = l["planType"] as? String ?? ""
        for k in ["primary", "secondary"] {
            guard let w = l[k] as? [String: Any], let pct = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let mins = (w["windowDurationMins"] as? NSNumber)?.intValue ?? 0
            let one = Window(pct: pct, mins: mins, resetsAt: (w["resetsAt"] as? NSNumber)?.doubleValue ?? 0)
            // 看时长分，不看名字：有的套餐只有每周那一条，它会排在第一个
            let short = mins > 0 ? (mins <= 1440) : (k == "primary")
            if short { s.five = one } else { s.week = one }
        }
        return s
    }

    private static func write(_ body: [String: Any]) {
        var j = body
        j["v"] = 1
        j["updated"] = Date().timeIntervalSince1970
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return }
        for dir in [StatusFile.dir, StatusFile.groupDir].compactMap({ $0 }) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? d.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
    }
}
