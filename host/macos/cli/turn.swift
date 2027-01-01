// host/macos/cli/turn.swift: one turn of a conversation, as a file that the
// agent service and the harness's garden mcp share (docs/m6.md, "Concurrent
// project conversations").
//
// The service makes the file before it starts the harness, and the harness's
// garden mcp asks it before every tool (Turn.enter). It holds these lines:
//
//   thread 3        the conversation
//   messages 5      what it had when the turn began: those after are the turn's
//   author Claude   who the turn speaks as
//   provider 0      AGENT_PROVIDER_*: who the person had chosen
//   acted           a tool that changes something was begun
//   read 7          the agent read the conversation up to that message
//   ended 0         the harness ended, with this status
//   over            nothing more is taken from this turn
//
// A tool runs under a shared lock on the file. The service writes "over" and
// then waits for the exclusive lock. Once it has that, no request of the turn
// is on its way and none can follow, also from a process that outlived the
// harness, so a late answer cannot land in the next turn. No two turns have a
// file of the same name, so one that starts late finds none. The file is deleted
// when what became of the turn is settled in the conversation. One that is
// there without a harness is a turn that was interrupted.
import Foundation

final class Turn {
    let path: String
    let fd: Int32

    private init(path: String, fd: Int32) {
        self.path = path
        self.fd = fd
    }

    deinit { close(fd) }

    // base is the conversation's path in the service's directory.
    static func make(_ base: String, thread: UInt32, messages: UInt32, author: String, provider: UInt32) throws -> Turn {
        let path = base + "-" + UUID().uuidString.lowercased() + ".turn"
        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("cannot make \(path): \(String(cString: strerror(errno)))") }
        let t = Turn(path: path, fd: fd)
        try t.add("thread \(thread)\nmessages \(messages)\nauthor \(author)\nprovider \(provider)")
        return t
    }

    static func open(_ path: String) -> Turn? {
        let fd = Darwin.open(path, O_RDWR | O_APPEND | O_CLOEXEC)
        return fd < 0 ? nil : Turn(path: path, fd: fd)
    }

    var lines: [String] {
        var bytes = [UInt8](repeating: 0, count: 65536) // an hour's reads are less
        let got = pread(fd, &bytes, bytes.count, 0)
        return got <= 0 || got == bytes.count ? [] : String(decoding: bytes[0..<got], as: UTF8.self).split(separator: "\n").map(String.init)
    }

    func field(_ name: String) -> String? {
        lines.first { $0.hasPrefix(name + " ") }.map { String($0.dropFirst(name.count + 1)) }
    }

    // How many of the conversation's messages the agent has read.
    var read: UInt32 {
        lines.compactMap { $0.hasPrefix("read ") || $0.hasPrefix("messages ") ? UInt32($0.split(separator: " ")[1]) : nil }.max() ?? 0
    }

    var acted: Bool { lines.contains("acted") }
    // A file that cannot be read whole lets nothing through.
    var over: Bool { let l = lines; return l.isEmpty || l.contains("over") }

    func add(_ line: String) throws {
        let bytes = Array((line + "\n").utf8)
        guard write(fd, bytes, bytes.count) == bytes.count else { throw Failure("\(path): \(String(cString: strerror(errno)))") }
    }

    // ---- The harness's side ----

    // What a tool runs between. One that changes something says so first.
    func enter(changes: Bool) throws {
        while flock(fd, LOCK_SH) != 0 {
            guard errno == EINTR else { throw Failure("\(path): \(String(cString: strerror(errno)))") }
        }
        if over {
            leave()
            throw Failure("this turn is over: the person or Garden stopped it. Nothing was done, and nothing more is taken from it")
        }
        if changes && !acted {
            do { try add("acted") } catch {
                leave()
                throw error
            }
        }
    }

    func leave() { flock(fd, LOCK_UN) }

    // ---- The service's side ----

    func end() {
        if !over { do { try add("over") } catch { agentSay("\(error)") } }
    }

    // Whether the turn is over and no request of it is on its way.
    var drained: Bool {
        guard over, flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(fd, LOCK_UN)
        return true
    }

    func settle() { unlink(path) }
}

// The turn that this garden mcp serves, when the service started it.
var servedTurn: Turn? = nil

// A wait inside a tool, as for a test's end: the turn may end meanwhile.
func turnSleep(_ microseconds: UInt32) throws {
    servedTurn?.leave()
    usleep(microseconds)
    try servedTurn?.enter(changes: false)
}
