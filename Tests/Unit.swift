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
