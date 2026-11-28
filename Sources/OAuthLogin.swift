import Cocoa

// 11-27 pet0.0：从桌宠的 src/LoginWindow.swift 拷来，给方案 2 用


// 登录窗口：① 打开浏览器授权 ② 把网页上的代码粘回来
final class LoginWindowController: NSWindowController, NSWindowDelegate {
    private let usage: UsageService
    var onSuccess: (() -> Void)?

    private let field = NSTextField(frame: .zero)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var connectButton: NSButton!

    init(usage: UsageService) {
        self.usage = usage
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "Wheel's eye：Claude Code 方式登录（不推荐）"
        w.isReleasedWhenClosed = false
        w.level = .floating
        super.init(window: w)
        w.delegate = self
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private func label(_ s: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = bold ? NSFont.systemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 12.5)
        l.preferredMaxLayoutWidth = 410
        return l
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let step1 = label("① 点下面的按钮，浏览器会打开 Claude 的授权页面。登录后点「授权 / Authorize」。", bold: true)
        let openBtn = NSButton(title: "打开浏览器登录", target: self, action: #selector(openBrowser))
        openBtn.bezelStyle = .rounded

        let step2 = label("② 授权后网页上会显示一串代码，点「复制代码」，回到这里粘贴：", bold: true)
        field.placeholderString = "在这里粘贴代码（⌘V 或点右边的「粘贴」）"
        field.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        field.lineBreakMode = .byTruncatingMiddle
        let pasteBtn = NSButton(title: "粘贴", target: self, action: #selector(paste))
        pasteBtn.bezelStyle = .rounded
        let row = NSStackView(views: [field, pasteBtn])
        row.orientation = .horizontal
        row.spacing = 8

        connectButton = NSButton(title: "连接", target: self, action: #selector(connect))
        connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"

        status.font = NSFont.systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.preferredMaxLayoutWidth = 410

        let note = label("只用来读取你的 5 小时 / 本周额度，登录信息只存在这台电脑上。这个办法违反 Anthropic 条款，随时可能失效。")
        note.textColor = .tertiaryLabelColor
        note.font = NSFont.systemFont(ofSize: 11)

        let stack = NSStackView(views: [step1, openBtn, step2, row, connectButton, status, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        stack.setCustomSpacing(16, after: openBtn)
        stack.setCustomSpacing(14, after: row)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            row.widthAnchor.constraint(equalToConstant: 416),
        ])
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openBrowser() {
        let url = usage.beginLogin()
        NSWorkspace.shared.open(url)
        status.stringValue = "浏览器已经打开了。授权之后，把网页上的代码复制回来。"
    }

    @objc private func paste() {
        if let s = NSPasteboard.general.string(forType: .string) {
            field.stringValue = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @objc private func connect() {
        var code = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty, let s = NSPasteboard.general.string(forType: .string) {
            code = s.trimmingCharacters(in: .whitespacesAndNewlines)
            field.stringValue = code
        }
        if code.isEmpty {
            status.stringValue = "先把代码粘贴进来。"
            return
        }
        if !usage.hasPendingLogin {
            status.stringValue = "先点「打开浏览器登录」，用新拿到的代码。"
            return
        }
        connectButton.isEnabled = false
        status.stringValue = "连接中…"
        usage.completeLogin(pasted: code) { [weak self] r in
            guard let self = self else { return }
            self.connectButton.isEnabled = true
            switch r {
            case .success:
                self.status.stringValue = "✅ 连接成功"
                self.field.stringValue = ""
                self.onSuccess?()
                self.close()
            case .failure(let e):
                self.status.stringValue = "❌ 没连上：\(e.describe)\n重新点「打开浏览器登录」，拿新代码再试一次。"
            }
        }
    }
}
