import Cocoa

// 12-23 pet1.6：ChatGPT / Gemini / DeepSeek 一家一份：找它的进程、开检测、写状态文件。
// 桌宠右键「盯哪几个 app」里勾了才看，没勾的不碰（读它的界面要花它一点电）。

/// 桌宠要什么。它写在 watch_apps.json 里：{"v": 1, "apps": ["claude", "chatgpt"], "front": 1, "gpt": 1, "gptAt": 0, "t": 写的时间}
/// gpt = 要不要读 GPT 额度，gptAt = 上次点「立即刷新」的时间（GPTUsage.swift，12-25 pet1.8）
/// apps = 勾了哪几个 app；front = 要不要替它看最前面的窗口（FrontWindow.swift，12-23 pet1.6 补完）
/// 自装版写在 ~/Library/Application Support/ClaudePet，商店版写在共享文件夹，两边合起来算。
/// 桌宠每 5 分钟重写一次；超过半小时没写 = 桌宠没开了，就不看了
enum WatchList {
    static let name = "watch_apps.json"

    static func read() -> (apps: Set<String>, front: Bool, gpt: Bool, gptAt: Double) {
        var r: (apps: Set<String>, front: Bool, gpt: Bool, gptAt: Double) = ([], false, false, 0)
        for dir in [StatusFile.dir, StatusFile.groupDir].compactMap({ $0 }) {
            guard let d = FileManager.default.contents(atPath: dir.appendingPathComponent(name).path),
                  let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let t = j["t"] as? Double, abs(Date().timeIntervalSince1970 - t) < 1800,
                  let apps = j["apps"] as? [String] else { continue }
            r.apps.formUnion(apps)
            if (j["front"] as? Int) == 1 { r.front = true }
            if (j["gpt"] as? Int) == 1 { r.gpt = true }
            r.gptAt = max(r.gptAt, j["gptAt"] as? Double ?? 0)
        }
        return r
    }
}

/// 全部在主线程上用
final class AppWatch {
    let p: AppProfile
    let file: StatusFile
    private let scanner: AppScanner
    private(set) var on = false
    private(set) var pid: pid_t = 0
    /// ChatGPT：这次打开时带没带「后台也刷新」的参数。nil = 没开，或者看不出来
    private(set) var ok: Bool?
    private var lostSince: Date?
    private var lastAuto = Date.distantPast      // 上次自动重启的时间（2 分钟内不来第二次，免得关了又关）

    /// 12-23 pet1.6 补完：要不要提醒。跟 Claude 一样，选了「自动」但没赶上重启的（早就开着了）也提醒
    var needRemind: Bool { on && ok == false && ClaudeLaunch.mode != .off && !AppRestart.isBusy(self) }

    init(_ p: AppProfile) {
        self.p = p
        scanner = AppScanner(p)
        file = StatusFile(fileName: p.file)
        scanner.onStatus = { [weak self] s in      // 回到主线程才调
            guard let self = self else { return }
            self.file.set(s, quiet: self.scanner.quiet)
        }
    }

    var running: NSRunningApplication? {
        for b in p.bundles {
            if let a = NSRunningApplication.runningApplications(withBundleIdentifier: b).first(where: { !$0.isTerminated }) { return a }
        }
        return nil
    }

    /// 每 3 秒、还有 app 打开关掉的时候叫一次
    func sync(_ want: Bool) {
        if want != on {
            on = want
            debugLog("\(p.name)：\(want ? "桌宠勾了它，开始看" : "桌宠没勾它，不看了")")
            if want { scanner.start() }
        }
        var now = on ? (running?.processIdentifier ?? 0) : 0
        // 系统的 app 列表偶尔会漏掉一个还开着的 app（12-23 17:12 漏了 Claude 17 秒）→ 进程还在就先当它开着，最多一分钟
        if on && now == 0 && pid != 0 && kill(pid, 0) == 0 {
            let t = lostSince ?? Date()
            lostSince = t
            if Date().timeIntervalSince(t) < 60 { now = pid }
        } else {
            lostSince = nil
        }
        if now != pid {
            pid = now
            ok = now != 0 && p.key == "chatgpt" ? ClaudeLaunch.hasArgs(now) : nil
            if ok != nil { debugLog("这次的 \(p.name)（\(now)）：\(ok == true ? "带了后台参数" : "普通方式打开的，全被盖住时会停住")") }
            scanner.setPid(now)
            // 选了「自动」：只在它刚打开的时候重启；早就开着的不动，免得你正用着被关掉
            if ok == false, ClaudeLaunch.mode == .auto, !AppRestart.isBusy(self), Date().timeIntervalSince(lastAuto) > 120,
               Date().timeIntervalSince(running?.launchDate ?? .distantPast) < 60 {
                lastAuto = Date()
                AppRestart.run(self, "自动")
            }
        }
        if on {      // 心跳
            file.plain = ok == false
            file.remind = needRemind ? Int(pid) : 0
            file.write()
        }
    }

    var stateText: String {
        switch file.current {
        case "generating": return "\(p.name) 在思考"
        case "idle": return "\(p.name) 闲着"
        case "notRunning": return "\(p.name) 没开"
        default: return "看不到 \(p.name)"
        }
    }
}

/// 关掉一个 app，再带参数打开：窗口被盖住也照常刷新（参数跟 Claude 用的一样，见 ClaudeLaunch）
enum AppRestart {
    private static var busy: Set<String> = []

    static func isBusy(_ w: AppWatch) -> Bool { w.p.bundles.contains { busy.contains($0) } }

    static func run(_ w: AppWatch, _ why: String) {
        guard let app = w.running, let bundle = app.bundleIdentifier, let url = app.bundleURL, !busy.contains(bundle) else { return }
        busy.insert(bundle)
        debugLog("重启 \(w.p.name)（\(why)）")
        app.terminate()
        wait(w.p.name, bundle, url, 0)
    }

    private static func wait(_ name: String, _ bundle: String, _ url: URL, _ tries: Int) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).contains(where: { !$0.isTerminated }) {
            guard tries < 40 else {      // 20 秒还没退出（可能在问你要不要退出）→ 不硬关
                debugLog("重启 \(name)：20 秒了还没退出，这次算了")
                busy.remove(bundle)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { wait(name, bundle, url, tries + 1) }
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ClaudeLaunch.args
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
            DispatchQueue.main.async {
                if let err = err { debugLog("重启 \(name)：打开失败 \(err.localizedDescription)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { busy.remove(bundle) }      // 等认出新开的这个再说
            }
        }
    }
}
