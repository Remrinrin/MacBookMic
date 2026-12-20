import Foundation

// One host, two real Bonjour/TLS endpoints. Inject generated PCM in place of a physical mic.
@main struct Integration {
    static func main() throws {
        let pair = try Pairing()
        let host = Session(.receiver, pair)
        let laptop = Session(.sender, pair)
        weak var mic: AudioPipe?
        var starts = 0
        laptop.openMicrophone = { pipe in mic = pipe; starts += 1 }
        func waitFor(_ label: String, _ condition: () -> Bool) {
            let end = Date().addingTimeInterval(10)
            while !condition() && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            guard condition() else { print("FAIL", label, host.status, laptop.status); exit(1) }
            print("PASS", label)
        }
        host.run()
        laptop.run()
        waitFor("Bonjour + TLS") { host.connected && laptop.connected }
        precondition(starts == 0 && mic == nil)
        host.press()
        waitFor("press starts capture") { mic != nil && laptop.talking }
        for _ in 0..<80 {
            mic?.onPCM(Data(repeating: 1, count: Frames.maxPCM))
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        waitFor("audio to Loopback + keepalive") { host.status == "正在接收语音" && starts == 1 }
        precondition(host.peak > 0 && host.age != nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        precondition(host.quality == "音频停顿")
        host.release()
        waitFor("release closes capture") { !laptop.talking && mic == nil }
        host.press()
        waitFor("second press") { starts == 2 && laptop.talking }
        host.shutdown()
        waitFor("disconnect stops mic") { !laptop.talking && mic == nil && !laptop.connected }
        host.run()
        waitFor("automatic reconnect, idle") { host.connected && laptop.connected && mic == nil }
        laptop.shutdown()
        host.shutdown()
    }
}
