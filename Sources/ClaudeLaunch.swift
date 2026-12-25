import Cocoa
import Darwin

// 12-23 pet1.6：后台检测。
// Claude 平常打开时，窗口到了后台（你在别的全屏桌面）页面就停住不刷新，停止按钮一直挂着，要等你切回去才知道它答完了。
// 带下面三个参数打开，后台也照常刷新（桌宠自装版的「重启 Claude」一直是这么做的）。
// 日志：12-23 普通方式打开时，后台答完 6 次全是切回去那一刻才看到；16:03 带参数重开后，人在别的 app 里，答完 2 秒就报了。
// 用户在小眼睛菜单里选：自动帮我重启 / 只提醒 / 都不勾 = 不管。
enum ClaudeLaunch {
    static let args = ["--disable-backgrounding-occluded-windows",
                       "--disable-renderer-backgrounding",
                       "--disable-background-timer-throttling"]

    enum Mode: String { case auto, remind, off }
    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: "claudeLaunchMode") ?? "") ?? .remind }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "claudeLaunchMode")
            debugLog("后台检测：选了\(newValue == .auto ? "自动重启" : newValue == .remind ? "提醒" : "都不要")")
        }
    }

    // 下面这些只在主线程用
    private(set) static var pid: pid_t = 0          // 现在这个 Claude
    private(set) static var ok: Bool?               // 它在后台能不能检测；nil = 没开，或者看不出来
    private static var busyUntil = Date.distantPast // 正在帮它重启，这段时间不判断、不提醒
    private static var lastAuto = Date.distantPast  // 上次自动重启的时间（2 分钟内不来第二次，免得关了又关）

    /// 要不要提醒（桌宠冒泡、小眼睛变感叹号）。选了「自动」但没赶上重启的（Claude 早就开着了）也提醒
    static var needRemind: Bool { ok == false && mode != .off && Date() >= busyUntil }

    /// 找到的 Claude 变了（新打开、重开、关掉）就看一眼它是怎么打开的
    static func look(_ app: NSRunningApplication?) {
        let p = app?.processIdentifier ?? 0
        guard p != pid else { return }
        pid = p
        guard p != 0 else { ok = nil; return }
        ok = hasArgs(p)
        debugLog("这次的 Claude（\(p)）：\(ok == true ? "后台也能检测" : ok == false ? "普通方式打开的，到后台会停住" : "看不出是怎么打开的")")
        guard ok == false, mode == .auto, Date() >= busyUntil else { return }
        // 只在它刚打开的时候重启；早就开着的不动，免得你正用着被关掉
        let age = Date().timeIntervalSince(app?.launchDate ?? .distantPast)
        guard age < 60, Date().timeIntervalSince(lastAuto) > 120 else { return }
        lastAuto = Date()
        relaunch("自动")
    }

    /// 关掉 Claude，再带参数打开。没开着就直接打开
    static func relaunch(_ why: String) {
        guard Date() >= busyUntil else { return }
        busyUntil = Date().addingTimeInterval(30)
        debugLog("重启 Claude（\(why)）")
        for a in running() { a.terminate() }
        waitThenOpen(0)
    }

    private static func running() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: AXScanner.claudeBundleID).filter { !$0.isTerminated }
    }

    private static func waitThenOpen(_ tries: Int) {
        if !running().isEmpty {
            guard tries < 40 else {          // 20 秒还没退出（可能在问你要不要退出）→ 不硬关
                debugLog("重启 Claude：20 秒了还没退出，这次算了")
                busyUntil = .distantPast
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { waitThenOpen(tries + 1) }
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AXScanner.claudeBundleID) else {
            debugLog("重启 Claude：找不到 Claude")
            busyUntil = .distantPast
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = args
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
            DispatchQueue.main.async {
                if let err = err { debugLog("重启 Claude：打开失败 \(err.localizedDescription)") }
                busyUntil = Date().addingTimeInterval(3)
            }
        }
    }

    // MARK: - 看一个进程打开时带了哪些参数

    /// true = 带了，false = 没带，nil = 读不到
    static func hasArgs(_ p: pid_t) -> Bool? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, p]
        var size = 1 << 20
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        guard let list = parse(buf, size) else { return nil }
        return list.contains(args[0])
    }

    /// 系统给的格式：参数个数（4 字节）+ 程序路径 + 几个 0 + 一个个参数（0 隔开）+ 环境变量（不看）
    static func parse(_ buf: [UInt8], _ size: Int) -> [String]? {
        guard size > 4, size <= buf.count else { return nil }
        let argc = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        guard argc > 0 else { return nil }
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }
        while i < size && buf[i] == 0 { i += 1 }
        var out: [String] = []
        var start = i
        while i < size && out.count < argc {
            if buf[i] == 0 {
                out.append(String(decoding: buf[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        return out.isEmpty ? nil : out
    }
}
