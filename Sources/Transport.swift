import Foundation
import Network
import Security
import CryptoKit

struct MicError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Pairing {
    static let service = "_maclabmic._tcp"
    let key: Data
    var code: String { key.base64EncodedString() }
    var name: String {
        "Mic-" + SHA256.hash(data: key).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    init(code: String) throws {
        guard let data = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == 32 else { throw MicError("请粘贴接收端复制的完整配对码") }
        key = data
    }

    init() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw MicError("无法创建配对码")
        }
        key = Data(bytes)
    }

    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        func dispatchData(_ data: Data) -> DispatchData {
            data.withUnsafeBytes { DispatchData(bytes: $0) }
        }
        // Only the public protocol label is sent as the PSK identity.
        let label = Data("MacLabMic-v1".utf8)
        sec_protocol_options_add_pre_shared_key(options, dispatchData(key) as __DispatchData,
                                                dispatchData(label) as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        // TLS_PSK_WITH_AES_128_GCM_SHA256
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }
}

// One tag and a big-endian UInt16 payload length. Only PCM has a payload.
enum Tag: UInt8 {
    case idle = 1, start, hold, stop, alive, unavailable, pcm
}

struct Frames {
    static let maxPCM = 1920 // 20 ms at 48 kHz, signed mono Int16
    private var data = Data()
    static func packet(_ tag: Tag, _ payload: Data = Data()) -> Data {
        Data([tag.rawValue, UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)]) + payload
    }

    mutating func append(_ chunk: Data) throws -> [(Tag, Data)] {
        data.append(chunk)
        var messages: [(Tag, Data)] = []
        while data.count >= 3 {
            let i = data.startIndex
            let length = Int(data[i+1]) * 256 + Int(data[i+2])
            guard let tag = Tag(rawValue: data[i]),
                  tag == .pcm ? (length > 0 && length <= Self.maxPCM && length % 2 == 0) : length == 0
            else { throw MicError("不兼容的音频数据") }
            if data.count < length + 3 { break }
            messages.append((tag, data.subdata(in: i+3 ..< i+3+length)))
            data.removeFirst(length + 3)
        }
        return messages
    }
}

// All connection state and protocol callbacks run on the main queue.
final class Link {
    let socket: NWConnection
    private var frames = Frames()
    private var pending = 0
    private var closed = false
    private(set) var ready = false
    private(set) var lastRead = ProcessInfo.processInfo.systemUptime
    var onReady: () -> Void = {}
    var onMessage: (Tag, Data) -> Void = { _,_ in }
    var onClose: () -> Void = {}

    init(_ socket: NWConnection) { self.socket = socket }

    func start() {
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.ready = true
                self.onReady()
                self.read()
            case .waiting, .failed, .cancelled: self.close()
            default: break
            }
        }
        socket.start(queue: .main)
    }

    func checkTimeout(_ now: TimeInterval) {
        if now - lastRead > 6 { close() }
    }

    func send(_ tag: Tag, _ data: Data = Data()) {
        guard ready else { return }
        if pending >= 12 { close(); return }
        pending += 1
        socket.send(content: Frames.packet(tag, data), completion: .contentProcessed { [weak self] error in
            self?.pending -= 1
            if error != nil { self?.close() }
        })
    }

    private func read() {
        socket.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, done, error in
            guard let self, !self.closed else { return }
            do {
                if let bytes {
                    for (tag, payload) in try self.frames.append(bytes) {
                        guard !self.closed else { return }
                        self.lastRead = ProcessInfo.processInfo.systemUptime
                        self.onMessage(tag, payload)
                    }
                }
                if done || error != nil { self.close() }
                else if !self.closed { self.read() }
            } catch { self.close() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        ready = false
        socket.cancel()
        onClose()
    }
}
