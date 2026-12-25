import Cocoa

// 11-27 pet0.0：Wheel's eye 的菜单栏小眼睛 + 「高级」里的方案 2（Claude Code 方式读额度，默认关）

enum WheelsEyePaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = base.appendingPathComponent("WheelsEye", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var auth: URL { support.appendingPathComponent("auth.json") }
}

/// 方案 2 读到的额度写给桌宠：~/Library/Application Support/ClaudePet/ 一份，App Group 共享文件夹一份（商店版桌宠读这个）
///   v=1，updated=写的时间；打开着：session / week = {pct, resetsAt}；关着：off=true
enum UsageFile {
    static let name = "usage_wheelseye.json"

    static func write(_ s: UsageSnapshot?) {
        var j: [String: Any] = ["v": 1, "updated": Date().timeIntervalSince1970]
        if let s = s {
            func w(_ x: UsageWindow) -> [String: Any] {
                ["pct": x.pct, "resetsAt": x.resetsAt?.timeIntervalSince1970 ?? 0]
            }
            j["session"] = w(s.session)
            j["week"] = w(s.week)
        } else {
            j["off"] = true
        }
        guard let data = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: StatusFile.dir, withIntermediateDirectories: true)
        try? data.write(to: StatusFile.dir.appendingPathComponent(name), options: .atomic)
        if let g = StatusFile.groupDir {      // 11-28 pet1.1：groupDir 改成可选（只有团队签名版才有）
            try? fm.createDirectory(at: g, withIntermediateDirectories: true)
            try? data.write(to: g.appendingPathComponent(name), options: .atomic)
        }
    }
}

final class MenuBar: NSObject, NSMenuDelegate {
    static let enabledKey = "oauthUsageEnabled"
    static let pollInterval: TimeInterval = 600

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status: StatusFile
    private let apps: [AppWatch]      // 12-23 pet1.6 三家
    private let usage = UsageService()
    private var login: LoginWindowController?
    private var last: UsageSnapshot?
    private var lastError: String?
    private var fetching = false
    private var nextFetch = Date()
    private var backoff: TimeInterval = 300
    private var authRetried = false
    private var iconName = ""

    private var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    init(status: StatusFile, apps: [AppWatch]) {
        self.status = status
        self.apps = apps
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        updateIcon()
        if !enabled { UsageFile.write(nil) }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
        debugLog("菜单栏小眼睛装好了。方案 2（Claude Code 方式读额度）：\(enabled ? "开" : "关")")
    }

    // MARK: - 图标

    private func updateIcon() {
        let name: String
        // 12-23 pet1.6 三家：哪个在想都是实心眼睛
        switch apps.contains(where: { $0.on && $0.file.current == "generating" }) ? "generating" : status.current {
        case "generating": name = "eye.fill"
        case "noPermission": name = "eye.trianglebadge.exclamationmark"
        case "notRunning": name = "eye.slash"
        default: name = ClaudeLaunch.needRemind || apps.contains(where: { $0.needRemind }) ? "eye.trianglebadge.exclamationmark" : "eye"      // 12-23 pet1.6
        }
        guard name != iconName else { return }
        iconName = name
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Wheel's eye")
            ?? NSImage(systemSymbolName: "eye", accessibilityDescription: "Wheel's eye")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.toolTip = "Wheel's eye：\(stateText)"
    }

    private var stateText: String {
        switch status.current {
        case "generating": return "Claude 在思考"
        case "idle": return "Claude 闲着"
        case "notRunning": return "Claude 没开"
        case "noPermission": return "没有辅助功能权限，看不到 Claude"
        default: return status.current
        }
    }

    // MARK: - 方案 2：定时读额度

    private func tick() {
        updateIcon()
        guard enabled, usage.isLoggedIn, !fetching, Date() >= nextFetch else { return }
        fetch()
    }

    private func fetch() {
        fetching = true
        nextFetch = Date().addingTimeInterval(Self.pollInterval)
        usage.fetchUsage { [weak self] r in
            guard let self = self else { return }
            self.fetching = false
            guard self.enabled else { return }   // 读的时候被关掉了
            switch r {
            case .success(let s):
                self.authRetried = false
                self.backoff = 300
                self.last = s
                self.lastError = nil
                UsageFile.write(s)
                debugLog("方案 2 读额度：5小时 \(Int(s.session.pct))%，本周 \(Int(s.week.pct))%")
            case .failure(let e):
                self.lastError = e.describe
                debugLog("方案 2 读额度失败：\(e.describe)")
                switch e {
                case .notLoggedIn:
                    self.usage.logout()
                    UsageFile.write(nil)
                case .http(429, _):
                    self.backoff = min(self.backoff * 2, 1800)
                    self.nextFetch = Date().addingTimeInterval(self.backoff)
                case .http(401, _):
                    if !self.authRetried {
                        self.authRetried = true
                        self.usage.expireAccessToken()
                        self.nextFetch = Date().addingTimeInterval(5)
                    } else {
                        self.usage.logout()
                        UsageFile.write(nil)
                    }
                default:
                    self.nextFetch = Date().addingTimeInterval(60)
                }
            }
        }
    }

    // MARK: - 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ m: NSMenu, _ title: String, _ sel: Selector?) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            it.isEnabled = sel != nil
            m.addItem(it)
            return it
        }
        _ = add(menu, stateText, nil)
        for a in apps where a.on { _ = add(menu, a.stateText, nil) }      // 12-23 pet1.6 三家
        if !AXScanner.hasPermission {
            _ = add(menu, "打开辅助功能权限…", #selector(openPermission))
        }
        // 12-23 pet1.6 后台检测
        if ClaudeLaunch.ok == false {
            _ = add(menu, "Claude 切到后台会检测不到，点下面重启一下", nil)
        }
        for a in apps where a.on && a.ok == false {      // 12-23 pet1.6 补完
            _ = add(menu, "\(a.p.name) 全被盖住时会检测不到，点下面重启一下", nil)
        }
        menu.addItem(.separator())
        for a in apps where a.on && a.ok == false {      // 12-23 pet1.6 三家：只有 ChatGPT 会到这儿
            _ = add(menu, "重启 \(a.p.name)（窗口被盖住也能检测思考）", #selector(restartApp(_:)))
            menu.items.last?.representedObject = a.p.key
        }
        _ = add(menu, "重启 Claude（让后台也能检测思考）", #selector(restartClaude))
        // 12-23 pet1.6 补完：ChatGPT 也算
        let who = apps.contains { $0.on && $0.p.key == "chatgpt" } ? "Claude、ChatGPT" : "Claude"
        let auto = add(menu, "自动：\(who) 打开后帮我重启一次", #selector(pickAuto))
        auto.state = ClaudeLaunch.mode == .auto ? .on : .off
        let remind = add(menu, "提醒：只冒个泡叫我去点", #selector(pickRemind))
        remind.state = ClaudeLaunch.mode == .remind ? .on : .off
        menu.addItem(.separator())
        if StatusFile.groupDir != nil {      // 12-23 pet1.6 补完
            let u = add(menu, "读浏览器网址（给桌宠认自选的网站，默认关）", #selector(toggleReadURL))
            u.state = FrontWindow.readURL ? .on : .off
            menu.addItem(.separator())
        }

        let adv = NSMenu()
        adv.autoenablesItems = false
        let toggle = add(adv, "用 Claude Code 方式读额度（不推荐）", #selector(toggleOAuth))
        toggle.state = enabled ? .on : .off
        if enabled {
            if usage.isLoggedIn {
                if let s = last {
                    _ = add(adv, "5 小时用了 \(Int(s.session.pct))% · 本周用了 \(Int(s.week.pct))%", nil)
                } else {
                    _ = add(adv, lastError.map { "没读到：\($0)" } ?? "正在读取额度…", nil)
                }
                _ = add(adv, "立即刷新", #selector(refreshNow))
                _ = add(adv, "退出登录", #selector(logout))
            } else {
                _ = add(adv, "登录…", #selector(openLogin))
            }
        }
        let advItem = NSMenuItem(title: "高级", action: nil, keyEquivalent: "")
        advItem.submenu = adv
        menu.addItem(advItem)

        menu.addItem(.separator())
        _ = add(menu, "退出 Wheel's eye", #selector(quit))
    }

    @objc private func openPermission() {
        AXScanner.promptPermission()
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(u)
        }
    }

    @objc private func toggleOAuth() {
        if enabled {
            enabled = false
            UsageFile.write(nil)
            debugLog("方案 2 关掉了")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "用 Claude Code 方式读额度？"
        a.informativeText = """
        这个办法是假装成 Anthropic 官方的 Claude Code 去登录、读你的额度。

        • 违反 Anthropic 的使用条款。2026 年 2 月起，Anthropic 已经明确禁止第三方这样用。
        • 这个通行证随时可能失效，失效了就读不到额度。
        • 你的 Claude 账号可能因此受影响（比如被限制）。

        更稳妥的做法：在 Big!fat!wheel 右键「登录…」，用网页登录读额度。

        确定要打开吗？
        """
        a.addButton(withTitle: "不打开")
        a.addButton(withTitle: "我明白风险，打开")
        guard a.runModal() == .alertSecondButtonReturn else {
            debugLog("方案 2：用户看了警告，没打开")
            return
        }
        enabled = true
        nextFetch = Date()
        debugLog("方案 2：用户看了警告，打开了")
        if usage.isLoggedIn { fetch() } else { openLogin() }
    }

    @objc private func openLogin() {
        if login == nil {
            let w = LoginWindowController(usage: usage)
            w.onSuccess = { [weak self] in
                guard let self = self else { return }
                self.nextFetch = Date()
                self.fetch()
            }
            login = w
        }
        login?.present()
    }

    @objc private func refreshNow() {
        guard !fetching else { return }
        fetch()
    }

    @objc private func logout() {
        usage.logout()
        last = nil
        lastError = nil
        UsageFile.write(nil)
    }

    // 12-23 pet1.6 后台检测。「自动」「提醒」二选一；点已经打勾的那个 = 都不要
    @objc private func restartClaude() { ClaudeLaunch.relaunch("菜单") }
    @objc private func restartApp(_ it: NSMenuItem) {
        if let a = apps.first(where: { $0.p.key == it.representedObject as? String }) { AppRestart.run(a, "菜单") }
    }
    @objc private func pickAuto() { ClaudeLaunch.mode = ClaudeLaunch.mode == .auto ? .off : .auto }
    @objc private func pickRemind() { ClaudeLaunch.mode = ClaudeLaunch.mode == .remind ? .off : .remind }

    // 12-23 pet1.6 补完
    @objc private func toggleReadURL() {
        FrontWindow.readURL.toggle()
        debugLog("读浏览器网址：\(FrontWindow.readURL ? "开" : "关")")
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
