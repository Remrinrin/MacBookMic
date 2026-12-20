import Foundation
import Network

@main struct TestNetwork {
    static func main() throws {
        let pairing = try Pairing()
        let local = pairing.parameters()
        local.requiredInterfaceType = .loopback
        let listener = try NWListener(using: local)
        var server: Link?
        var client: Link?
        var rejected = false
        let block = Data(repeating: 27, count: Frames.maxPCM)
        func dial(_ params: NWParameters) {
            let peer = Link(NWConnection(host: "127.0.0.1", port: listener.port!, using: params))
            client = peer
            peer.onReady = {
                precondition(rejected, "wrong PSK accepted")
                client?.send(.pcm, block)
            }
            peer.onMessage = { tag,_ in
                precondition(tag == .stop)
                print("PASS TLS-PSK localhost: rejected different key, PCM and control both delivered")
                exit(0)
            }
            peer.onClose = {
                precondition(!rejected, "valid connection closed")
                rejected = true
                DispatchQueue.main.asyncAfter(deadline: .now()+0.3) { dial(pairing.parameters()) }
            }
            peer.start()
        }
        listener.newConnectionHandler = { socket in
            let incoming = Link(socket)
            server = incoming
            incoming.onMessage = { tag, payload in
                precondition(tag == .pcm && payload == block)
                server?.send(.stop)
            }
            incoming.start()
        }
        listener.stateUpdateHandler = { state in
            print("listener", state)
            if case .ready = state { dial(try! Pairing().parameters()) }
            if case .failed(let error) = state { print(error); exit(1) }
        }
        listener.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now()+8) { print("TLS test timed out"); exit(1) }
        dispatchMain()
    }
}
