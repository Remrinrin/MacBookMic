import Foundation
import AudioToolbox
import CoreAudio

private func check(_ code: OSStatus, _ operation: String) throws {
    guard code == noErr else { throw MicError("\(operation)失败 (\(code))") }
}

struct Device {
    static let target = "MacBook Mic"
    let name: String
    let uid: String
    let manufacturer: String
    let transport: UInt32
    let input: Bool
    let output: Bool
    var isMic: Bool { input && transport == kAudioDeviceTransportTypeBuiltIn }
    var isTarget: Bool {
        name == Self.target && output && input && transport == kAudioDeviceTransportTypeVirtual
            && manufacturer.localizedCaseInsensitiveContains("Rogue Amoeba")
    }

    static func all() throws -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), "读取设备")
        var ids = [AudioDeviceID](repeating: 0, count: Int(size)/MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty else { return [] }
        try check(AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids), "读取设备列表")
        return ids.compactMap { id in
            func string(_ key: AudioObjectPropertySelector) -> String {
                var a = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
                var value: Unmanaged<CFString>?
                var n = UInt32(MemoryLayout.size(ofValue: value))
                guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value) == noErr, let value else { return "" }
                return value.takeRetainedValue() as String
            }
            func hasStreams(_ scope: AudioObjectPropertyScope) -> Bool {
                var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: 0)
                var n: UInt32 = 0
                return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &n) == noErr && n > 0
            }
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            var type: UInt32 = 0, n: UInt32 = 4
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &type) == noErr else { return nil }
            let uid = string(kAudioDevicePropertyDeviceUID)
            guard !uid.isEmpty else { return nil }
            return Device(name: string(kAudioObjectPropertyName), uid: uid,
                          manufacturer: string(kAudioObjectPropertyManufacturer), transport: type,
                          input: hasStreams(kAudioObjectPropertyScopeInput), output: hasStreams(kAudioObjectPropertyScopeOutput))
        }
    }

    static func find(input: Bool) throws -> Device {
        let matches = try all().filter { input ? $0.isMic : $0.isTarget }
        guard matches.count == 1 else {
            throw MicError(input ? "未找到唯一的内建麦克风" : "请在 Loopback 新建 MacBook Mic 并开启 Pass-Thru")
        }
        return matches[0]
    }
}

// Keep at most 120 ms of queued audio. A short gap becomes silence, never a repeated sample.
final class PCMBuffer {
    private let lock = NSLock()
    private var bytes = Data()
    func push(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        bytes.append(data)
        if bytes.count > Frames.maxPCM * 6 { bytes.removeFirst(bytes.count - Frames.maxPCM * 6) }
    }
    func fill(_ destination: UnsafeMutableRawPointer, count: Int) {
        lock.lock(); defer { lock.unlock() }
        let n = min(count, bytes.count)
        if n > 0 {
            bytes.copyBytes(to: destination.assumingMemoryBound(to: UInt8.self), count: n)
            bytes.removeFirst(n)
        }
        if n < count { memset(destination.advanced(by: n), 0, count - n) }
    }
}

final class AudioPipe {
    private let callbackQueue = DispatchQueue(label: "MacLab.Mic.Audio", qos: .userInteractive)
    private var queue: AudioQueueRef?
    let buffer = PCMBuffer()
    var onPCM: (Data) -> Void = { _ in }
    var onError: () -> Void = {}

    func open(input: Bool) throws {
        let device = try Device.find(input: input)
        var format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        var ref: AudioQueueRef?
        if input {
            try check(AudioQueueNewInputWithDispatchQueue(&ref, &format, 0, callbackQueue) { [weak self] q,b,_,_,_ in
                let block = Data(bytes: b.pointee.mAudioData, count: Int(b.pointee.mAudioDataByteSize))
                let result = AudioQueueEnqueueBuffer(q, b, 0, nil)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.queue != nil else { return }
                    if result != noErr { self.onError() }
                    else if !block.isEmpty { self.onPCM(block) }
                }
            }, "创建录音队列")
        } else {
            try check(AudioQueueNewOutputWithDispatchQueue(&ref, &format, 0, callbackQueue) { [weak self] q,b in
                guard let self else { return }
                self.fill(b)
                if AudioQueueEnqueueBuffer(q, b, 0, nil) != noErr {
                    DispatchQueue.main.async { [weak self] in
                        if self?.queue != nil { self?.onError() }
                    }
                }
            }, "创建输出队列")
        }
        guard let q = ref else { throw MicError("无法创建音频队列") }
        queue = q
        do {
            var uid = device.uid as CFString
            let size = UInt32(MemoryLayout<CFString>.size)
            try check(withUnsafePointer(to: &uid) { AudioQueueSetProperty(q, kAudioQueueProperty_CurrentDevice, $0, size) },
                      "绑定 \(device.name)")
            for _ in 0..<(input ? 4 : 2) {
                var block: AudioQueueBufferRef?
                try check(AudioQueueAllocateBuffer(q, UInt32(Frames.maxPCM), &block), "分配音频缓冲")
                guard let block else { throw MicError("未分配音频缓冲") }
                if !input { fill(block) }
                try check(AudioQueueEnqueueBuffer(q, block, 0, nil), "初始化音频缓冲")
            }
            try check(AudioQueueStart(q, nil), "启动 \(device.name)")
        } catch { stop(); throw error }
    }

    private func fill(_ block: AudioQueueBufferRef) {
        buffer.fill(block.pointee.mAudioData, count: Frames.maxPCM)
        block.pointee.mAudioDataByteSize = UInt32(Frames.maxPCM)
    }

    func stop() {
        guard let q = queue else { return }
        queue = nil
        AudioQueueStop(q, true)
        AudioQueueDispose(q, true)
    }
    deinit { stop() }
}
