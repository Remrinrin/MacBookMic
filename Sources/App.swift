import AppKit
import SwiftUI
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

    func register(_ shortcut: Shortcut) -> Bool {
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
        return RegisterEventHotKey(shortcut.code, shortcut.flags, id, target, 0, &ref) == noErr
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
    private(set) var session: Session?
    private var key: HotKey?
    private(set) var shortcutOK = false
    private(set) var paused = false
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
        #if PANEL_PREVIEW
        session = Session(.receiver, try! Pairing())
        shortcutOK = true
        openPanel()
        return
        #endif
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

    func welcome() {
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

    @objc func copyCode() {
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
        let a = alert("连接 Mac mini", "粘贴接收端的配对码。配对后，对方可用快捷键或控制面板开启这台 Mac 的内建麦克风，直到停止或达到本机时限。可随时从菜单栏暂停共享。")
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
        let limit = UserDefaults.standard.object(forKey: "limit") as? Int ?? 60
        s.limit = [60,300,1800,0].contains(limit) ? limit : 60
        installKey()
        if !sleeping { s.run() }
        refresh()
    }

    private var panel: NSWindow?
    private var monitor: Any?
    private var keys = ShortcutState()
    private(set) var shortcut = Shortcut.saved
    private(set) var mode = MicMode(rawValue: UserDefaults.standard.integer(forKey: "mode")) ?? .hold
    var recording: Bool { monitor != nil }
    var hint: String {
        switch mode {
        case .hold: return "按住快捷键说话，松开停麦。"
        case .toggle: return "按一次开麦，再按一次停麦。"
        case .continuous: return "从面板或菜单手动开始持续收音，快捷键仅用于停麦。"
        }
    }

    @objc func openPanel() {
        if panel == nil {
            let host = NSHostingController(rootView: ControlPanel(app: self))
            host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
            let window = NSWindow(contentViewController: host)
            window.title = "MacBook Mic · 控制面板"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setContentSize(host.view.fittingSize)
            NotificationCenter.default.addObserver(self, selector: #selector(cancelRecording),
                name: NSWindow.didResignKeyNotification, object: window)
            panel = window
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel()
        return false
    }

    func setMode(_ value: MicMode) {
        guard session?.talking != true else { return }
        mode = value
        keys = ShortcutState()
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
    }

    private func installKey() {
        key = nil
        keys = ShortcutState()
        shortcutOK = false
        guard session?.role == .receiver, !paused, !sleeping, !recording else { return }
        let hotkey = HotKey()
        hotkey.update = { [weak self] pressed in
            guard let self, let s = self.session, !self.recording, !self.paused, !self.sleeping else { return }
            if let start = self.keys.action(pressed: pressed, mode: self.mode, active: s.talking) {
                if start { s.press() } else { s.release() }
            }
        }
        shortcutOK = hotkey.register(shortcut)
        if shortcutOK { key = hotkey }
    }

    func replace(_ value: Shortcut) {
        let old = shortcut
        shortcut = value
        installKey()
        if shortcutOK {
            UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "shortcut")
        } else {
            shortcut = old
            installKey()
            show("无法注册该快捷键，已恢复原设置。请更换组合键。")
        }
    }

    @objc private func cancelRecording() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        installKey()
    }

    func record() {
        guard !recording, session?.talking == false else { return }
        key = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.cancelRecording(); return nil }
            guard !event.isARepeat, let binding = Shortcut(event) else { NSSound.beep(); return nil }
            self.cancelRecording()
            self.replace(binding)
            return nil
        }
        if monitor == nil { installKey() }
    }

    @objc func switchMic() {
        guard let s = session, !paused, !sleeping, !recording else { return }
        if s.talking { s.release() } else if mode != .hold { s.press() }
    }

    private func refresh() {
        let active = session?.talking == true
        let symbol = active ? "mic.fill" : (session?.connected == true ? "mic" : "mic.slash")
        let title = paused ? "已暂停" : (session?.status ?? "等待设置")
        line.title = title
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.button?.contentTintColor = active ? .systemRed : nil
        item.button?.title = active ? (session?.role == .sender ? " 共享中" :
            (title == "正在接收语音" ? " 收音中" : " 连接中")) : (paused ? " 暂停" : session?.connected == true ? "" : " 离线")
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
        _ = add("控制面板…", #selector(openPanel))
        menu.addItem(.separator())
        if let session {
            _ = add(session.role == .receiver ? "MacBook Mic · 接收端" : "MacBook Mic · 发送端")
            line = add("")
            _ = add("已保存配对码 · " + (paused ? "暂停" : session.quality))
            refresh()
            if session.role == .receiver {
                _ = add(mode.title + " · " + shortcut.label)
                if !shortcutOK && !paused { _ = add("快捷键不可用，请在面板重新录制") }
                if session.connected && (mode != .hold || session.talking) {
                    _ = add(session.talking ? "停止收音" : "开始收音", #selector(switchMic))
                }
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
        show("在 Loopback 创建 MacBook Mic，保留 Pass-Thru。将听写的麦克风来源设为它。在 Codex 输入框启动听写，等麦克风连接后说话。\n\(mode.title) · \(shortcut.label)\n\(hint)")
    }
    @objc func toggle() {
        cancelRecording()
        paused.toggle()
        installKey()
        if paused { session?.shutdown() } else if !sleeping { session?.run() }
        refresh()
    }
    @objc func unpair() {
        let a = alert("解除这台 Mac 的配对？", "会断开当前连接并删除本机的配对码。重新设置接收端会生成新码。")
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "解除配对")
        guard a.runModal() == .alertSecondButtonReturn else { return }
        do {
            cancelRecording()
            try Settings.remove()
            session?.shutdown()
            session = nil
            key = nil
            paused = false
            refresh()
        } catch { show(error.localizedDescription) }
    }
    @objc private func sleep() { sleeping = true; cancelRecording(); installKey(); session?.shutdown() }
    @objc private func wake() { sleeping = false; installKey(); if !paused { session?.run() } }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { session?.shutdown() }
}
