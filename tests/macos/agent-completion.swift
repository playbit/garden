// Drive the real router with two clients and two guest streams. No VM.
import Foundation

func fail(_ message: String) -> Never { fatalError(message) }

// The runner defines this in main.swift. Only the resync PING writes here.
enum PortBridge {
    static func writeAll(_ fd: Int32, _ bytes: [UInt8], _ count: Int) -> Bool {
        bytes.withUnsafeBytes { write(fd, $0.baseAddress, count) == count }
    }
}

@main
enum CompletionTest {
    static func main() {
        let path = "/tmp/garden-\(UUID().uuidString).sock"
        let port = AgentPort(path: path)
        defer { unlink(path) }
        port.guestPort(open: true)
        let old = port.stream
        let sockets = AgentStream()
        let a = AgentClient(fd: sockets.host.fileDescriptor, number: 1)
        let b = AgentClient(fd: sockets.guest.fileDescriptor, number: 2)
        let target: [UInt8] = [4, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 1, 0, 0, 0]
        let started: [UInt8] = [126, 0, 0, 0, 16, 0, 0, 0] + target
        var done = [UInt8](repeating: 0, count: 24)
        done[0] = 107
        done[4] = 16
        done[8] = 11
        done[16] = 4
        let result: [UInt8] = [129, 0, 0, 0, 32, 0, 0, 0] + target + [UInt8](repeating: 0, count: 16)
        port.lock.lock()
        port.clients = [a, b]
        port.turn = AgentTurn(client: a, type: 11, deadline: UInt64.max, extends: 0, watched: true)
        port.lock.unlock()
        port.route(126, started, old)
        port.route(107, done, old)
        port.lock.lock()
        precondition(port.turn == nil && a.watching == target)
        port.turn = AgentTurn(client: b, type: 7, deadline: UInt64.max, extends: 0)
        port.lock.unlock()
        var stale = result
        stale[20] = 0 // same slot and low 32 bits
        port.route(129, stale, old)
        port.route(129, result, old)
        port.route(129, result, old)
        port.lock.lock()
        precondition(a.out == started + done + result && a.watching == nil)
        precondition(b.out.isEmpty && port.turn?.client === b)
        port.turn = nil
        a.watching = target
        port.lock.unlock()
        port.guestPort(open: false)
        port.lock.lock()
        precondition(a.watching == nil && a.gone)
        b.watching = target // new guest, same numbers
        port.lock.unlock()
        port.route(129, result, old)
        port.route(129, result, port.stream)
        port.lock.lock()
        precondition(b.out == result && b.watching == nil)
        port.lock.unlock()
        print("completion: exact target, one delivery, independent turn and guest replacement passed")
    }
}
