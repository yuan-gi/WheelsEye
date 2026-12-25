import Cocoa
import ApplicationServices

// 12-07 pet1.5 批5 写的，12-23 pet1.6 改成桌宠要才开（Bill 1.1 第 5、7 条）：
// 商店版桌宠（沙盒）看不到最前面的窗口是什么，Wheel's eye 替它看，它才知道你在看网页视频 / 自选的网站，好躺沙发。

/// 每 2 秒把最前面那个 app 的窗口标题、浏览器当前网址（默认关，菜单里打开；第一次系统会问能不能控制那个浏览器）
/// 写进共享文件夹的 front_window.json：{"t": 1970 起的秒数, "pid": 123, "title": "…", "url": "…"}
/// 只存最新这一条，不留历史，只给本机的桌宠读（桌宠 Activity.swift 的 WheelFront，10 秒内、pid 对得上才算）
final class FrontWindow {
    static var readURL: Bool {
        get { UserDefaults.standard.bool(forKey: "readBrowserURL") }
        set { UserDefaults.standard.set(newValue, forKey: "readBrowserURL") }
    }

    private let queue = DispatchQueue(label: "wheelseye.front", qos: .utility)
    private var timer: DispatchSourceTimer?      // 只在主线程上改
    // 下面这些只在 queue 上用
    private var urlKey = ""
    private var urlVal = ""
    private var urlAt = Date.distantPast
    private var lastBody = ""
    private var lastWrite = Date.distantPast

    private static let browsers: [String: String] = [
        "com.microsoft.edgemac": "tell application id \"com.microsoft.edgemac\" to get URL of active tab of front window",
        "com.google.chrome": "tell application id \"com.google.Chrome\" to get URL of active tab of front window",
        "com.brave.browser": "tell application id \"com.brave.Browser\" to get URL of active tab of front window",
        "company.thebrowser.browser": "tell application id \"company.thebrowser.Browser\" to get URL of active tab of front window",
        "com.apple.safari": "tell application id \"com.apple.Safari\" to get URL of front document",
    ]

    var on: Bool { timer != nil }

    /// 商店版桌宠开着「躺沙发 / 戴耳机」检测才看
    func set(_ want: Bool) {
        guard want != on, let g = StatusFile.groupDir else { return }
        if want {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: .seconds(2), leeway: .milliseconds(300))
            t.setEventHandler { [weak self] in self?.tick(g) }
            t.resume()
            timer = t
        } else {
            timer?.cancel()
            timer = nil
            queue.async { try? FileManager.default.removeItem(at: g.appendingPathComponent("front_window.json")) }
        }
        debugLog("最前面窗口的标题 / 网址：\(want ? "桌宠要用，开始写" : "桌宠不用了，停")")
    }

    private func tick(_ g: URL) {
        guard !ScreenState.shared.idle else { return }
        var pid: pid_t = 0
        var bundle = ""
        DispatchQueue.main.sync {
            if let f = NSWorkspace.shared.frontmostApplication {
                pid = f.processIdentifier
                bundle = (f.bundleIdentifier ?? "").lowercased()
            }
        }
        guard pid != 0 else { return }
        let title = AXIsProcessTrusted() ? (Self.frontTitle(pid) ?? "") : ""
        var url = ""
        if Self.readURL, let script = Self.browsers[bundle] {
            let key = bundle + "|" + title
            if key == urlKey && Date().timeIntervalSince(urlAt) < 30 {
                url = urlVal
            } else {
                DispatchQueue.main.sync {      // NSAppleScript 只能在主线程用；最多等 2 秒
                    var err: NSDictionary?
                    url = NSAppleScript(source: "with timeout of 2 seconds\n" + script + "\nend timeout")?
                        .executeAndReturnError(&err).stringValue ?? ""
                }
                urlKey = key
                urlVal = url
                urlAt = Date()
            }
        }
        // 内容没变就 5 秒才写一次（心跳），省得一直写硬盘
        let body = "\(pid)|\(title)|\(url)"
        guard body != lastBody || Date().timeIntervalSince(lastWrite) > 5 else { return }
        lastBody = body
        lastWrite = Date()
        let j: [String: Any] = ["t": Date().timeIntervalSince1970, "pid": Int(pid), "title": title, "url": url]
        guard let data = try? JSONSerialization.data(withJSONObject: j) else { return }
        try? FileManager.default.createDirectory(at: g, withIntermediateDirectories: true)
        try? data.write(to: g.appendingPathComponent("front_window.json"), options: .atomic)
    }

    /// 最前面那个 app 当前窗口的标题：焦点窗口读不到就换主窗口、再换第一个窗口（和桌宠 Activity.swift 里的一样）
    private static func frontTitle(_ pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        func title(_ win: AXUIElement) -> String? {
            var t: AnyObject?
            guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &t) == .success,
                  let s = t as? String, !s.isEmpty else { return nil }
            return s
        }
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var w: AnyObject?
            if AXUIElementCopyAttributeValue(app, attr as CFString, &w) == .success, let x = w, CFGetTypeID(x) == AXUIElementGetTypeID(),
               let t = title(x as! AXUIElement) { return t }
        }
        var ws: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ws) == .success, let list = ws as? [AXUIElement] {
            for w in list { if let t = title(w) { return t } }
        }
        return nil
    }
}
