import SwiftUI
import Carbon.HIToolbox
import ServiceManagement

struct Shortcut: Codable {
    var code = UInt32(kVK_Space)
    var flags = UInt32(controlKey | shiftKey)
    var label = "⌃⇧空格"

    init() {}
    init?(_ event: NSEvent) {
        let mods = event.modifierFlags
        guard !mods.intersection([.command, .control, .option]).isEmpty else { return nil }
        code = UInt32(event.keyCode)
        flags = 0
        label = ""
        for (flag, mask, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                     (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] {
            if mods.contains(flag) { flags |= UInt32(mask); label += symbol }
        }
        let names: [UInt16:String] = [49:"空格",36:"回车",123:"←",124:"→",125:"↓",126:"↑"]
        guard let name = names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased(),
              !name.isEmpty, name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        label += name
    }
    static var saved: Shortcut {
        guard let data = UserDefaults.standard.data(forKey: "shortcut"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Shortcut() }
        return value
    }
}

struct ControlPanel: View {
    unowned let app: MicApp
    private final class PanelState {
        var login = SMAppService.mainApp.status
        var notice = ""
        var device = ""
        var copied = false
    }
    private let info = PanelState()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            VStack(alignment: .leading, spacing: 16) {
                if let s = app.session {
                    header(s)
                    diagnostics(s)
                    settings(s)
                    actions(s)
                } else {
                    Text("尚未配对").font(.title2)
                    Button("设置这台 Mac…") { app.welcome() }
                }
                if !info.notice.isEmpty { Text(info.notice).font(.caption).foregroundColor(.orange) }
            }
            .padding(22).frame(width: 476)
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in checkDevice() }
        .onAppear { checkDevice() }
    }

    private func checkDevice() {
        info.login = SMAppService.mainApp.status
        guard let s = app.session else { return }
        do { info.device = try Device.find(input: s.role == .sender).name }
        catch { info.device = error.localizedDescription }
    }

    private func header(_ s: Session) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.role == .receiver ? "接收端" : "发送端").font(.title3.bold())
                Text(app.paused ? "已暂停共享" : s.status).foregroundStyle(.secondary)
            }
            Spacer()
            Label(app.paused ? "暂停" : s.connected ? "在线" : "离线", systemImage: "circle.fill")
                .font(.caption.bold()).foregroundColor(s.connected ? .green : .secondary)
        }
    }

    private func diagnostics(_ s: Session) -> some View {
        GroupBox {
            VStack(spacing: 10) {
                HStack {
                    Label("已保存配对码", systemImage: "key.fill")
                    Spacer()
                    if s.role == .receiver {
                        Button(info.copied ? "已复制" : "复制配对码") {
                            app.copyCode()
                            info.copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now()+2) { info.copied = false }
                        }
                    }
                }
                Divider()
                LabeledContent("连接质量", value: s.quality)
                LabeledContent("距上次收到数据", value: s.age.map { String(format:"%.1f 秒", $0) } ?? "—")
                    .help("包括心跳和音频数据，不代表往返延迟")
                LabeledContent(s.role == .receiver ? "Loopback 输出" : "麦克风", value: info.device)
                Divider()
                HStack {
                    Image(systemName: s.talking ? "mic.fill" : "mic.slash")
                        .foregroundStyle(s.talking ? Color.red : Color.secondary)
                    ProgressView(value: s.talking ? sqrt(s.peak) : 0).tint(.green)
                        .accessibilityLabel("音频电平")
                    Text(s.talking ? String(format:"%02d:%02d",s.elapsed/60,s.elapsed%60) : "待机")
                        .monospacedDigit()
                }
            }.padding(8)
        }
    }

    private func settings(_ s: Session) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if s.role == .receiver {
                Picker("收音方式", selection: Binding(get: { app.mode }, set: { app.setMode($0) })) {
                    ForEach(MicMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).disabled(s.talking || app.recording)
                HStack {
                    Text("快捷键")
                    Spacer()
                    Button(app.recording ? "按 ⌘ / ⌃ / ⌥ + 键 · Esc 取消" : app.shortcut.label) { app.record() }
                        .disabled(s.talking || app.recording || app.paused)
                    Button("恢复默认") { app.replace(Shortcut()) }.disabled(s.talking || app.recording || app.paused)
                }
                if !app.shortcutOK && !app.recording && !app.paused {
                    Text("快捷键被占用，请重新录制").foregroundColor(.orange)
                }
                Text(app.hint).font(.caption).foregroundStyle(.secondary)
            }
            Picker("本机自动停麦", selection: Binding(get: { s.limit }, set: {
                s.limit = $0
                UserDefaults.standard.set($0, forKey: "limit")
            })) {
                ForEach([60,300,1800,0], id: \.self) { n in
                    Text(n == 0 ? "不限时" : "\(n/60) 分钟").tag(n)
                }
            }.disabled(s.talking)
            Text("两端按较短时限停麦。旧版固定 1 分钟。断线后不会自动开麦。")
                .foregroundStyle(.secondary).font(.caption)
            Toggle("登录时启动", isOn: Binding(get: { info.login == .enabled || info.login == .requiresApproval }, set: { value in
                do {
                    if value { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    info.notice = ""
                } catch { info.notice = "登录项设置失败，请将应用移至「应用程序」后重试。\(error.localizedDescription)" }
                info.login = SMAppService.mainApp.status
            }))
            if info.login == .requiresApproval {
                Button("在系统设置中允许登录项…") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }

    private func actions(_ s: Session) -> some View {
        HStack {
            Button(app.paused ? "恢复连接" : "暂停并断开") { app.toggle() }
            Button("解除配对…") { app.unpair() }
            Spacer()
            if s.role == .receiver && (app.mode != .hold || s.talking) {
                Button(s.talking ? "停止收音" : "开始收音") { app.switchMic() }
                    .buttonStyle(.borderedProminent).tint(s.talking ? .red : .blue)
                    .disabled(!s.connected || app.recording)
            }
        }.disabled(app.recording)
    }
}
