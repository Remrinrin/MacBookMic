import Foundation
import CoreAudio

@main struct UnitTest {
    static func main() throws {
        let p = try Pairing()
        let restored = try Pairing(code: p.code)
        precondition(restored.key == p.key && restored.name == p.name)
        precondition((try? Pairing(code: "wrong")) == nil)
        var lease = Lease()
        lease.renew(0)
        precondition(!lease.active)
        lease.begin(10)
        lease.renew(11)
        precondition(lease.valid(12) && !lease.valid(12.21))
        lease.renew(12.3)
        precondition(!lease.valid(12.3))
        lease.end()
        lease.begin(20)
        for tick in 1...239 { lease.renew(20+Double(tick)/4) }
        precondition(lease.valid(79.9) && !lease.valid(80))
        lease.end()
        precondition(!lease.valid(80))
        for limit in [300, 1800, 0] {
            var timed = Lease()
            timed.limit = limit
            timed.begin(0)
            let end = limit == 0 ? 3600 : limit
            for second in 1..<end { timed.renew(Double(second)) }
            precondition(timed.valid(Double(end)-0.1))
            precondition(timed.valid(Double(end)) == (limit == 0))
            precondition(!timed.valid(Double(end)+2))
        }
        var keys = ShortcutState()
        for mode in MicMode.allCases {
            let first = keys.action(pressed: true, mode: mode, active: false)
            precondition(first == (mode == .continuous ? nil : true))
            precondition(keys.action(pressed: true, mode: mode, active: true) == nil)
            let up = keys.action(pressed: false, mode: mode, active: true)
            precondition(up == (mode == .hold ? false : nil))
            if mode != .hold {
                precondition(keys.action(pressed: true, mode: mode, active: true) == false)
                precondition(keys.action(pressed: false, mode: mode, active: false) == nil)
            }
        }
        print("PASS hold, toggle, continuous, repeats, 5/30 minute and unlimited watchdogs")
        let sample = Data(repeating: 0xA3, count: Frames.maxPCM)
        let stream = Frames.packet(.start) + Frames.packet(.pcm, sample) + Frames.packet(.stop)
        for step in [1, 2, 17, 100, 1923, 8192] {
            var f = Frames()
            var messages: [(Tag, Data)] = []
            for i in stride(from: 0, to: stream.count, by: step) {
                messages += try f.append(stream.subdata(in: i..<min(stream.count, i+step)))
            }
            precondition(messages.map { $0.0 } == [.start, .pcm, .stop] && messages[1].1 == sample)
        }
        for bad in [[255,0,0], [Tag.pcm.rawValue, 0, 1], [Tag.pcm.rawValue, 8, 0], [Tag.hold.rawValue,0,2]] {
            var f = Frames()
            precondition((try? f.append(Data(bad))) == nil)
        }
        let buffer = PCMBuffer()
        for i in 0...6 { buffer.push(Data(repeating: UInt8(i), count: Frames.maxPCM)) }
        var bytes = [UInt8](repeating: 10, count: Frames.maxPCM*6+1)
        buffer.fill(&bytes, count: bytes.count)
        precondition(bytes.first == 1 && bytes.last == 0 && bytes[bytes.count-2] == 6)
        for (name,kind,output) in [("Loopback Audio",kAudioDeviceTransportTypeVirtual,true),
                                    ("MacBook Mic",kAudioDeviceTransportTypeUSB,true),
                                    ("MacBook Mic",kAudioDeviceTransportTypeVirtual,false)] {
            let d = Device(name:name,uid:"abc",manufacturer:"Rogue Amoeba",transport:kind,input:true,output:output)
            precondition(!d.isTarget)
        }
        print("PASS pairing, framing, malformed packets, timeout, PCM jitter buffer, route isolation")
    }
}
