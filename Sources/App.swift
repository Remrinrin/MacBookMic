import AppKit
import AVFoundation
import Carbon.HIToolbox
import Security

// Keep the role and its secret together. Neither is stored in the app bundle.
enum Settings {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.maclab.MacBookMic",
        kSecAttrAccount as String: "pairing-v1"
    ]
    private static func check(_ result: OSStatus) throws {
        if result != errSecSuccess { throw MicError("无法访问登录钥匙串 (\(result))") }
    }
    static func read() throws -> (Role, Pairing)? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        try check(result)
        guard let data = item as? Data, let raw = String(data: data, encoding: .utf8),
              let sep = raw.firstIndex(of: ":"), let role = Role(rawValue: String(raw[..<sep])) else {
            throw MicError("钥匙串中的配对配置无效")
        }
        return (role, try Pairing(code: String(raw[raw.index(after: sep)...])))
    }
    static func save(_ role: Role, _ pair: Pairing) throws {
        let value = Data((role.rawValue + ":" + pair.code).utf8)
        var q = query
        q[kSecValueData as String] = value
        let result = SecItemAdd(q as CFDictionary, nil)
        if result == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary))
        } else { try check(result) }
    }
    static func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        if result != errSecItemNotFound { try check(result) }
    }
}

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var update: (Bool) -> Void = { _ in }

    func register() -> Bool {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        let result = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            hotKey.update(GetEventKind(event) == UInt32(kEventHotKeyPressed))
            return noErr
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return false }
        let id = EventHotKeyID(signature: 0x4D4C4D43, id: 1)
        return RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | shiftKey), id, target, 0, &ref) == noErr
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@main final class MicApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = MicApp()
        // Accessory apps have no default Edit menu for Cmd-V in the pairing field.
        let bar = NSMenu()
        let root = NSMenuItem()
        bar.addItem(root)
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        root.submenu = edit
        app.mainMenu = bar
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private var item: NSStatusItem!
    private var session: Session?
    private var key: HotKey?
    private var shortcutOK = false
    private var paused = false
    private var sleeping = false
    private let menu = NSMenu()
    private var line = NSMenuItem()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(sleep), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        refresh()
        do {
            if let (role, pair) = try Settings.read() { activate(role, pair) }
            else { welcome() }
        } catch { show(error.localizedDescription) }
    }

    private func alert(_ title: String, _ detail: String) -> NSAlert {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        return a
    }
    private func show(_ detail: String) { alert("MacBook Mic", detail).runModal() }

    private func welcome() {
        let a = alert("这台 Mac 用来做什么？", "在 Mac mini 上接收语音，在 MacBook 上共享内建麦克风。两台电脑需要接入同一个局域网。")
        a.addButton(withTitle: "Mac mini · 接收")
        a.addButton(withTitle: "MacBook · 发送")
        a.addButton(withTitle: "稍后设置")
        switch a.runModal() {
        case .alertFirstButtonReturn: receive()
        case .alertSecondButtonReturn: send()
        default: break
        }
    }

    @objc private func receive() {
        do {
            let pair = try Pairing()
            try Settings.save(.receiver, pair)
            activate(.receiver, pair)
            let a = alert("在 MacBook 上完成配对", "打开同一个应用，选择「MacBook · 发送」，粘贴配对码。请只在自己的两台 Mac 间传递此码。也可以稍后从菜单栏复制。")
            a.addButton(withTitle: "复制配对码")
            a.addButton(withTitle: "稍后")
            if a.runModal() == .alertFirstButtonReturn { copyCode() }
        } catch { show(error.localizedDescription) }
    }

    @objc private func copyCode() {
        guard let code = session?.pairing.code else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(code, forType: .string)
        let change = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now()+90) {
            if board.changeCount == change { board.clearContents() }
        }
    }

    @objc private func send() {
        let a = alert("连接 Mac mini", "粘贴接收端的配对码。配对后，对方可以按住快捷键开启这台 Mac 的内建麦克风。可随时从菜单栏暂停共享。")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 350, height: 26))
        field.placeholderString = "配对码"
        a.accessoryView = field
        a.window.initialFirstResponder = field
        a.addButton(withTitle: "配对并允许按需收音")
        a.addButton(withTitle: "取消")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do {
            let pair = try Pairing(code: field.stringValue)
            _ = try Device.find(input: true)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard granted else { self.show("请在「系统设置 → 隐私与安全性 → 麦克风」中允许 MacBook Mic，然后重新配对。"); return }
                    do {
                        try Settings.save(.sender, pair)
                        self.activate(.sender, pair)
                    } catch { self.show(error.localizedDescription) }
                }
            }
        } catch { show(error.localizedDescription) }
    }

    private func activate(_ role: Role, _ pair: Pairing) {
        session?.shutdown()
        key = nil
        paused = false
        let s = Session(role, pair)
        session = s
        s.changed = { [weak self] in self?.refresh() }
        if role == .receiver {
            let shortcut = HotKey()
            shortcut.update = { [weak self] pressed in
                guard let self, !self.paused, !self.sleeping else { return }
                if pressed { self.session?.press() } else { self.session?.release() }
            }
            key = shortcut
            shortcutOK = shortcut.register()
        }
        if !sleeping { s.run() }
        refresh()
    }

    private func refresh() {
        let active = session?.talking == true
        let symbol = active ? "mic.fill" : (session?.connected == true ? "mic" : "mic.slash")
        let title = paused ? "已暂停" : (session?.status ?? "等待设置")
        line.title = title
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.button?.contentTintColor = active ? .systemRed : nil
        item.button?.title = active ? (session?.role == .sender ? " 共享中" :
            (title == "正在接收语音" ? " 收音中" : " 连接中")) : ""
        item.button?.toolTip = "MacBook Mic · " + title
    }

    private func add(_ text: String, _ action: Selector? = nil) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: action, keyEquivalent: "")
        entry.target = self
        entry.isEnabled = action != nil
        menu.addItem(entry)
        return entry
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let session {
            _ = add(session.role == .receiver ? "MacBook Mic · 接收端" : "MacBook Mic · 发送端")
            line = add("")
            refresh()
            if session.role == .receiver {
                if !shortcutOK { _ = add("⌃⇧空格注册失败，请检查快捷键冲突") }
                if (try? Device.find(input: false)) == nil { _ = add("缺少 MacBook Mic 直通设备") }
                _ = add("使用说明…", #selector(help))
                _ = add("复制配对码", #selector(copyCode))
            }
            menu.addItem(.separator())
            _ = add(paused ? "恢复连接" : "暂停并断开", #selector(toggle))
            _ = add("解除配对…", #selector(unpair))
        } else {
            _ = add("Mac mini · 接收", #selector(receive))
            _ = add("MacBook · 发送…", #selector(send))
        }
        menu.addItem(.separator())
        _ = add("退出 MacBook Mic", #selector(quit))
    }
    @objc private func help() {
        show("在 Loopback 创建 MacBook Mic，保留 Pass-Thru。将听写的麦克风来源设为它。在 Codex 输入框启动听写，按住 ⌃⇧空格，等麦克风连接后说话。松开停麦，检查文字后发送。单次最长 60 秒。")
    }
    @objc private func toggle() {
        paused.toggle()
        if paused { session?.shutdown() } else if !sleeping { session?.run() }
        refresh()
    }
    @objc private func unpair() {
        let a = alert("解除这台 Mac 的配对？", "会断开当前连接并删除本机的配对码。重新设置接收端会生成新码。")
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "解除配对")
        guard a.runModal() == .alertSecondButtonReturn else { return }
        do {
            try Settings.remove()
            session?.shutdown()
            session = nil
            key = nil
            paused = false
            refresh()
        } catch { show(error.localizedDescription) }
    }
    @objc private func sleep() { sleeping = true; session?.shutdown() }
    @objc private func wake() { sleeping = false; if !paused { session?.run() } }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { session?.shutdown() }
}
