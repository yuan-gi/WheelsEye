import Cocoa

// 11-26：屏幕睡了 / 锁屏 / 电脑要睡时，桌宠不画动画、Wheel's eye 不扫。
// Bill 报合盖背着走电脑是热的；日志里整夜全扫描一次 15 分钟，桌宠 27% CPU。
// 桌宠（src）和 Wheel's eye（helper/src）各有一份，内容一样。
final class ScreenState {
    static let shared = ScreenState()
    private let lock = NSLock()
    private var asleep = false
    private var locked = false

    /// 现在没人看得到屏幕
    var idle: Bool {
        lock.lock(); defer { lock.unlock() }
        return asleep || locked
    }

    private init() {
        let ws = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.willSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false),
            (NSWorkspace.didWakeNotification, false),
        ]
        for (name, v) in pairs {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.set(asleep: v) }
        }
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.set(locked: true) }
        dn.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.set(locked: false) }
    }

    private func set(asleep a: Bool? = nil, locked l: Bool? = nil) {
        lock.lock()
        let before = asleep || locked
        if let a = a { asleep = a }
        if let l = l { locked = l }
        let after = asleep || locked
        lock.unlock()
        if before != after { debugLog(after ? "屏幕睡了/锁了 → 暂停" : "屏幕回来了 → 继续") }
    }
}
