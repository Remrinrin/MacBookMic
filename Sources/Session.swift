import Foundation
import Network
import AVFoundation

enum Role: String { case receiver, sender }

enum MicMode: Int, CaseIterable {
    case hold, toggle, continuous
    var title: String { ["按住说话", "单击切换", "持续开启"][rawValue] }
}
struct ShortcutState {
    var down = false
    mutating func action(pressed: Bool, mode: MicMode, active: Bool) -> Bool? {
        guard pressed != down else { return nil }
        down = pressed
        if mode == .hold { return pressed }
        guard pressed, mode != .continuous || active else { return nil }
        return !active
    }
}

// Only a new start can reopen a timed-out mic.
struct Lease {
    private(set) var started: TimeInterval?
    var limit: Int = 60
    private var lastHold: TimeInterval = 0
    var active: Bool { started != nil }
    mutating func begin(_ now: TimeInterval) {
        guard !active else { return }
        started = now
        lastHold = now
    }
    mutating func renew(_ now: TimeInterval) {
        if valid(now) { lastHold = now }
    }
    func valid(_ now: TimeInterval) -> Bool {
        guard let started else { return false }
        return (limit == 0 || now - started < Double(limit)) && now - lastHold < 1.2
    }
    mutating func end() { started = nil }
}

final class Session {
    let role: Role
    let pairing: Pairing
    var changed: () -> Void = {}
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var link: Link?
    private var timer: DispatchSourceTimer?
    private var audio: AudioPipe?
    private var lease = Lease()
    var limit = 60
    private(set) var peak = 0.0
    private var previousFrame: TimeInterval?
    private var delayedAt: TimeInterval?
    var elapsed: Int { Int(now - (lease.started ?? now)) }
    var age: Double? { connected ? link.map { max(0, now - $0.lastRead) } : nil }
    var quality: String {
        guard let age else { return "未连接" }
        if age > 2.5 { return "响应延迟" }
        if talking && role == .receiver {
            guard previousFrame != nil else { return "等待音频" }
            if now - lastPCM > 0.15 { return "音频停顿" }
            if let delayedAt, now - delayedAt < 3 { return "音频波动" }
            return "音频连续"
        }
        return "心跳正常"
    }
    private func meter(_ data: Data) {
        let value = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) }
        }
        peak = max(peak * 0.88, Double(value) / 32768)
    }
    private var retryAfter: TimeInterval = 0
    private var lastIdle: TimeInterval = 0
    private var lastPCM: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var status = "准备连接" { didSet { changed() } }
    var connected: Bool { link?.ready == true }
    var talking: Bool { lease.active }
    var openMicrophone: (AudioPipe) throws -> Void = { pipe in
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw MicError("请在系统设置允许麦克风访问")
        }
        try pipe.open(input: true)
    }

    init(_ role: Role, _ pairing: Pairing) {
        self.role = role
        self.pairing = pairing
    }

    func run() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: .milliseconds(250))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    func shutdown() {
        timer?.cancel()
        timer = nil
        link?.close()
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
        finish()
    }

    private func tick() {
        let time = now
        link?.checkTimeout(time)
        if link == nil, time >= retryAfter {
            retryAfter = time + 2
            if role == .receiver { listen() } else { discover() }
        }
        guard let link, link.ready else { return }
        if talking {
            guard lease.valid(time) else {
                finish()
                link.send(role == .sender ? .unavailable : .stop)
                status = "收音超时，已停止"
                return
            }
            if role == .receiver {
                lease.renew(time)
                link.send(.hold)
                if lastPCM > 0 && time - lastPCM > 1.5 {
                    release()
                    status = "音频中断，请重新按键"
                }
            }
        }
        if time - lastIdle >= 1 {
            lastIdle = time
            if role == .sender { link.send(.alive) }
            else if !talking { link.send(.idle) }
        }
    }

    private func listen() {
        guard listener == nil else { return }
        do {
            let host = try NWListener(using: pairing.parameters())
            listener = host
            host.service = NWListener.Service(name: pairing.name, type: Pairing.service, domain: "local.")
            host.stateUpdateHandler = { [weak self, weak host] state in
                guard let self, let host, self.listener === host else { return }
                switch state {
                case .ready: self.status = "等待 MacBook 连接"
                case .waiting: self.status = "等待本地网络权限或网络恢复"
                case .failed(let error):
                    self.status = "监听失败 · \(error)"
                    self.listener = nil
                    host.cancel()
                default: break
                }
            }
            host.newConnectionHandler = { [weak self, weak host] socket in
                guard let self, let host, self.listener === host, self.link == nil else {
                    socket.cancel(); return
                }
                self.attach(socket)
            }
            host.start(queue: .main)
        } catch { status = error.localizedDescription }
    }

    private func discover() {
        if browser == nil {
            let search = NWBrowser(for: .bonjour(type: Pairing.service, domain: "local."), using: .tcp)
            browser = search
            search.stateUpdateHandler = { [weak self, weak search] state in
                guard let self, let search, self.browser === search else { return }
                switch state {
                case .ready: if self.link == nil { self.status = "寻找已配对的 Mac mini" }
                case .waiting: self.status = "等待本地网络权限或网络恢复"
                case .failed(let error):
                    self.status = "发现失败 · \(error)"
                    self.browser = nil
                    search.cancel()
                default: break
                }
            }
            search.start(queue: .main)
            return
        }
        guard let result = browser?.browseResults.first(where: {
            if case let .service(name, _, _, _) = $0.endpoint { return name == pairing.name }
            return false
        }) else { return }
        attach(NWConnection(to: result.endpoint, using: pairing.parameters()))
    }

    private func attach(_ socket: NWConnection) {
        let peer = Link(socket)
        link = peer
        peer.onReady = { [weak self] in
            guard let self else { return }
            self.status = self.idleText
            self.link?.send(self.role == .receiver ? .idle : .alive)
        }
        peer.onClose = { [weak self] in
            guard let self else { return }
            self.finish()
            self.link = nil
            self.status = "连接断开，等待重连"
            self.retryAfter = self.now + 1
        }
        peer.onMessage = { [weak self] tag, data in self?.message(tag, data) }
        peer.start()
    }

    private var idleText: String {
        role == .receiver ? "已连接 · 待机" : "已连接 · 麦克风关闭"
    }

    func press() {
        guard role == .receiver, !talking else { return }
        guard connected else { status = "尚未连接 MacBook"; return }
        do {
            finish()
            let pipe = AudioPipe()
            pipe.onError = { [weak self] in self?.audioFailed() }
            try pipe.open(input: false)
            audio = pipe
            lastPCM = now
            lease.limit = limit
            lease.begin(now)
            status = "等待麦克风启动"
            link?.send(.start)
        } catch { status = error.localizedDescription }
    }

    func release() {
        guard role == .receiver, talking else { return }
        lease.end()
        link?.send(.stop)
        status = idleText
        // Drain only already-received sound, without accepting new frames.
        DispatchQueue.main.asyncAfter(deadline: .now()+0.17) { [weak self, weak pipe = audio] in
            guard let self, self.audio === pipe, !self.talking else { return }
            self.finish()
        }
    }

    private func finish() {
        lease.end()
        audio?.stop()
        audio = nil
        lastPCM = 0
        previousFrame = nil
        delayedAt = nil
        peak = 0
    }

    private func audioFailed() {
        finish()
        link?.send(role == .receiver ? .stop : .unavailable)
        status = "音频设备异常，已停止"
    }

    private func message(_ tag: Tag, _ data: Data) {
        switch (role, tag) {
        case (.receiver, .alive): break
        case (.receiver, .unavailable):
            finish()
            status = "发送端已停止，请检查时限或麦克风权限"
        case (.receiver, .pcm):
            guard talking else { return }
            let time = now
            if let previousFrame, time - previousFrame > 0.1 { delayedAt = time }
            previousFrame = time
            lastPCM = time
            meter(data)
            audio?.buffer.push(data)
            if status != "正在接收语音" { status = "正在接收语音" }
        case (.sender, .start):
            guard !talking else { return }
            do {
                let pipe = AudioPipe()
                pipe.onError = { [weak self] in self?.audioFailed() }
                pipe.onPCM = { [weak self] data in
                    guard let self, self.lease.valid(self.now) else { return }
                    self.meter(data)
                    self.link?.send(.pcm, data)
                }
                lease.limit = limit
                lease.begin(now)
                try openMicrophone(pipe)
                audio = pipe
                status = "正在共享内建麦克风"
            } catch {
                finish()
                link?.send(.unavailable)
                status = error.localizedDescription
            }
        case (.sender, .hold): lease.renew(now)
        case (.sender, .stop), (.sender, .idle):
            if talking { finish(); status = idleText }
        default: link?.close()
        }
    }
}
