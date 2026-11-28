import Cocoa

// ClaudePetSensor（11-24）：没有窗口、常驻后台，只盯 Claude 桌面 app 在不在思考，
// 把状态写进一个文件给桌宠读。桌宠以后上 App Store（沙盒不让读别的 app 的界面），这个小程序留在外面。
//
// 状态文件：~/Library/Application Support/ClaudePet/claude_status.json
//   v          格式版本（现在是 1）
//   state      "generating" 在想 / "idle" 闲着 / "notRunning" Claude 没开 / "noPermission" 小程序没有辅助功能权限
//   since      进入这个状态的时间
//   lastStart  最近一次开始想的时间（没有就是 0）
//   lastDone   最近一次想完的时间（没有就是 0）——桌宠靠它不漏掉很短的一次思考
//   updated    最后写的时间，每 3 秒更新一次（心跳），桌宠超过 10 秒没看到更新就当小程序没开
// 时间都是 1970 年起的秒数。先写临时文件再换过去，桌宠不会读到写了一半的。
// 以后上架：换成 App Group 共享文件夹，只改 StatusFile.dir。

let sensorVersion = 2

private let logFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
}()

/// 日志：打到标准输出（~/Library/Logs/ClaudePetSensor.log），同时写一份到项目里的 sensor_live.log（Claude 那边能直接读）
func debugLog(_ s: String) {
    let line = "[\(logFormatter.string(from: Date()))] \(s)"
    print(line)
    fflush(stdout)
    LiveLog.write(line + "\n")
}

enum LiveLog {
    private static let queue = DispatchQueue(label: "claudepet.sensor.livelog")
    private static let url: URL? = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)   // 公开版：日志写 ~/Library/Logs/sensor_live.log
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return dir.appendingPathComponent("sensor_live.log")
    }()

    static func write(_ s: String) {
        guard let url = url, let data = s.data(using: .utf8) else { return }
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue > 5_000_000 {
                let old = url.deletingLastPathComponent().appendingPathComponent("sensor_live.old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            }
        }
    }
}

/// 写状态文件（只在主线程用）
final class StatusFile {
    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ClaudePet", isDirectory: true)
    static let url = dir.appendingPathComponent("claude_status.json")

    private var state = "notRunning"
    var current: String { state }   // 11-27 菜单栏小眼睛用
    private var since = Date()
    private var lastStart: Date?
    private var lastDone: Date?

    func set(_ s: AXScanner.Status) {
        let name: String
        switch s {
        case .generating: name = "generating"
        case .idle: name = "idle"
        case .notRunning: name = "notRunning"
        case .noPermission: name = "noPermission"
        }
        guard name != state else { return }
        let now = Date()
        if name == "generating" { lastStart = now }
        if state == "generating" { lastDone = now }      // 从在想变成别的 = 想完了（Claude 被关掉也算）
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
            "updated": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        try? data.write(to: Self.url, options: .atomic)    // .atomic = 先写临时文件再换过去
        // 11-24：商店版桌宠（沙盒）只能读 App Group 共享文件夹。它开过一次、建了这个文件夹，这里就多写一份
        // 11-28 pet1.1：改用系统给的 App Group 路径（containerURL）。只有带团队签名 + App Group 权限的版本才拿得到（Xcode / 公证版）；
        // install.sh 自签的版拿到 nil，不碰共享文件夹（免得系统弹「访问其他 App 的数据」）。成功/失败各记一次日志。
        if let g = Self.groupDir {
            do {
                try fm.createDirectory(at: g, withIntermediateDirectories: true)
                try data.write(to: g.appendingPathComponent("claude_status.json"), options: .atomic)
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
    var menuBar: MenuBar?   // 11-27 pet0.0

    func applicationDidFinishLaunching(_ n: Notification) {
        // 已经有一个在跑就退出（免得两个一起写文件）
        let me = ProcessInfo.processInfo.processIdentifier
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            debugLog("Wheel's eye 已经在跑了，这个退出")
            exit(0)
        }
        debugLog("Wheel's eye 启动（v\(sensorVersion)）。辅助功能权限：\(AXScanner.hasPermission ? "有" : "没有")")
        if !AXScanner.hasPermission { AXScanner.promptPermission() }

        _ = ScreenState.shared     // 11-26：开始听屏幕睡/锁（要在主线程建）
        status.write()
        menuBar = MenuBar(status: status)
        scanner.onStatus = { [weak self] s in self?.status.set(s) }    // 回到主线程才调
        scanner.start()
        refreshPid()

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(appsChanged(_:)), name: name, object: nil)
        }
        // 11-02 夜查：pid 丢了一整夜没找回 → 每 30 秒自己再找一次（从桌宠搬过来）
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshPid() }
        // 心跳：状态没变也每 3 秒写一次，桌宠靠 updated 知道小程序还活着
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.status.write() }
    }

    @objc private func appsChanged(_ n: Notification) { refreshPid() }

    private func refreshPid() {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: AXScanner.claudeBundleID).first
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
