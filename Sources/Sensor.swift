import Cocoa

// ClaudePetSensor（11-24）：没有窗口、常驻后台，盯 Claude 桌面 app 在不在思考，
// 12-23 pet1.6 三家：桌宠勾了 ChatGPT / Gemini / DeepSeek 的话也一起盯（AppScanner.swift、AppWatch.swift），
// 各写一个格式一样的文件：gpt_status.json、gemini_status.json、ds_status.json
// 把状态写进一个文件给桌宠读。桌宠以后上 App Store（沙盒不让读别的 app 的界面），这个小程序留在外面。
//
// 状态文件：~/Library/Application Support/ClaudePet/claude_status.json
//   v          格式版本（现在是 1）
//   state      "generating" 在想 / "idle" 闲着 / "notRunning" Claude 没开 / "noPermission" 小程序没有辅助功能权限
//   since      进入这个状态的时间
//   lastStart  最近一次开始想的时间（没有就是 0）
//   lastDone   最近一次想完的时间（没有就是 0）——桌宠靠它不漏掉很短的一次思考
//   remind     不是 0 = 要桌宠冒泡提醒重启它（数字 = 进程号，每个只冒一次）；plain 1 = 普通方式打开的，被盖住会停住（12-23 pet1.6 补完）
//   quiet      1 = 这次变成 idle 不是想完了，是换到了一个没在思考的对话（12-23 只看眼前）——桌宠不冒「思考完成」
//   blur       上次「看不清了，不知道想完没有」的时间，没有就是 0（12-27 pet2.2）——桌宠冒一句
//   updated    最后写的时间，每 3 秒更新一次（心跳），桌宠超过 10 秒没看到更新就当小程序没开
// 时间都是 1970 年起的秒数。先写临时文件再换过去，桌宠不会读到写了一半的。
// 以后上架：换成 App Group 共享文件夹，只改 StatusFile.dir。

let sensorVersion = 2

private let logFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
}()

/// 日志：只打到标准输出，不写文件
func debugLog(_ s: String) {
    let line = "[\(logFormatter.string(from: Date()))] \(s)"
    print(line)
    fflush(stdout)
}

/// 写状态文件（只在主线程用）
final class StatusFile {
    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ClaudePet", isDirectory: true)
    static let claude = "claude_status.json"
    private let fileName: String      // 12-23 pet1.6 三家：一家一个文件

    init(fileName: String = StatusFile.claude) { self.fileName = fileName }
    var plain = false      // 12-23 pet1.6 补完：这两项 ChatGPT 用，AppWatch 填；Claude 的在 write() 里问 ClaudeLaunch
    var remind = 0

    private var state = "notRunning"
    var current: String { state }   // 11-27 菜单栏小眼睛用
    private var since = Date()
    private var lastStart: Date?
    private var lastDone: Date?
    private var quiet = false      // 12-23 pet1.6
    private var blur: Date?        // 12-27 pet2.2

    func set(_ s: AXScanner.Status, quiet q: Bool = false, blur b: Date? = nil) {
        let name: String
        switch s {
        case .generating: name = "generating"
        case .idle: name = "idle"
        case .notRunning: name = "notRunning"
        case .noPermission: name = "noPermission"
        }
        if let b = b { blur = b }
        guard name != state else { return }
        let now = Date()
        if name == "generating" { lastStart = now }
        quiet = q && name == "idle"
        if state == "generating" && !quiet { lastDone = now }      // 从在想变成别的 = 想完了（Claude 被关掉也算；换到别的对话不算）
        state = name
        since = now
        write()
    }

    func write() {
        func t(_ d: Date?) -> Double { d?.timeIntervalSince1970 ?? 0 }
        let j: [String: Any] = [
            "v": sensorVersion,
            "state": state,
            "since": t(since),
            "lastStart": t(lastStart),
            "lastDone": t(lastDone),
            "quiet": quiet ? 1 : 0,
            "blur": t(blur),
            "updated": Date().timeIntervalSince1970,
            "plain": (fileName == Self.claude ? ClaudeLaunch.ok == false : plain) ? 1 : 0,
            "remind": fileName != Self.claude ? remind : ClaudeLaunch.needRemind ? Int(ClaudeLaunch.pid) : 0,      // 12-23 pet1.6：不是 0 = 桌宠冒泡提醒重启 Claude，每个数只冒一次
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        try? data.write(to: Self.dir.appendingPathComponent(fileName), options: .atomic)    // .atomic = 先写临时文件再换过去
        // 11-24：商店版桌宠（沙盒）只能读 App Group 共享文件夹。它开过一次、建了这个文件夹，这里就多写一份
        // 11-28 pet1.1：改用系统给的 App Group 路径（containerURL）。只有带团队签名 + App Group 权限的版本才拿得到（Xcode / 公证版）；
        // install.sh 自签的版拿到 nil，不碰共享文件夹（免得系统弹「访问其他 App 的数据」）。成功/失败各记一次日志。
        if let g = Self.groupDir {
            do {
                try fm.createDirectory(at: g, withIntermediateDirectories: true)
                try data.write(to: g.appendingPathComponent(fileName), options: .atomic)
                if Self.groupLog != "ok" { Self.groupLog = "ok"; debugLog("共享文件夹写入 OK：\(g.path)") }
            } catch {
                if Self.groupLog != "fail" { Self.groupLog = "fail"; debugLog("共享文件夹写入失败：\(error.localizedDescription)") }
            }
        } else if Self.groupLog != "nil" {
            Self.groupLog = "nil"; debugLog("没有 App Group 权限（自签版），不写共享文件夹")
        }
    }
    static var groupLog = ""
    static let groupDir: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.tianyuanwang.bigfatwheel")?
        .appendingPathComponent("ClaudePet", isDirectory: true)
}

final class SensorDelegate: NSObject, NSApplicationDelegate {
    let scanner = AXScanner()
    let status = StatusFile()
    let apps = AppProfile.all.map { AppWatch($0) }      // 12-23 pet1.6 三家
    let front = FrontWindow()      // 12-23 pet1.6 补完
    let gpt = GPTUsage()           // 12-25 pet1.8：GPT 额度
    private var gptWas = ""
    var menuBar: MenuBar?   // 11-27 pet0.0

    func applicationDidFinishLaunching(_ n: Notification) {
        // 已经有一个在跑就退出（免得两个一起写文件）
        let me = ProcessInfo.processInfo.processIdentifier
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            debugLog("Wheel's eye 已经在跑了，这个退出")
            exit(0)
        }
        debugLog("Wheel's eye 启动（v\(sensorVersion)，12-27 看不清会说，\(Bundle.main.bundleIdentifier ?? "?")）。辅助功能权限：\(AXScanner.hasPermission ? "有" : "没有")")
        if !AXScanner.hasPermission { AXScanner.promptPermission() }

        _ = ScreenState.shared     // 11-26：开始听屏幕睡/锁（要在主线程建）
        if AXScanner.hasPermission { status.write() } else { status.set(.noPermission) }      // 12-27 pet2.2：一上来就说没权限，不然头一秒写的是「没开」，桌宠的单子会当成有权限
        menuBar = MenuBar(status: status, apps: apps)
        scanner.onStatus = { [weak self] s in self?.status.set(s, quiet: self?.scanner.quiet ?? false, blur: self?.scanner.blurAt) }    // 回到主线程才调
        scanner.start()
        refreshPid()
        syncApps()

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(appsChanged(_:)), name: name, object: nil)
        }
        // 11-02 夜查：pid 丢了一整夜没找回 → 每 30 秒自己再找一次（从桌宠搬过来）
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshPid() }
        // 心跳：状态没变也每 3 秒写一次，桌宠靠 updated 知道小程序还活着
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.status.write()
            self?.syncApps()
            self?.checkRestart()
        }
    }

    @objc private func appsChanged(_ n: Notification) {
        refreshPid()
        syncApps()
    }

    /// 12-23 pet1.6 三家：桌宠勾了哪几个就看哪几个
    private func syncApps() {
        let want = WatchList.read()
        for a in apps { a.sync(want.apps.contains(a.p.key)) }
        front.set(want.front)
        gpt.sync(want.gpt, askedAt: want.gptAt)
        if let c = apps.first(where: { $0.p.key == "chatgpt" }) {      // 它刚答完：额度多半变了
            if gptWas == "generating" && c.file.current != "generating" { gpt.soon() }
            gptWas = c.file.current
        }
    }

    /// 12-23 pet1.6 补完：桌宠要重启 ChatGPT（商店版在沙盒里，Claude 也关不了）→ 它放一个 restart_app.request，里面写重启谁，这里看到就办
    private func checkRestart() {
        for dir in [StatusFile.dir, StatusFile.groupDir].compactMap({ $0 }) {
            let req = dir.appendingPathComponent("restart_app.request")
            guard let d = FileManager.default.contents(atPath: req.path) else { continue }
            let at = (try? FileManager.default.attributesOfItem(atPath: req.path))?[.modificationDate] as? Date ?? .distantPast
            try? FileManager.default.removeItem(at: req)
            guard Date().timeIntervalSince(at) < 30 else { continue }      // 我没开的时候留下的，过期了
            let key = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "claude" {
                ClaudeLaunch.relaunch("桌宠")
            } else if let a = apps.first(where: { $0.p.key == key }) {
                AppRestart.run(a, "桌宠")
            }
        }
    }

    private var lastPid: pid_t = 0
    private var recheck = false

    private func refreshPid() {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: AXScanner.claudeBundleID).first
        // 12-23 pet1.6：17:12 系统的 app 列表漏掉了 Claude，17 秒后又有了（同一个进程，一直开着）。以前会当成 Claude 关了，
        // 桌宠就冒一次「思考完成」。进程还在就先不动，2 秒后再看
        if app == nil && lastPid != 0 && kill(lastPid, 0) == 0 {
            guard !recheck else { return }
            recheck = true
            debugLog("系统说 Claude 没开，可是它的进程（\(lastPid)）还在 → 先当它开着，2 秒后再看")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.recheck = false
                self?.refreshPid()
            }
            return
        }
        lastPid = app?.processIdentifier ?? 0
        ClaudeLaunch.look(app)      // 12-23 pet1.6：看它是怎么打开的，后台能不能检测
        scanner.setPid(app?.processIdentifier ?? 0)
    }
}

@main
enum SensorMain {
    static let delegate = SensorDelegate()
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
