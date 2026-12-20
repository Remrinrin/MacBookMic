import Foundation
@main struct OutputTest {
    static func main() throws {
        let candidates = try Device.all().filter { $0.name == Device.target }
        for d in candidates { print(d.name, d.manufacturer, d.input, d.output, d.isTarget) }
        let pipe = AudioPipe()
        var failed = false
        pipe.onError = { failed = true }
        try pipe.open(input: false)
        for n in 0..<30 {
            let samples = (0..<960).map { Int16(1300 * sin(2 * Double.pi * 440 * Double(960*n + $0) / 48000)) }
            pipe.buffer.push(samples.withUnsafeBytes { Data($0) })
            RunLoop.current.run(until: Date().addingTimeInterval(0.020))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        pipe.stop()
        precondition(!failed)
        print("PASS output queue on dedicated virtual device")
    }
}
