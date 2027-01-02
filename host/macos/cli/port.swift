// host/macos/cli/port.swift: the agent port's records (cell/agent.h, mirrored
// here as vzrun mirrors virtio), the connection to an instance's socket, and
// everything garden does over it as data: boot, ping, halt, input, the
// binary cache (push, start, pin, unpin, binaries, collect) and load, stop,
// the boot space (stage, roots, try, activate, good), cells, caps, spaces,
// tree, an operation on the source graph, the console's tail and the
// instances.
// main.swift prints the results and mcp.swift puts them in JSON. Nothing
// here writes to stdout but say(), which is MCP's channel while garden
// serves it.
// What cannot be done is thrown as a Failure: the subcommand prints it and
// exits 1, the server answers the tool call with it.
import Foundation

let AGENT_PING: UInt32 = 1, AGENT_INPUT: UInt32 = 2, AGENT_STOP: UInt32 = 4, AGENT_HALT: UInt32 = 8
let AGENT_CELLS: UInt32 = 5, AGENT_CAPS: UInt32 = 6, AGENT_TREE: UInt32 = 7, AGENT_SPACES: UInt32 = 9
let AGENT_RETIRE: UInt32 = 32
let AGENT_PUSH: UInt32 = 10, AGENT_START: UInt32 = 11, AGENT_PIN: UInt32 = 12, AGENT_UNPIN: UInt32 = 13
let AGENT_BINARIES: UInt32 = 14, AGENT_COLLECT: UInt32 = 15
let AGENT_STAGE_SOURCE: UInt32 = 35, AGENT_CHOOSE: UInt32 = 37
let AGENT_STAGE: UInt32 = 16, AGENT_ACTIVATE: UInt32 = 17, AGENT_GOOD: UInt32 = 18, AGENT_ROOTS: UInt32 = 19
let AGENT_PONG: UInt32 = 101, AGENT_CELL: UInt32 = 102, AGENT_CAP: UInt32 = 103, AGENT_TREE_HEADER: UInt32 = 104
let AGENT_STARTED: UInt32 = 126, AGENT_INSTALLATION: UInt32 = 128
let AGENT_NODE: UInt32 = 105, AGENT_COMPLETED: UInt32 = 129, AGENT_DONE: UInt32 = 107, AGENT_ERROR: UInt32 = 108
let AGENT_SPACE: UInt32 = 109, AGENT_BINARY: UInt32 = 110, AGENT_PINNED: UInt32 = 111, AGENT_ROOT: UInt32 = 112

let AGENT_PAUSE: UInt32 = 30, AGENT_RESUME: UInt32 = 31
let AGENT_E_SIZE: UInt32 = 2, AGENT_E_LATE: UInt32 = 5
let AGENT_E_CLOSED: UInt32 = 6
let AGENT_RECORD_MAX = 0x100000

// vzrun's bridge (host/macos/agentport.swift): the connections it holds at
// once, and a margin every wait for an answer here has beside its own: for
// what vzrun tells nobody, a resync after a turn given up, five seconds,
// and the part of a wait for a turn before its first WAITING.
let clientsMax = 32
let othersMs = 12_000

// WAITING from vzrun carries the milliseconds this request has waited
// behind Home or another client since the last report, as a u32.
// A wait for an answer is counted on the port's
// clock, portNow, which stands still while the request waits its turn, so
// that a request that only waits is not taken for one with no answer.
let AGENT_WAITING: UInt32 = 200
var portWaitedNs: UInt64 = 0
func portNow() -> UInt64 { DispatchTime.now().uptimeNanoseconds - portWaitedNs }
let BOOT_PATH_MAX = 232 // SYS_BOOT_PATH_MAX: a name with its NUL
let INSPECT_NAME_MAX = 192 // struct sys_inspect_cell's name with its NUL: what the inspector shows of a name
let BOOT_LINE_MAX = 1024 // SYS_BOOT_LINE_MAX: a root's line with its NUL
let BINARY_MAX = 16 * 1_048_576 - 32 // BUILD_BINARY_MAX (cell/build.h): what a build's result may carry
let CACHE_BINARY_MAX = 511 * 2_097_152 - 524_288 // INIT_BINARY_MAX (cell/init.h), startup RAM less SYS_POOL_MIN
let AGENT_PUSH_MORE: Int64 = 2 // cell/agent.h: a PUSH's piece was taken and is not the binary's last
let PIN_NAME_MAX = 240 // INIT_PIN_NAME_MAX
let INIT_E_NOGBOOT: Int64 = -41, INIT_E_UNTAGGED: Int64 = -43, INIT_E_BUILDS: Int64 = -44
let INIT_E_NOBINARY: Int64 = -32, INIT_E_TOOBIG: Int64 = -33, INIT_E_ROLE: Int64 = -34
let INIT_E_INCOMPLETE: Int64 = -45
let INIT_E_ASSETS: Int64 = -35
let SYS_E_FULL: Int64 = -5, KV_E_CORRUPT: Int64 = -71
let SYS_E_INVALID: Int64 = -1, SYS_E_BUSY: Int64 = -7
let CELL_CLIENT: UInt32 = 1
let CELL_DISCARD: UInt32 = 4 // SYS_CELL_DISCARD: a development start (docs/lang.md 3)
let INPUT_MOVE: UInt32 = 1, INPUT_BUTTON: UInt32 = 2, INPUT_WHEEL: UInt32 = 3, INPUT_KEY: UInt32 = 4
let EXIT_STOPPED: Int64 = -1, EXIT_FAULTED: Int64 = -2

struct Failure: Error {
    let message: String
    let lost: Bool // the connection to the instance is gone
    let writeFailed: Bool // input is still at the preceding record boundary
    let agentError: [UInt8]
    let busy: Bool // init is at work for a cell and took nothing of the request
    init(_ message: String, lost: Bool = false, writeFailed: Bool = false, agentError: [UInt8] = [], busy: Bool = false) {
        self.message = message
        self.lost = lost || writeFailed
        self.writeFailed = writeFailed
        self.agentError = agentError
        self.busy = busy
    }

    func refused(_ type: UInt32, size: UInt32, reason: UInt32) -> Bool {
        agentError == le32(type) + le32(size) + le32(reason) + le32(0)
    }
}

func say(_ message: String) {
    FileHandle.standardOutput.write((message + "\n").data(using: .utf8)!)
}

// The app bundle this binary is in, as Garden.app/Contents/MacOS/garden,
// whose application is vzrun, as GardenVM, and the repository that built the bundle, as
// <repo>/_build/Garden.app; _build/garden is a link to this binary.
// From the program's own file as the kernel was asked for it, not argv[0]:
// called by its bare name, through PATH, argv[0] is that word, which is no
// path from where the person stands.
let bundle: String = {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var path = [CChar](repeating: 0, count: Int(size) + 1)
    let asked = _NSGetExecutablePath(&path, &size) == 0 ? String(cString: path) : CommandLine.arguments[0]
    let binary = URL(fileURLWithPath: asked).resolvingSymlinksInPath()
    return binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
}()
let repo = URL(fileURLWithPath: bundle).deletingLastPathComponent().deletingLastPathComponent().path

// A Garden.app that host/macos/package.sh made runs by itself (docs/vzrun.md
// 9): it holds a disk, and there is no repository. Its one instance,
// garden, is the one a double click starts, and its files are in the
// profile, where vzrun puts them (host/macos/standalone.swift): the directory
// GARDEN_PROFILE names, which garden boot passes on, else the one the signed
// bundle names (host/macos/sign.sh), or ~/.garden.
let standalone = FileManager.default.fileExists(atPath: bundle + "/Contents/Resources/disk.tar.xz")
let profile: String? = {
    guard let named = ProcessInfo.processInfo.environment["GARDEN_PROFILE"], !named.isEmpty else { return nil }
    return URL(fileURLWithPath: named).standardizedFileURL.path
}()

// The profile of this Garden.app when nothing names another. bundle and not
// Bundle.main, which is not the app when garden was started through a link.
let ownProfile: String = {
    let info = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist")
    return URL(fileURLWithPath: info?["GardenProfile"] as? String ?? ".garden",
               relativeTo: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)).standardizedFileURL.path
}()

// Where the instances' files are: the repository's _build, or the profile.
let home = standalone ? URL(fileURLWithPath: profile ?? ownProfile).resolvingSymlinksInPath().path : repo + "/_build"

// A path as the share sees it, relative to the repository: an absolute path
// inside the repository loses the prefix, one outside is refused, since the
// repository is the share and a cell's name is its binary's path on it. By
// itself there is no share, and the profile stands in for the repository: a
// file in it is named by its path there, so that a binary garden_build
// wrote, <profile>/_build/apps/<name>.g.bin, is loaded under the name a
// repository's is, and a persistent root or a heap made under one is found
// under the other. A file elsewhere is named by its path whole, without its
// first slash. Either way one file is one name wherever garden was run.
func repoPath(_ path: String) throws -> String {
    if standalone {
        let whole = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = whole.resolvingSymlinksInPath().path
        let inside = URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/"
        return resolved.hasPrefix(inside) ? String(resolved.dropFirst(inside.count)) : String(whole.path.dropFirst())
    }
    if !path.hasPrefix("/") { return path }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    if resolved.hasPrefix(repo + "/") { return String(resolved.dropFirst(repo.count + 1)) }
    throw Failure("\(path): not in the repository \(repo), which is the share")
}

// An instance is a vzrun process: its console in _build/<name>.console, its
// socket at _build/<name>.sock, its pid in _build/<name>.pid; by itself
// the same files of the one instance in the profile.
// <host>/<name> is the instance <name> of another machine (remote.swift),
// which has none of these files here.
struct Instance {
    let name: String // as it was given, its host included
    let host: String? // nil for this machine
    let there: String // its name on its machine
    init(_ name: String) throws {
        let parts = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        there = parts.last!
        host = parts.count == 2 ? try remoteHost(parts[0]) : nil
        if there.isEmpty || there.contains("/") || there.hasPrefix(".") {
            throw Failure("an instance's name is a word, or <host>/<word>, not a path: \"\(name)\"")
        }
        if host != nil {
            self.name = name
            return
        }
        if standalone && name != "garden" {
            throw Failure("this Garden.app runs by itself, as the one instance garden: not \"\(name)\"")
        }
        self.name = name
    }
    // What an instance has on its own machine alone. A command that needs one
    // refuses a remote instance before it comes here.
    private var file: String {
        precondition(host == nil, "\(name) has no files on this machine")
        return "\(home)/\(name)"
    }
    var socketPath: String { file + ".sock" }
    var peerSocketPath: String { file + ".peer.sock" } // every boot of a repository's has it (docs/kvts.md 5)
    var vaultSocketPath: String { file + ".vault" }
    var consolePath: String { file + ".console" }
    var consoleHint: String { host == nil ? consolePath : "garden console -n \(name)" }
    var pidPath: String { file + ".pid" }
    // The default instance shares run.sh's store; a named one has its own.
    var storePath: String { name == "garden" ? "_build/store.img" : "_build/\(name).store.img" }
}

// A connection to an instance's socket. vzrun takes any number at once and
// puts their requests to the gateway in turns (host/macos/agentport.swift):
// a subcommand connects for its requests and closes, garden mcp holds one
// per instance while it serves, as does
// garden agent (docs/m6.md 7).
final class Connection {
    let instance: Instance
    let fd: Int32

    // Only TREE can overlap the wait following a watched START.
    var completion: [UInt8]?

    init(instance: Instance, fd: Int32) {
        self.instance = instance
        self.fd = fd
    }
}

// ---- The socket and the records --------------------------------------------

// A connection to an instance's agent socket, holding a record's payload
// each way, AGENT_RECORD_MAX bytes: macOS gives a Unix stream socket 8 KiB,
// and a record of a MiB then crosses in 128 pieces, a wake of vzrun's
// reader for each (docs/measurements/port-pulls.md).
func connectSocket(_ instance: Instance) throws -> Int32? {
    if let host = instance.host { return try connectRemote(host, instance.there) }
    return try connectPath(instance.socketPath, buffers: Int32(AGENT_RECORD_MAX))
}

// A connection to a Unix socket at the path: an instance's agent socket, or
// its peer socket for garden link (docs/kvts.md 5); nil when nothing listens.
// With buffers, the socket holds that many bytes each way, asked for before
// the connect: a socket whose peer has closed already refuses the option.
func connectPath(_ path: String, buffers: Int32? = nil) throws -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return nil }
    // Not inherited by a vzrun this process spawns: a copy of the socket in
    // vzrun would keep the connection open after garden closes it.
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    // A write after vzrun closed the connection, as a VM that powered off
    // does, is EPIPE, which sendRecord says is a connection lost, and not
    // SIGPIPE, which ends garden, or a garden mcp, without a word.
    var one: Int32 = 1
    if setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) < 0 {
        let e = errno
        close(fd)
        throw Failure("cannot set SO_NOSIGPIPE on a socket: \(String(cString: strerror(e)))")
    }
    if var size = buffers {
        for name in [SO_SNDBUF, SO_RCVBUF] {
            if setsockopt(fd, SOL_SOCKET, name, &size, socklen_t(MemoryLayout<Int32>.size)) < 0 {
                let e = errno
                close(fd)
                throw Failure("cannot size a socket's buffers: \(String(cString: strerror(e)))")
            }
        }
    }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    if bytes.count >= MemoryLayout.size(ofValue: addr.sun_path) {
        close(fd)
        throw Failure("the socket's path is too long: \(path)")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (j, b) in bytes.enumerated() { buf[j] = b }
        buf[bytes.count] = 0
    }
    let r = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if r < 0 {
        close(fd)
        return nil
    }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) // reads and writes are polled with timeouts
    return fd
}

// A new connection normally probes the gateway. A build must present its
// request immediately so its caller can see BUSY while another build runs.
func connect(_ instance: Instance, probe: Bool = true) throws -> Connection {
    guard let fd = try connectSocket(instance) else {
        if let pid = readPid(instance), alive(pid) {
            // By itself vzrun removes the last run's socket as it takes the
            // profile: none there is a vzrun that has not come to its port.
            if standalone && !FileManager.default.fileExists(atPath: instance.socketPath) {
                throw Failure("\(instance.name) (pid \(pid)) has not opened its agent port: it is starting, or waiting for the person at a dialog, which its console says")
            }
            throw Failure("\(instance.name)'s socket refuses a connection: vzrun (pid \(pid)) holds \(clientsMax) at once, and that many are open")
        }
        throw Failure("\(instance.name) is not running: no socket at \(instance.socketPath)")
    }
    let c = Connection(instance: instance, fd: fd)
    if !probe { return c }
    do {
        if try ping(c, timeoutMs: 2000 + othersMs) == nil {
            throw Failure("\(instance.name) does not answer: it is still booting, or its gateway is gone")
        }
    } catch let e as Failure {
        close(fd)
        throw e
    }
    return c
}

func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
func le64(_ v: UInt64) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
func u32(_ b: ArraySlice<UInt8>) -> UInt32 { b.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
func u64(_ b: ArraySlice<UInt8>) -> UInt64 { b.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } }
func i32(_ b: ArraySlice<UInt8>) -> Int32 { Int32(bitPattern: u32(b)) }
func f32(_ b: ArraySlice<UInt8>) -> Float { Float(bitPattern: u32(b)) }
func cstring(_ b: ArraySlice<UInt8>) -> String { String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
func hex(_ v: UInt64) -> String { String(v, radix: 16) }

func writeAll(_ fd: Int32, _ bytes: [UInt8], _ count: Int) -> Bool {
    var done = 0
    while done < count {
        let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + done, count - done) }
        if n <= 0 { return false }
        done += n
    }
    return true
}

// The record, whole; a write that has no room for five seconds and the
// turns of the others is a connection vzrun does not read, whose queue of
// requests is full.
func sendRecord(_ c: Connection, _ type: UInt32, _ payload: [UInt8], until: UInt64 = .max) throws {
    let bytes = le32(type) + le32(UInt32(payload.count)) + payload
    var done = 0
    while done < bytes.count {
        var p = pollfd(fd: c.fd, events: Int16(POLLOUT), revents: 0)
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < until else { throw Failure("inspection timed out", writeFailed: true) }
        let wait = min(UInt64(5000 + othersMs), (until - now) / 1_000_000 + 1)
        if poll(&p, 1, Int32(wait)) <= 0 {
            throw Failure("\(c.instance.name) takes no bytes: vzrun does not read this connection", writeFailed: true)
        }
        let n = bytes.withUnsafeBytes { write(c.fd, $0.baseAddress! + done, bytes.count - done) }
        if n < 0 && errno == EAGAIN { continue }
        if n <= 0 { throw Failure("the connection to \(c.instance.name) closed", writeFailed: true) }
        done += n
    }
}

// Exactly n bytes, or nil when the wait for them passes the timeout or the
// connection closes.
func readExactly(_ fd: Int32, _ n: Int, timeoutMs: Int, until: UInt64) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: n)
    var done = 0
    let deadline = min(until, DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000)
    while done < n {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { return nil }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&p, 1, Int32((deadline - now) / 1_000_000 + 1))
        if ready <= 0 { return nil }
        let got = out.withUnsafeMutableBytes { read(fd, $0.baseAddress! + done, n - done) }
        if got < 0 && errno == EAGAIN { continue } // poll's readiness was a race
        if got <= 0 { return nil }
        done += got
    }
    return out
}

// A record from the gateway, nil when none comes in time. A WAITING
// moves the port's clock back and the wait goes on.
func recvRecord(_ c: Connection, timeoutMs: Int, until: UInt64 = .max) throws -> (type: UInt32, payload: [UInt8])? {
    while true { // Bound: the gateway's records, each read in the time
        guard let h = readExactly(c.fd, 8, timeoutMs: timeoutMs, until: until) else { return nil }
        let type = u32(h[0..<4]), size = Int(u32(h[4..<8]))
        if size > AGENT_RECORD_MAX { throw Failure("a record of \(size) bytes from the gateway of \(c.instance.name)") }
        var p: [UInt8] = []
        if size > 0 {
            guard let got = readExactly(c.fd, size, timeoutMs: timeoutMs, until: until) else { return nil }
            p = got
        }
        if type == AGENT_WAITING { // the request waits for its turn: the wait starts again
            if p.count == 4 { portWaitedNs += UInt64(u32(p[0..<4])) * 1_000_000 }
            continue
        }
        return (type, p)
    }
}

struct Completion {
    let cell: UInt32
    let start: Bool
    let code: Int64
    let name: String
    var how: String {
        let end = code == EXIT_FAULTED ? "faulted" : code == EXIT_STOPPED ? "stopped" : "exited with \(code)"
        return start ? end + " in its start" : end
    }
    var line: String { "cell \(cell) (\(name)) \(how)" }
}

func refused(_ c: Connection, _ payload: [UInt8]) -> Failure {
    let reason = payload.count == 16 ? u32(payload[8..<12]) : 0
    let message: String
    if reason == AGENT_E_CLOSED {
        message = "the guest port of \(c.instance.name) closed before the request completed"
    } else if reason == AGENT_E_LATE {
        message = "vzrun gave the request up: its answer did not come in its time, which for a thread request is the home's "
            + "ten seconds (host/macos/agentport.swift), so the home of \(c.instance.name) is busy or stuck"
    } else if reason == AGENT_E_NOHOME {
        message = "the gateway of \(c.instance.name) refused the request: reason \(reason), no home answers threads: "
            + "a line names one with home=<cell> beside gateway=, a root with garden stage home=; or the home ended"
    } else {
        message = "the gateway of \(c.instance.name) refused the request: reason \(reason)"
    }
    return Failure(message, agentError: payload)
}

// The reply to a request: its DONE, or nil
// when none comes in time.
func recvDone(_ c: Connection, for request: UInt32? = nil, timeoutMs: Int, until: UInt64 = .max, onRecord: ((UInt32, [UInt8]) throws -> Void)? = nil) throws -> Int64? {
    let deadline = portNow() + UInt64(timeoutMs + othersMs) * 1_000_000
    while true {
        let now = portNow()
        if now >= deadline { return nil }
        guard let r = try recvRecord(c, timeoutMs: Int((deadline - now) / 1_000_000) + 1, until: until) else { return nil }
        switch r.type {
        case AGENT_DONE:
            if r.payload.count != 16 { throw Failure("a DONE of \(r.payload.count) bytes", lost: true) }
            if let request, u32(r.payload[0..<4]) != request {
                throw Failure("a DONE for another request", lost: true)
            }
            return Int64(bitPattern: u64(r.payload[8..<16]))
        case AGENT_SHOT_TAKEN where request == AGENT_SHOT, AGENT_PIXELS where request == AGENT_SHOT,
             AGENT_CELL where request == AGENT_CELLS, AGENT_ROOT where request == AGENT_STAGE_SOURCE,
             AGENT_SOURCE_ERR where request == AGENT_START,
             AGENT_SOURCE_OUT where request == AGENT_START, AGENT_STARTED where request == AGENT_START:
            guard let onRecord else { throw Failure("unexpected reply record", lost: true) }
            try onRecord(r.type, r.payload)
        case AGENT_ERROR: throw refused(c, r.payload)
        default: throw Failure("a reply that is not DONE: type \(r.type)", lost: true)
        }
    }
}

// A request whose reply is records then DONE: the records, and DONE's
// result. Each record is waited for 10 s; with wholeMs the DONE is waited
// for that long from the request, however many records come before it, for
// an answer that another cell than the gateway writes.
func request(_ c: Connection, _ type: UInt32, _ payload: [UInt8], wholeMs: Int? = nil) throws -> (records: [(type: UInt32, payload: [UInt8])], result: Int64) {
    try sendRecord(c, type, payload)
    let changes = ![AGENT_CAPS, AGENT_SPACES, AGENT_TREE, AGENT_ROOTS, AGENT_BINARIES].contains(type)
    let deadline = wholeMs.map { portNow() + UInt64($0 + othersMs) * 1_000_000 }
    var records: [(type: UInt32, payload: [UInt8])] = []
    while true {
        var wait = 10000 + othersMs
        if let d = deadline {
            let now = portNow()
            if now >= d { throw unanswered(c, "the request", wholeMs! / 1000, changes: changes) }
            wait = min(wait, Int((d - now) / 1_000_000) + 1)
        }
        guard let r = try recvRecord(c, timeoutMs: wait) else { throw unanswered(c, "the request", wait / 1000, changes: changes) }
        switch r.type {
        case AGENT_COMPLETED where type == AGENT_TREE && c.completion == nil: c.completion = r.payload
        case AGENT_DONE:
            if r.payload.count != 16 { throw Failure("a DONE of \(r.payload.count) bytes", lost: true) }
            return (records, Int64(bitPattern: u64(r.payload[8..<16])))
        case AGENT_ERROR: throw refused(c, r.payload)
        default: records.append(r)
        }
    }
}

// A request with no answer: over another machine's connection the end of the
// stream is as likely as silence, and either way it may have been taken.
func unanswered(_ c: Connection, _ what: String, _ seconds: Int, changes: Bool = true) -> Failure {
    let how = streamEnded(c.fd) ? "the connection to \(c.instance.name) ended before the DONE for \(what)"
        : "no DONE from \(c.instance.name) for \(what) within \(seconds) s"
    return Failure(changes ? how + "; its outcome is unknown" : how, lost: true)
}

func streamEnded(_ fd: Int32) -> Bool {
    var byte: UInt8 = 0
    return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
}

func waitCompleted(_ c: Connection, seconds: Double, cell: UInt32, incarnation: UInt64, name: String) throws -> Completion? {
    let p: [UInt8]
    if let saved = c.completion {
        c.completion = nil
        p = saved
    } else {
        let ms = Int(min(seconds * 1000, Double(Int32.max - 1)).rounded(.up))
        guard let r = try recvRecord(c, timeoutMs: ms, until: DispatchTime.now().uptimeNanoseconds + UInt64(ms) * 1_000_000) else { return nil }
        guard r.type == AGENT_COMPLETED else { throw Failure("expected COMPLETED", lost: true) }
        p = r.payload
    }
    guard p.count == 32, p.starts(with: target(cell, incarnation)), u64(p[24..<32]) <= 1 else {
        throw Failure("invalid COMPLETED for cell \(cell), incarnation \(incarnation)", lost: true)
    }
    return Completion(cell: cell, start: p[24] == 0, code: Int64(bitPattern: u64(p[16..<24])), name: name)
}

// One ping: the round trip in microseconds, or nil without a pong in time.
func ping(_ c: Connection, timeoutMs: Int) throws -> UInt64? {
    let start = DispatchTime.now().uptimeNanoseconds
    try sendRecord(c, AGENT_PING, le64(start))
    let deadline = portNow() + UInt64(timeoutMs) * 1_000_000
    while true {
        let now = portNow()
        if now >= deadline { return nil }
        guard let r = try recvRecord(c, timeoutMs: Int((deadline - now) / 1_000_000) + 1) else { return nil }
        if r.type == AGENT_PONG && r.payload.count == 8 && u64(r.payload[0..<8]) == start {
            return (DispatchTime.now().uptimeNanoseconds - start) / 1000
        }
    }
}

// ---- The instance -----------------------------------------------------------

func readPid(_ instance: Instance) -> pid_t? {
    guard let s = try? String(contentsOfFile: instance.pidPath, encoding: .utf8),
        let p = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines))
    else { return nil }
    return p
}

// Whether the process runs. A vzrun is launchd's child, not ours (boot()),
// so there is no zombie to reap before asking. By itself the question is
// who holds the profile's lock (host/macos/standalone.swift): a pid file
// outlives a vzrun that was killed, and its number may be another
// process's by now. Asked with F_GETLK, which takes nothing.
func alive(_ pid: pid_t) -> Bool {
    if !standalone { return kill(pid, 0) == 0 }
    let fd = open(home + "/garden.lock", O_RDWR)
    if fd < 0 { return false }
    defer { close(fd) }
    var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK) && lock.l_pid == pid
}

// The console beside another failure's message: what kept it away is a line.
func consoleTail(_ instance: Instance, _ n: Int) -> [String] {
    do { return try console(instance, n) } catch { return [(error as? Failure)?.message ?? "\(error)"] }
}

func console(_ instance: Instance, _ n: Int) throws -> [String] {
    if let host = instance.host { return try askHost(host, ["console", instance.there, String(n)]) }
    guard let s = try? String(contentsOfFile: instance.consolePath, encoding: .utf8) else { return [] }
    // The Linux kernel's lines end in a return and a newline, Bedrock's in a newline.
    let all = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    return Array(all.suffix(n))
}

// Every instance with a pid file or a store of its own: whether its vzrun runs and
// whether its gateway answers, over the connection held to it or a fresh one.
struct InstanceInfo {
    let name: String
    let pid: pid_t? // nil: no pid file, only a store
    let running: Bool
    let pongUs: UInt64?
    var line: String {
        guard let pid else { return "\(name): no pid file; its store is kept" }
        if !running { return "\(name): pid \(pid) is gone; a stale pid file" }
        if let us = pongUs { return "\(name): pid \(pid), running; pong in \(us) us" }
        return "\(name): pid \(pid), running; the gateway does not answer (booting, or its gateway is gone)"
    }
}

func instanceNames() -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
    var names = Set(files.filter { $0.hasSuffix(".pid") }.map { String($0.dropLast(4)) })
    if !standalone {
        names.formUnion(files.filter { $0.hasSuffix(".store.img") }.map { String($0.dropLast(10)) })
        if files.contains("store.img") { names.insert("garden") }
    }
    return names.sorted()
}

func instances(held: [String: Connection]) throws -> [InstanceInfo] {
    var out: [InstanceInfo] = []
    for name in instanceNames() {
        guard let instance = try? Instance(name) else { continue }
        let pid = readPid(instance)
        let running = pid.map(alive) ?? false
        var pong: UInt64? = nil
        if running {
            if let c = held[instance.name] {
                pong = try ping(c, timeoutMs: 1000)
            } else if let fd = try connectSocket(instance) {
                pong = (try? ping(Connection(instance: instance, fd: fd), timeoutMs: 300)) ?? nil
                close(fd)
            }
        }
        out.append(InstanceInfo(name: instance.name, pid: pid, running: running, pongUs: pong))
    }
    return out
}

struct BootResult {
    let pid: pid_t
    let ms: UInt64 // vzrun's spawn to the first pong
    let us: UInt64 // the second ping's round trip
    let connection: Connection // the one that got the pong, open
    var created: String? = nil // a named instance's store, made for this boot (docs/kvts.md 5)
    var process: Process? = nil // the CLI owns a temporary preparation VM
}

// What garden boot starts (docs/m6.md 7): the binaries as cells in order,
// the name=value options, Bedrock's but for the two vzrun's that boot sends to
// vzrun, and the window: in the foreground by default,
// shown without the keyboard with background, none with offscreen, where
// the compositor's frames go to Bedrock's Display, in memory, as in the tests.
struct BootSpec {
    var binaries: [String] = [] // paths, relative to the repository or absolute inside it; none boots the boot space
    var options: [String] = [] // Bedrock's name=value words, and vzrun's wgpu=null and pause=<seconds>
    var size: String? = nil // the display's <W>x<H>; vzrun's 1280x800 without
    var memoryMiB: UInt32? = nil
    var console = false // a foreground VM with its console on this terminal
    var offscreen = false
    var background = false
    var incognito = false // the store on a clone of the image that the run throws away
    var buildPort = true
    var network = true // network=0 omits the VM's NIC, including across restarts
    var store: String? = nil // another store image than the instance's own: garden try's, with incognito
    var service = true // Garden.app's agent service beside the instance (garden agent); service=0 leaves it out

    // A foreground system has no gateway. Only an explicit display choice
    // offers it the GPU. Bare source hashes continue to run headless.
    func graphics() throws -> [String] {
        if offscreen {
            guard !background && size == nil else { throw Failure("offscreen needs no window") }
            return ["gpu=1"]
        }
        if size == nil && !background { return [] }
        return ["gpu=1", "display=" + (size ?? "1")] + (background ? ["background=1"] : [])
    }
}

// The variable the agent service reads in place of looking for Claude Code
// (agent.swift), for tests: a boot passes it on to vzrun, whose
// environment open does not otherwise carry, and vzrun to the service.
let harnessVariable = "GARDEN_AGENT_HARNESS"

// The same for Codex. With the variable above and not this one there is no Codex.
let codexVariable = "GARDEN_AGENT_CODEX"

// run.sh's job without the build: Bedrock's options before the --, the binaries
// after it as paths on the share, display=, background=, incognito=,
// wgpu=null and pause= as vzrun's own, and its gpu=1 always.
// vzrun is launched through LaunchServices, by open, as the person would
// launch it: since macOS 14 a process may not take the front unless the
// user launched it or the application in front yields, and open counts as
// the user; -g leaves it in the background. So vzrun is not our child: its
// paths are absolute, its console and pid are files it is given, and the
// boot waits for the pid file, then pings until the gateway answers, since
// a record sent before the guest opened the port is dropped by the kernel's
// driver.
func boot(_ instance: Instance, _ spec: BootSpec, prepareMissing: (() throws -> Void)? = nil,
          preparation: Bool = false, didSpawnOpen: () -> Void = {}) throws -> BootResult {
    // Reserve a checkout instance before checking its PID. A hash boot owns
    // this lock through selection, its nested preparation and the retry.
    var bootLock: Int32 = -1
    if !standalone && !preparation {
        bootLock = open(instance.pidPath + ".lock", O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard bootLock >= 0 else {
            if errno == EWOULDBLOCK { throw Failure("a boot of \(instance.name) is already in progress") }
            throw Failure("cannot lock \(instance.name) for boot: \(String(cString: strerror(errno)))")
        }
    }
    defer { if bootLock >= 0 { close(bootLock) } }
    if let pid = readPid(instance), alive(pid) { throw Failure("\(instance.name) is running as pid \(pid): garden halt first") }
    let compilerEnv = spec.buildPort ? [] : ["--env", "GARDEN_BUILD_PORT=0"]
    if standalone {
        // Nothing to choose: the app opened as a double click opens it, with no
        // arguments, and vzrun boots the profile's disk, which it unpacks first
        // when there is none and asks the person about when it is another
        // version's (host/macos/standalone.swift). It writes its own console.
        // open gives the app none of this process's environment, so the
        // profile's name is passed by its own option.
        if !spec.binaries.isEmpty || !spec.options.isEmpty || spec.size != nil || spec.offscreen || spec.background
            || spec.incognito || spec.store != nil || spec.console || !spec.network
        {
            throw Failure("this Garden.app runs by itself: garden boot opens it as a double click does, with no binary; buildport=0 can leave the compiler out")
        }
        let reservation: Int32
        do { reservation = try reserveProfileBoot(home, .ordinary) }
        catch { throw Failure("cannot reserve profile \(home) for boot: \(error.localizedDescription)") }
        defer { close(reservation) }
        try? FileManager.default.removeItem(atPath: instance.pidPath)
        let env = ["--env", "GARDEN_PROFILE=" + home] + harnessEnv() + compilerEnv
        return try launch(instance, ["/usr/bin/open", "-n"] + env + ["-a", bundle], created: nil, didSpawnOpen: didSpawnOpen)
    }
    if spec.offscreen && spec.background { throw Failure("background needs a window: not with offscreen") }
    // No binary boots the boot space (docs/store.md, "The boot space"); system=<root> is for that alone.
    let roleWords = ["compositor=", "gateway=", "peer=", "replicator=", "gpu=", "source=", "home=", "quic=", "quic_client=", "gardenap=", "clipboard=", "fs=", "fsclient=", "vault=", "storeowner=", "llm="]
    if spec.binaries.isEmpty && spec.options.contains(where: { a in roleWords.contains { a.hasPrefix($0) } }) {
        throw Failure("a role names a cell of the line, and there is no binary: give the binaries, or none and no role")
    }
    if !spec.binaries.isEmpty && spec.options.contains(where: { $0.hasPrefix("system=") }) {
        throw Failure("system= chooses a root of the boot space, which a line of binaries never boots")
    }
    var options = ""
    // vzrun's words, which Bedrock never sees: wgpu=null, every stream on a
    // WebGPU that runs nothing (docs/m7.md 6), and pause=<seconds>, the VM
    // paused that long three seconds after vzrun starts (docs/time.md 7),
    // which a boot slow to answer has inside its wait for the gateway. Each
    // once: vzrun lets the last of two win, and repeats enough take its
    // line past its cap, which it refuses before it writes the pid file
    // this waits for.
    var vzrunWords: [String] = []
    for a in spec.options {
        if a == "wgpu=null" || a.hasPrefix("pause=") || a.hasPrefix("mac=") {
            let key = String(a.prefix(through: a.firstIndex(of: "=")!))
            if vzrunWords.contains(where: { $0.hasPrefix(key) }) { throw Failure("\(a): \(key) given twice") }
            vzrunWords.append(a)
            continue
        }
        if a.hasPrefix("frames=") {
            try? FileManager.default.createDirectory(atPath: "_build/frames", withIntermediateDirectories: true)
            for f in (try? FileManager.default.contentsOfDirectory(atPath: "_build/frames")) ?? [] where f.hasSuffix(".png") {
                try? FileManager.default.removeItem(atPath: "_build/frames/" + f)
            }
        }
        options += " " + a
    }
    var binaries = ""
    for a in spec.binaries {
        let path = try repoPath(a)
        if !FileManager.default.isReadableFile(atPath: path) { throw Failure("\(a): no such file (run gmake, or for a test tools/build-app.sh)") }
        binaries += " /garden/" + path
    }
    // A role word asks for init, last, as run.sh adds it: it holds every root
    // capability and wires the roles (docs/source.md 8).
    if spec.options.contains(where: { a in roleWords.contains { a.hasPrefix($0) } }) {
        let initBinary = "_build/apps/init.bin"
        if !FileManager.default.isReadableFile(atPath: initBinary) { throw Failure("\(initBinary): no such file (did you run make?)") }
        binaries += " /garden/" + initBinary
        options += " first=\(spec.binaries.count)"
    } else if !spec.binaries.isEmpty && !options.contains(" first=") && !options.contains(" cellshare=") {
        // A line of binaries without init: Bedrock boots its cells itself and
        // holds no fraction, so the line gives each the half init gives a
        // start that names none, as run.sh does (apps/init.c,
        // START_SHARE_PART). No binaries is a root of the boot space,
        // whose init gives the shares, and Bedrock refuses the word there.
        options += " cellshare=2"
    }
    for f in ["_build/Garden.app/Contents/MacOS/GardenVM", "_build/linux/Image", "_build/initramfs.cpio"]
    where !FileManager.default.isReadableFile(atPath: f) {
        throw Failure("\(f): no such file (run gmake)")
    }
    var created: String? = nil
    let storePath = spec.store ?? instance.storePath
    if spec.store != nil && !FileManager.default.isReadableFile(atPath: storePath) { throw Failure("\(storePath): no such store image") }
    if !FileManager.default.isReadableFile(atPath: storePath) {
        // A named instance's own store, sparse, 1 TiB, as the Makefile makes
        // _build/store.img: the largest volume Bedrock grows the store to, of which
        // the Mac's disk holds what is written (docs/store.md, "The device");
        // said by the caller, since stdout is the server's channel.
        let fd = open(instance.storePath, O_WRONLY | O_CREAT, 0o644)
        if fd < 0 || ftruncate(fd, off_t(1) << 40) < 0 { throw Failure("cannot create \(instance.storePath)") }
        close(fd)
        created = instance.storePath
    }
    // The kernel's words are run.sh's, which says what each is for.
    let cmdline = "console=hvc0 share=garden driver_async_probe=virtio-pci" + options + (binaries.isEmpty ? "" : " --" + binaries)
    var argv = ["/usr/bin/open", "-n", "--stdin", "/dev/null", "--stdout", instance.consolePath, "--stderr", instance.consolePath]
    argv += (profile.map { ["--env", "GARDEN_PROFILE=" + $0] } ?? []) + harnessEnv() + compilerEnv
    if spec.offscreen || spec.background { argv.append("-g") }
    var vm = [ "\(repo)/_build/linux/Image", "\(repo)/_build/initramfs.cpio", cmdline,
             String(spec.memoryMiB ?? 2048), "4", "share=" + repo, "disk=\(repo)/" + storePath]
    if spec.incognito { vm.append("incognito=1") }
    if spec.console {
        if spec.binaries.isEmpty {
            vm += try spec.graphics()
        } else if spec.background || spec.size != nil {
            throw Failure("console=1 with binaries runs headless")
        }
        // A local console system can have no gateway. Forward the serial
        // stream until power-off. An explicit selection must have booted.
        let root = spec.options.first { $0.hasPrefix("system=") }.map { String($0.dropFirst(7)).lowercased() }
        try bootConsole(vm + ["pid=" + instance.pidPath] + vzrunWords, root: root,
                        binaries: !spec.binaries.isEmpty, buildPort: spec.buildPort, prepareMissing: prepareMissing)
        exit(0)
    }
    if !spec.offscreen { vm.append("display=" + (spec.size ?? "1")) }
    if spec.background { vm.append("background=1") }
    vm += ["agent=" + instance.socketPath, "pid=" + instance.pidPath]
    if spec.service { vm.append("service=1") }
    // The peer port and the GPU port always (docs/kvts.md 5, kvr.md 3; docs/m7.md 3, 4): a
    // root's line, which may name a replicator or a GPU cell, is not known here, a test run
    // may restart into such a root, and vzrun's devices are the same across a restart. Init
    // refuses a role without its port. Bedrock makes the GPU ring for a source
    // root or a line naming a GPU cell.
    vm.append("peer=" + instance.peerSocketPath)
    vm.append("vault=" + instance.vaultSocketPath)
    vm.append("gpu=1")
    // A staged root can request QUIC after a restart of this same VM.
    // Init grants the UDP endpoint only to the root’s QUIC provider.
    if spec.network { vm.append("network=1") }
    vm += vzrunWords
    if preparation { return try launchPreparation(instance, vm) }
    argv += ["-a", bundle, "--args"] + vm
    try? FileManager.default.removeItem(atPath: instance.pidPath)
    try? FileManager.default.removeItem(atPath: instance.consolePath)
    return try launch(instance, argv, created: created, didSpawnOpen: didSpawnOpen)
}

// The VM writes cell output directly to our stdout. Forward complete
// Bedrock records to the same console and observe only that stream.
private func runWithBootReport(_ proc: Process, observe: (String) -> Void) throws {
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure("cannot create boot report socket") }
    let report = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
    let guest = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    var one: Int32 = 1
    guard setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
        throw Failure("cannot configure boot report socket")
    }
    proc.standardError = guest
    try proc.run()
    try guest.close()
    var pending = Data()
    while true {
        let bytes = report.availableData
        pending.append(bytes)
        while let end = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<end], as: UTF8.self).trimmingCharacters(in: .newlines)
            if line == "sv: end of boot report" {
                guard writeAll(report.fileDescriptor, [1], 1) else { throw Failure("cannot acknowledge boot report") }
            } else {
                FileHandle.standardOutput.write(pending[...end])
                observe(line)
            }
            pending.removeSubrange(...end)
        }
        if bytes.isEmpty || pending.count > 4096 {
            FileHandle.standardOutput.write(pending)
            pending.removeAll()
        }
        if bytes.isEmpty { return }
    }
}

// A miss is reported by the bootstrap before it runs any stored code. Other
// boot failures must never trigger preparation or replace a staged trial.
func bootConsole(_ arguments: [String], root: String?, binaries: Bool, buildPort: Bool,
                 prepareMissing: (() throws -> Void)?) throws {
    var prepare = prepareMissing
    while true {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bundle + "/Contents/MacOS/GardenVM")
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["GARDEN_BOOT_PARENT"] = String(getpid())
        if standalone { env["GARDEN_PROFILE"] = home }
        if !buildPort { env["GARDEN_BUILD_PORT"] = "0" }
        proc.environment = env
        var selected = root == nil, started = binaries, succeeded = binaries, missing = false
        var source = root // system= can also name a build, whose root Bedrock then says
        var initCell: Substring?
        if binaries {
            try proc.run()
        } else {
            try runWithBootReport(proc) { line in
                if let root, line == "bedrock: boot: system=\(root): no slot holds that root" { missing = true }
                if let root, line.hasPrefix("bedrock: boot: system=\(root) is a build of ") { source = String(line.suffix(64)) }
                if line.hasPrefix("bedrock: boot: the root ") {
                    // A return starts the owner in good. Only the following
                    // attempt of current counts, never a fallback to good.
                    if root == "previous" {
                        selected = line.contains(" in slot current, attempt ")
                    } else {
                        selected = source.map { line.hasPrefix("bedrock: boot: the root \($0) in slot ") } ?? true
                    }
                    started = false
                    succeeded = false
                    initCell = nil
                }
                if selected && line.hasPrefix("bedrock: boot: G root code ") { started = true }
                if started && initCell == nil && line.hasPrefix("bedrock: cell ") && line.hasSuffix(" is init: every root capability") {
                    initCell = line.split(separator: " ")[2]
                }
                // G4 init exits with zero only after readiness and a clean
                // root exit. A stored Bedrock can predate the final ack.
                if let initCell, line.hasPrefix("bedrock: cell \(initCell): exit 0: exits=") { succeeded = true }
            }
        }
        proc.waitUntilExit()
        if proc.terminationStatus != 0 { exit(proc.terminationStatus) }
        if !selected, let root {
            if missing, let onMiss = prepare {
                prepare = nil
                try onMiss()
                continue
            }
            throw Failure("could not boot the selected root \(root)")
        }
        if !started { throw Failure("could not start G root on the console; packaged roots require an agent port") }
        if !succeeded { throw Failure("G root exited before readiness or ended unsuccessfully") }
        return
    }
}

// The service's variables for tests, the harness's and its limits'
// (agent.swift), as open passes them to vzrun.
func harnessEnv() -> [String] {
    [harnessVariable, codexVariable, limitsVariable, "GARDEN_TEST_PASTEBOARD"].flatMap { v in ProcessInfo.processInfo.environment[v].map { ["--env", v + "=" + $0] } ?? [] }
}

// Init can resolve eight catalog entries and four service binaries before the
// first PONG. Each lookup has ten seconds, on top of the ordinary boot budget.
let bootPortSeconds: UInt64 = 30
let bootReadySeconds = bootPortSeconds + (8 + 4) * 10

// open run, which launches the bundle, then the wait: for the pid file,
// then for the gateway's pong.
func launch(_ instance: Instance, _ argv: [String], created: String?, didSpawnOpen: () -> Void) throws -> BootResult {
    let start = DispatchTime.now().uptimeNanoseconds
    var opener: pid_t = 0
    let cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let r = posix_spawn(&opener, argv[0], nil, nil, cargs, environ)
    if r != 0 { throw Failure("cannot run open: \(String(cString: strerror(r)))") }
    didSpawnOpen()
    var status: Int32 = 0
    if waitpid(opener, &status, 0) != opener { throw Failure("waitpid for open failed: \(String(cString: strerror(errno)))") }
    if status != 0 { throw Failure("open could not launch \(bundle): status \(status >> 8)") }
    return try awaitGateway(instance, start: start, created: created)
}

// A preparation VM is headless and belongs to this command. On a failed
// start, release its disk. Only issue management requests to its socket.
func launchPreparation(_ instance: Instance, _ arguments: [String]) throws -> BootResult {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: bundle + "/Contents/MacOS/GardenVM")
    proc.arguments = arguments
    proc.environment = ProcessInfo.processInfo.environment.merging(["GARDEN_BOOT_PARENT": String(getpid())]) { _, new in new }
    if standalone { proc.environment?["GARDEN_PROFILE"] = home }
    if !standalone {
        guard FileManager.default.createFile(atPath: instance.consolePath, contents: nil) else {
            throw Failure("cannot create \(instance.consolePath)")
        }
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: instance.consolePath))
        proc.standardOutput = log
        proc.standardError = log
    }
    let start = DispatchTime.now().uptimeNanoseconds
    try proc.run()
    do { return try awaitGateway(instance, start: start, created: nil, process: proc) }
    catch {
        if proc.isRunning { proc.terminate() }
        proc.waitUntilExit()
        throw error
    }
}

private func awaitGateway(_ instance: Instance, start: UInt64, created: String?, process: Process? = nil) throws -> BootResult {
    var pid = process?.processIdentifier ?? 0
    while DispatchTime.now().uptimeNanoseconds - start < bootReadySeconds * 1_000_000_000 {
        if pid == 0 { pid = readPid(instance) ?? 0 }
        let exited = process.map { !$0.isRunning } ?? (pid != 0 && !alive(pid))
        if exited {
            throw Failure("vzrun exited before the gateway answered; the console:\n  " + consoleTail(instance, 20).joined(separator: "\n  "))
        }
        if pid != 0, let fd = try connectSocket(instance) {
            let c = Connection(instance: instance, fd: fd)
            var owner: pid_t = 0
            var size = socklen_t(MemoryLayout.size(ofValue: owner))
            let ours = process == nil || (getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &owner, &size) == 0 && owner == pid)
            if ours, try ping(c, timeoutMs: 300) != nil {
                let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let us = try ping(c, timeoutMs: 2000) ?? 0
                return BootResult(pid: pid, ms: ms, us: us, connection: c, created: created, process: process)
            }
            close(fd)
        } else if DispatchTime.now().uptimeNanoseconds - start >= bootPortSeconds * 1_000_000_000 {
            if standalone && pid != 0 {
                throw Failure("pid \(pid) has not come to its agent port within \(bootPortSeconds) s: it may be waiting for the person at its dialog about a disk of another version")
            }
            throw Failure("the agent port of \(instance.name) did not open within \(bootPortSeconds) s; the console:\n  " + consoleTail(instance, 20).joined(separator: "\n  "))
        }
        usleep(100_000)
    }
    throw Failure("the gateway of \(instance.name) did not answer within \(bootReadySeconds) s; the console:\n  " + consoleTail(instance, 20).joined(separator: "\n  "))
}

// HALT, its DONE, then vzrun's end: the connection is closed on return,
// whatever the outcome, since the run is over.
func halt(_ c: Connection) throws {
    defer { close(c.fd) }
    try sendRecord(c, AGENT_HALT, [])
    guard let result = try recvDone(c, for: AGENT_HALT, timeoutMs: 5000) else {
        throw unanswered(c, "HALT", 5)
    }
    if result != 0 { throw Failure("\(c.instance.name) refused HALT: \(result)") }
    if let pid = readPid(c.instance) {
        let start = DispatchTime.now().uptimeNanoseconds
        // A windowed development VM can take over ten seconds to exit
        // after DONE. Keep the disk reserved until its runner is gone.
        while alive(pid) && DispatchTime.now().uptimeNanoseconds - start < 20_000_000_000 { usleep(50_000) }
        if alive(pid) { throw Failure("\(c.instance.name) answered HALT but pid \(pid) is still running") }
        try? FileManager.default.removeItem(atPath: c.instance.pidPath)
    }
}

// The end of a run whose gateway does not answer: its vzrun ended as a cut
// of the power ends it, which the store is made for. The process is the one
// that holds the agent socket, never a number read from a file.
func cutPower(_ instance: Instance) throws {
    guard let fd = try connectSocket(instance) else {
        throw Failure("nothing to cut: no process has the agent port of \(instance.name) open at \(instance.socketPath)")
    }
    var pid: pid_t = 0
    var size = socklen_t(MemoryLayout.size(ofValue: pid))
    let known = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 && pid > 0
    close(fd)
    guard known else { throw Failure("cannot tell which process runs \(instance.name)") }
    guard kill(pid, SIGTERM) == 0 else { throw Failure("cannot end pid \(pid) of \(instance.name): \(String(cString: strerror(errno)))") }
    let start = DispatchTime.now().uptimeNanoseconds
    while kill(pid, 0) == 0 && DispatchTime.now().uptimeNanoseconds - start < 20_000_000_000 { usleep(50_000) }
    if kill(pid, 0) == 0 { throw Failure("pid \(pid) of \(instance.name) is still running") }
    try? FileManager.default.removeItem(atPath: instance.pidPath)
}

// ---- Input (docs/m6.md 4) ---------------------------------------------------

// One event in the words of an input= script (bedrock/input_script.c): "move X
// Y", "down|up left|middle|right", "wheel DX DY [PHASE]" in pixels,
// "key CODE down|up|repeat [LOGICAL [TEXT_HEX]]"; a 240-byte sys_input
// with time 0.
func inputRecord(_ event: String) throws -> [UInt8] {
    let w = event.split(separator: " ").map(String.init)
    func number(_ s: String) throws -> Int32 {
        guard let v = Int32(s) else { throw Failure("\(event): \(s) is not a number") }
        return v
    }
    var kind: UInt32 = 0, code: UInt32 = 0, value: Int32 = 0, x: Int32 = 0, y: Int32 = 0
    var logical: UInt32 = 0, start: UInt32 = 0, end: UInt32 = 0, text = [UInt8]()
    var wheelPhase: UInt32 = 0
    func utf8(_ hex: String, limit: Int) throws -> [UInt8] {
        let digits = Array(hex.utf8)
        guard digits.count <= 2 * limit, digits.count.isMultiple(of: 2),
              digits.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { throw Failure("input text must be at most \(limit) hexadecimal UTF-8 byte pairs") }
        let bytes = stride(from: 0, to: digits.count, by: 2).map {
            UInt8(String(decoding: digits[$0..<($0 + 2)], as: UTF8.self), radix: 16)!
        }
        guard String(bytes: bytes, encoding: .utf8) != nil else { throw Failure("invalid UTF-8 input text") }
        return bytes
    }
    switch w.first ?? "" {
    case "move":
        if w.count != 3 { throw Failure("\(event): move X Y") }
        kind = INPUT_MOVE
        x = try number(w[1])
        y = try number(w[2])
    case "down", "up":
        if w.count != 2 { throw Failure("\(event): down|up left|middle|right") }
        kind = INPUT_BUTTON
        value = w[0] == "down" ? 1 : 0
        switch w[1] {
        case "left": code = 1
        case "middle": code = 2
        case "right": code = 3
        default: throw Failure("\(event): a button is left, middle or right")
        }
    case "wheel":
        if !(3...4).contains(w.count) { throw Failure("\(event): wheel DX DY [PHASE]") }
        if w.count == 4 {
            let phases = ["begin", "change", "end", "cancel", "momentum"]
            guard let i = phases.firstIndex(of: w[3]) else { throw Failure("\(event): unknown wheel phase") }
            wheelPhase = UInt32(i + 1)
        }
        kind = INPUT_WHEEL
        let dx = try number(w[1]), dy = try number(w[2])
        let boundary = wheelPhase == 1 || wheelPhase == 3 || wheelPhase == 4
        if dx != 0 && dy != 0 || dx == 0 && dy == 0 && !boundary {
            throw Failure("\(event): a wheel moves along one of DX and DY")
        }
        code = dx != 0 ? 1 : 0
        value = dx != 0 ? dx : dy
    case "key":
        if !(3...5).contains(w.count) { throw Failure("\(event): key CODE down|up|repeat [LOGICAL [TEXT_HEX]]") }
        kind = INPUT_KEY
        guard let physical = UInt32(w[1]), (1...767).contains(physical) else { throw Failure("key code must be 1..767") }
        code = physical
        switch w[2] {
        case "down": value = 1
        case "up": value = 0
        case "repeat": value = 2
        default: throw Failure("\(event): a key goes down, up or repeat")
        }
        if w.count >= 4 {
            guard let v = UInt32(w[3]), v != 0,
                  Unicode.Scalar(v) != nil || (0x110000...0x1102ff).contains(v) else {
                throw Failure("invalid logical key")
            }
            logical = v
        }
        if w.count == 5 {
            guard value != 0 else { throw Failure("a key release has no text") }
            text = try utf8(w[4], limit: 32)
        }
    case "mark", "decide":
        guard (4...5).contains(w.count), let lo = UInt32(w[1]), let hi = UInt32(w[2]),
              let before = UInt32(w[3]) else { throw Failure("\(event): mark|decide START END BEFORE [UTF8_HEX]") }
        kind = 5
        code = w[0] == "mark" ? 0 : 1
        logical = before
        text = w.count == 5 ? try utf8(w[4], limit: 192) : []
        guard lo <= hi && hi <= UInt32(text.count),
              [lo, hi].allSatisfy({ Int($0) == text.count || text[Int($0)] & 0xc0 != 0x80 })
        else { throw Failure("composition selection must be on UTF-8 scalar boundaries") }
        start = lo
        end = hi
    case "cancel":
        guard w.count == 1 else { throw Failure("cancel takes no arguments") }
        kind = 5
        code = 2
    default: throw Failure("\(event): not move, down, up, wheel, key, mark, decide or cancel")
    }
    return le32(kind) + le32(code) + le32(UInt32(bitPattern: value)) + le32(UInt32(bitPattern: x))
        + le32(UInt32(bitPattern: y)) + le32(wheelPhase) + le64(0)
        + le32(logical) + le32(UInt32(text.count)) + text + [UInt8](repeating: 0, count: 192 - text.count) + le32(start) + le32(end)
}

// The records to the gateway, answered with DONE and INPUT_WRITE's result:
// the round trip in microseconds.
func sendInput(_ c: Connection, _ records: [[UInt8]]) throws -> UInt64 {
    let start = DispatchTime.now().uptimeNanoseconds
    try sendRecord(c, AGENT_INPUT, records.flatMap { $0 })
    guard let result = try recvDone(c, timeoutMs: 5000) else { throw unanswered(c, "the input", 5) }
    if result < 0 { throw Failure("Bedrock refused the input: \(result) (a pointer outside the display, or a bad event?)") }
    return (DispatchTime.now().uptimeNanoseconds - start) / 1000
}

// The events as one INPUT_WRITE, now: the round trip in microseconds.
func input(_ c: Connection, events: [String]) throws -> UInt64 {
    if events.isEmpty { throw Failure("no events") }
    if events.count > 64 { throw Failure("\(events.count) events: INPUT_WRITE takes 64 at most") }
    return try sendInput(c, events.map(inputRecord))
}

struct ReplayResult {
    let count: Int
    let totalMs: UInt64
    let minUs: UInt64, meanUs: UInt64, maxUs: UInt64
    var line: String {
        "\(count) records over \(totalMs) ms; a record to its DONE: min \(minUs), mean \(meanUs), max \(maxUs) us"
    }
}

// A script's lines, "<ms> <event>", each at its time from the replay's
// start, which stands for the script's zero, so that a replay keeps the
// file's timing, the first event's wait included (docs/m6.md 8,
// acceptance 2).
func replay(_ c: Connection, file: String) throws -> ReplayResult {
    guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { throw Failure("cannot read \(file)") }
    var events: [(ms: UInt64, record: [UInt8])] = []
    for line in text.split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { continue }
        guard let space = s.firstIndex(of: " "), let ms = UInt64(s[..<space]) else { throw Failure("\(file): \(s): not <ms> <event>") }
        events.append((ms, try inputRecord(String(s[s.index(after: space)...]).trimmingCharacters(in: .whitespaces))))
    }
    if events.isEmpty { throw Failure("\(file): no events") }
    var times: [UInt64] = []
    let start = DispatchTime.now().uptimeNanoseconds
    for e in events {
        let due = start + e.ms * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < due { usleep(200) }
        times.append(try sendInput(c, [e.record]))
    }
    let total = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    return ReplayResult(count: events.count, totalMs: total, minUs: times.min()!, meanUs: times.reduce(0, +) / UInt64(times.count), maxUs: times.max()!)
}

// ---- The inspector (docs/m6.md 6) --------------------------------------------

func rightsName(_ r: UInt32) -> String {
    var parts: [String] = []
    if r & 1 != 0 { parts.append("READ") }
    if r & 2 != 0 { parts.append("WRITE") }
    if r & 4 != 0 { parts.append("SEND") }
    if r & 8 != 0 { parts.append("RECV") }
    if r & 16 != 0 { parts.append("DUPLICATE") }
    if r & 32 != 0 { parts.append("TRANSFER") }
    if r & 64 != 0 { parts.append("SNAPSHOT") }
    return parts.isEmpty ? "no rights" : parts.joined(separator: "|")
}

let cellStates = ["free", "runnable", "waiting", "done", "paused"]

struct CellInfo { // struct sys_inspect_cell
    let index: UInt32
    let state: UInt32
    let code: Int64
    let exits: UInt64
    let flags: UInt64
    let incarnation: UInt64 // which of the cells that ran in the slot this is: what a stop, a pause or a resume may name
    let name: String
    let share: UInt32 // the slot whose share of memory the cell is charged to: its own, or its spawner's
    let held: UInt64 // bytes that share holds, of every kind it counts, not pages alone
    let limit: UInt64 // bytes it may hold
    var stateName: String { Int(state) < cellStates.count ? cellStates[Int(state)] : "state \(state)" }
    var holds: [String] {
        var what: [String] = []
        if flags & 3 == 3 { what.append("holds the Display and the Input") }
        else if flags & 1 != 0 { what.append("holds the Display") }
        else if flags & 2 != 0 { what.append("holds the Input") }
        if flags & 4 != 0 { what.append("holds the Instance") }
        if flags & 8 != 0 { what.append("a client of the compositor") }
        return what
    }
    // "4.2 of 512 MiB held", and whose share when it is another slot's.
    var memory: String {
        let mib = { (b: UInt64) in String(format: "%.1f", Double(b) / 1048576) }
        return "\(mib(held)) of \(mib(limit)) MiB held" + (share == index ? "" : " by cell \(share)'s share")
    }
    var line: String {
        if state == 0 { return "cell \(index): free, the last exit \(code); \(memory)" }
        return "cell \(index): \(name), \(stateName), \(exits) exits" + (holds.isEmpty ? "" : "; " + holds.joined(separator: ", "))
            + (state == 3 ? ", exit \(code)" : "") + ", incarnation \(incarnation); " + memory
    }
}

func cells(_ c: Connection, until: UInt64 = .max) throws -> [CellInfo] {
    // STOP relies on a complete listing to establish disappearance.
    try sendRecord(c, AGENT_CELLS, [], until: until)
    var out: [CellInfo] = []
    let count = try recvDone(c, for: AGENT_CELLS, timeoutMs: 10000, until: until) { _, p in
        guard p.count == 256, u64(p[32..<40]) != 0, u32(p[4..<8]) < cellStates.count,
              out.last.map({ $0.index < u32(p[0..<4]) }) ?? true else {
            throw Failure("invalid CELL in inspection", lost: true)
        }
        out.append(CellInfo(index: u32(p[0..<4]), state: u32(p[4..<8]), code: Int64(bitPattern: u64(p[8..<16])),
                            exits: u64(p[16..<24]), flags: u64(p[24..<32]), incarnation: u64(p[32..<40]), name: cstring(p[40..<232]),
                            share: u32(p[232..<236]), held: u64(p[240..<248]), limit: u64(p[248..<256])))
    }
    guard let count else { throw Failure("cell inspection timed out or disconnected", lost: true) }
    if count < 0 { throw Failure("Bedrock refused: \(count)") }
    guard count == out.count else { throw Failure("incomplete cell inspection", lost: true) }
    return out
}

let capKinds = ["?", "Memory", "Channel", "Space", "Display", "Input", "Instance", "Cell", "virt clipboard"]

struct CapInfo { // struct sys_inspect_cap
    let slot: UInt32
    let kind: UInt32
    let rights: UInt32
    let object: UInt32
    let size: UInt64
    let mapped: UInt64
    let peer: Int64 // a Channel's: the other endpoint's object, which a capability to that end has as its object
    let loan: UInt32
    let holds: UInt32 // the capabilities naming the object: every table's, those inside messages, Bedrock's own
    var kindName: String { Int(kind) < capKinds.count ? capKinds[Int(kind)] : "kind \(kind)" }
    var line: String {
        var line = "slot \(slot): \(kindName) \(rightsName(rights)), object \(object), \(holds) " + (holds == 1 ? "capability" : "capabilities")
        if loan == 1 { line += ", lent" }
        if loan == 2 { line += ", borrowed" }
        switch kind {
        case 1: line += ", \(size) bytes" + (mapped != 0 ? ", mapped at 0x\(hex(mapped))" : "")
        case 2: line += ", \(size) waiting, the other end object \(peer)"
        case 3: line += ", \(size) blocks"
        case 7: line += ", cell \(size)"
        default: break
        }
        return line
    }
}

func caps(_ c: Connection, _ cell: UInt32) throws -> [CapInfo] {
    let (records, result) = try request(c, AGENT_CAPS, le32(cell))
    if result < 0 { throw Failure("Bedrock refused: \(result) (no such cell?)") }
    var out: [CapInfo] = []
    for r in records where r.type == AGENT_CAP && r.payload.count == 48 {
        let p = r.payload
        out.append(CapInfo(slot: u32(p[0..<4]), kind: u32(p[4..<8]), rights: u32(p[8..<12]), object: u32(p[12..<16]),
                           size: u64(p[16..<24]), mapped: u64(p[24..<32]), peer: Int64(bitPattern: u64(p[32..<40])), loan: u32(p[44..<48]), holds: u32(p[40..<44])))
    }
    return out
}

struct SpaceInfo { // struct sys_inspect_space
    let index: Int // the store's number of the space, which Bedrock's lines name it by
    let id: String // 32 hex digits
    let blocks: UInt64
    let generation: UInt64
    let flags: UInt32 // SYS_SPACE_*: 1 synced, 2 new, 4 being deleted
    let object: UInt32? // Bedrock's object of it, which a capability to it has as its object; nil while none names it
    let holds: UInt32 // the capabilities naming it, in every cell's table and inside messages
    let owner: String? // the owner's id; nil for none: what Bedrock made, and one being deleted
    var new: Bool { flags & 2 != 0 }
    var deleting: Bool { flags & 4 != 0 }
    var line: String {
        "space \(index): \(id), \(blocks) blocks, generation \(generation)" + (flags & 1 != 0 ? ", synced" : "")
            + (new ? ", new" : "") + (deleting ? ", being deleted" : "") + (owner.map { ", owned by \($0)" } ?? "")
            + (object.map { ", object \($0), \(holds) " + (holds == 1 ? "capability" : "capabilities") } ?? "")
    }
}

func spaces(_ c: Connection) throws -> [SpaceInfo] {
    let (records, result) = try request(c, AGENT_SPACES, [])
    if result < 0 { throw Failure("Bedrock refused: \(result)") }
    var out: [SpaceInfo] = []
    for r in records where r.type == AGENT_SPACE && r.payload.count == 64 {
        let p = r.payload
        let object = u32(p[40..<44])
        let owner = (u64(p[48..<56]), u64(p[56..<64]))
        out.append(SpaceInfo(index: Int(u32(p[36..<40])), id: String(format: "%016llx%016llx", u64(p[0..<8]), u64(p[8..<16])),
                             blocks: u64(p[16..<24]), generation: u64(p[24..<32]), flags: u32(p[32..<36]),
                             object: object == UInt32.max ? nil : object, holds: u32(p[44..<48]),
                             owner: owner == (0, 0) ? nil : String(format: "%016llx%016llx", owner.0, owner.1)))
    }
    return out
}

struct TreeHeader { // std.scene.host.TreeHeader; all zero before the compositor's first frame
    let frame: UInt64
    let count: UInt32
    let truncated: Bool
    let w: UInt32, h: UInt32
    let tiles: UInt32, clients: UInt32
    let pointerX: Float, pointerY: Float
    let cursorShown: Bool
    let buttons: UInt32, modifiers: UInt32
    let underCell: UInt32, underNode: UInt32
    let focusCell: UInt32, focusNode: UInt32
    let grabCell: UInt32, grabNode: UInt32
    let writeUs: UInt32
    var line: String {
        func ref(_ cell: UInt32, _ node: UInt32) -> String { node == 0 ? "none" : "cell/\(cell)/node/\(node)" }
        return "frame \(frame): \(w)x\(h), \(tiles) tiles, \(clients) clients; pointer \(units(pointerX)),\(units(pointerY))"
            + (cursorShown ? " shown" : "")
            + " over \(ref(underCell, underNode)); focus \(ref(focusCell, focusNode)); grab \(ref(grabCell, grabNode))"
            + "; buttons \(buttons), modifiers \(modifiers)" + (truncated ? "; TRUNCATED" : "")
    }
}

// A number of scene units as a person reads it: a whole one as an integer,
// another with up to two decimals, trailing zeros trimmed (53.33, 10.5).
func units(_ v: Float) -> String {
    if !v.isFinite { return "\(v)" }
    if v == v.rounded() && abs(v) < 1e9 { return "\(Int(v))" }
    var s = String(format: "%.2f", v)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s == "-0" ? "0" : s
}

let nodeKinds = ["?", "group", "box", "?", "cell", "outline", "glyph-run", "surface", "canvas"]

struct TreeNode { // std.scene.store.TreeNode: the compositor's fields, then the client's std.scene.Node
    let cell: UInt32
    let incarnation: UInt64
    let tile: UInt32 // std.scene.host.TREE_NO_TILE for a node of a client that a home does not show
    var shown: Bool { tile != 0xFFFF_FFFF }
    let id: UInt32
    let kind: UInt32
    let depth: UInt32
    let x: Float, y: Float // the origin on the display
    let w: Float, h: Float
    let visX: Float, visY: Float, visW: Float, visH: Float
    let scrollX: Float, scrollY: Float
    let bar: UInt32 // 0 a client's node; 1, 2: the scene's own scrollbar of node id, along y, x
    let radii: [Float] // box, cell, group: from the top left clockwise
    let color: UInt64
    let borderColor: UInt64
    let border: Float
    let blur: Float // box: its Gaussian's standard deviation, a shadow's; 0 for a box with an edge
    let paint: UInt32 // box, glyph run: std.scene.Paint: 0 color, 1 image, 2 effect, 3 backdrop
    let effect: UInt32 // the effect paint's std.scene.EFFECT_SHIMMER: 1 shimmer; else 0
    let backdrop: Float // the backdrop paint's blur, its Gaussian's standard deviation: source[0]
    let flags: UInt32
    let shows: UInt32 // a cell node's: the cell whose client's picture the home shows there
    let text: String // what a glyph run says: empty for one that says nothing
    let glyphs: [String] // a glyph run's placements: each glyph's ID and baseline origin in 26.6 units
    var kindName: String {
        if bar != 0 { return bar == 1 ? "scrollbar" : "scrollbar-x" }
        return Int(kind) < nodeKinds.count ? nodeKinds[Int(kind)] : "kind \(kind)"
    }
    var flagNames: [String] {
        var f: [String] = []
        if flags & 1 != 0 { f.append("input") }
        if flags & 2 != 0 { f.append("scroll") }
        if flags & 4 != 0 { f.append("dim") }
        if kind == 1 && flags & 0x80 != 0 { f.append("selectable") }
        if kind == 2 && flags & 0x80 != 0 { f.append("field-selection") }
        return f
    }
    // A group's opacity, the alpha of its color, where it says it has one (std.scene.NODE_OPACITY), as the
    // compositor takes it: above 1, an infinity too, is 1, and under 0 or no number is 0.
    var opacityText: String {
        if kind != 1 || flags & 0x40 == 0 { return "" }
        let alpha = Float(Float16(bitPattern: UInt16(truncatingIfNeeded: color >> 48)))
        return " opacity \(units(alpha > 0 ? min(alpha, 1) : 0))"
    }
    var radiusText: String {
        if radii.allSatisfy({ $0 == 0 }) { return "" }
        if radii.allSatisfy({ $0 == radii[0] }) { return " radius \(units(radii[0]))" }
        return " radii " + radii.map(units).joined(separator: ",")
    }
    // The node's text between quotes, as its line ends: the bytes are the cell's own choice, and a glyph
    // run's are drawn nowhere, so a quote, a backslash, every control character and every character
    // that shows nothing by default are escaped, and the text is one string on its node's line whatever
    // it holds: no line of the tree is a cell's to forge, no escape sequence reaches a terminal, and
    // what Unicode says is not shown is spelled out for its reader.
    var quoted: String {
        var out = "\""
        for u in text.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                // C0, DEL and C1, the two separators a reader may take for a line's end, and what shows
                // nothing itself: the format characters, among them those that turn the direction of what
                // a terminal shows after them, the zero-width ones and the joiner between emoji, and the
                // rest of Default_Ignorable_Code_Point, the variation selectors, fillers and tags, of
                // which the 256 selectors alone could carry any bytes past a reader.
                if u.value < 0x20 || (u.value >= 0x7F && u.value < 0xA0) || u.value == 0x2028 || u.value == 0x2029
                    || u.properties.generalCategory == .format || u.properties.isDefaultIgnorableCodePoint {
                    out += "\\u{" + String(u.value, radix: 16) + "}"
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }
    // A glyph run is the text it says, as the UI kit's first run of a row says the row, or else how many
    // glyphs it has; with withGlyphs, each run's glyphs and where they are, before what it says.
    func line(glyphs withGlyphs: Bool) -> String {
        var line = String(repeating: "  ", count: Int(depth)) + "cell/\(cell)/node/\(id) \(kindName) at \(units(x)),\(units(y))"
        if w != 0 || h != 0 { line += " \(units(w))x\(units(h))" }
        line += visW != 0 && visH != 0 ? " visible \(units(visX)),\(units(visY)) \(units(visW))x\(units(visH))"
            : shown ? " not visible" : " not shown"
        if (kind == 2 && paint != 1) || kind == 5 || kind == 6 { line += " color \(String(format: "%016llx", color))" }
        if kind == 2 && paint == 1 { line += " image" }
        // What an effect makes of the color before it: the catalog's entry by its name, one this reader does not know by its number.
        if (kind == 2 || kind == 6) && paint == 2 { line += effect == 1 ? " effect shimmer" : " effect \(effect)" }
        // What is under the box, blurred, with the color before it over that.
        if kind == 2 && paint == 3 { line += " backdrop \(units(backdrop))" }
        if kind == 1 || kind == 2 || kind == 4 { line += radiusText }
        line += opacityText
        if kind == 2 && border != 0 { line += " border \(units(border)) \(String(format: "%016llx", borderColor))" }
        if kind == 2 && blur != 0 { line += " blur \(units(blur))" }
        if kind == 1 && (scrollX != 0 || scrollY != 0) { line += " scroll \(units(scrollX)),\(units(scrollY))" }
        if kind == 6 && withGlyphs { line += " " + glyphs.joined(separator: " ") }
        if kind == 6 && !text.isEmpty { line += " " + quoted }
        if kind == 6 && text.isEmpty && !withGlyphs { line += " \(glyphs.count) glyph\(glyphs.count == 1 ? "" : "s")" }
        if kind == 4 { line += " shows cell \(shows)" }
        if !flagNames.isEmpty { line += " [" + flagNames.joined(separator: " ") + "]" }
        return line
    }
}

struct Tree {
    let header: TreeHeader
    let nodes: [TreeNode]
    let count: Int64 // DONE's result
    let us: UInt64 // the request's round trip, records parsed
    func lines(glyphs: Bool = false) -> [String] {
        [header.line] + nodes.map { $0.line(glyphs: glyphs) } + ["garden: \(count) nodes in \(us) us; the compositor wrote it in \(header.writeUs) us"]
    }
}

// One std.scene.store.TreeNode record of 504 bytes: the compositor's fields,
// the client's 192-byte std.scene.Node at 48 and its payload at 240.
func treeNode(_ p: [UInt8]) throws -> TreeNode {
    guard p.count == 504 else { throw Failure("unsupported tree node of \(p.count) bytes (expected 504)") }
    // std.scene.Node at 48: id 0, kind 8, x 16, y 20, w 24, h 28, radii 32, color 48, border_color 56,
    // border 64, paint 68, flags 112, text_size 124, cell 128, said_size 168, blur 172
    let n = 48
    let kind = u32(p[(n + 8)..<(n + 12)])
    let textSize = Int(u32(p[(n + 124)..<(n + 128)]))
    let saidSize = Int(u32(p[(n + 168)..<(n + 172)]))
    let description: String
    var glyphs: [String] = []
    if kind == 6 {
        let indexed = u32(p[(n + 112)..<(n + 116)]) & 0x80 != 0
        let strideSize = indexed ? 13 : 12
        guard textSize <= 256, textSize > 0, saidSize <= textSize, indexed || saidSize < textSize,
              (textSize - saidSize) % strideSize == 0 else { throw Failure("invalid glyph-run size") }
        let count = (textSize - saidSize) / strideSize
        // The placements, then the said_size bytes the run says (std.scene).
        glyphs = stride(from: 240, to: 240 + count * 12, by: 12).map { i in
            "\(u32(p[i..<i+4]))@\(i32(p[i+4..<i+8])),\(i32(p[i+8..<i+12]))"
        }
        description = String(decoding: p[(240 + textSize - saidSize)..<(240 + textSize)], as: UTF8.self)
    } else {
        guard textSize == 0, saidSize == 0 else { throw Failure("unexpected scene payload") }
        description = ""
    }
    return TreeNode(cell: u32(p[0..<4]), incarnation: u64(p[496..<504]), tile: u32(p[4..<8]), id: u32(p[n..<(n + 4)]), kind: kind,
                    depth: u32(p[32..<36]), x: f32(p[8..<12]), y: f32(p[12..<16]),
                    w: f32(p[(n + 24)..<(n + 28)]), h: f32(p[(n + 28)..<(n + 32)]),
                    visX: f32(p[16..<20]), visY: f32(p[20..<24]), visW: f32(p[24..<28]), visH: f32(p[28..<32]),
                    scrollX: f32(p[36..<40]), scrollY: f32(p[40..<44]), bar: u32(p[44..<48]),
                    radii: (0..<4).map { f32(p[(n + 32 + 4 * $0)..<(n + 36 + 4 * $0)]) },
                    color: u64(p[(n + 48)..<(n + 56)]), borderColor: u64(p[(n + 56)..<(n + 64)]),
                    border: f32(p[(n + 64)..<(n + 68)]), blur: f32(p[(n + 172)..<(n + 176)]), paint: u32(p[(n + 68)..<(n + 72)]),
                    effect: u32(p[(n + 176)..<(n + 180)]), backdrop: f32(p[(n + 72)..<(n + 76)]),
                    flags: u32(p[(n + 112)..<(n + 116)]), shows: u32(p[(n + 128)..<(n + 132)]), text: description,
                    glyphs: glyphs)
}

func tree(_ c: Connection) throws -> Tree {
    let start = DispatchTime.now().uptimeNanoseconds
    // SYS_E_FULL: the gateway's three reads, microseconds apart, all met
    // a write of the compositor's, which takes tens to hundreds of
    // microseconds and comes once a frame (src/sys/gateway/inspect.g, snap).
    // The tree is asked for again 2 ms later, when that write is over, for
    // half a second at most.
    let deadline = start + 500_000_000
    var (records, result) = try request(c, AGENT_TREE, [])
    while result == SYS_E_FULL && DispatchTime.now().uptimeNanoseconds < deadline { // Bound: half a second
        usleep(2000)
        (records, result) = try request(c, AGENT_TREE, [])
    }
    if result == -1 { throw Failure("no compositor: the tree object needs a display owner and gateway=") }
    if result == SYS_E_FULL { throw Failure("the compositor's tree was being written each time it was asked for, for half a second (-5): the compositor is stuck in a write or writing without rest") }
    if result < 0 { throw Failure("Bedrock refused: \(result)") }
    guard let h = records.first(where: { $0.type == AGENT_TREE_HEADER })?.payload, h.count == 128 else { throw Failure("no tree header") }
    let header = TreeHeader(frame: u64(h[0..<8]), count: u32(h[8..<12]), truncated: u32(h[12..<16]) != 0, w: u32(h[16..<20]), h: u32(h[20..<24]),
                            tiles: u32(h[24..<28]), clients: u32(h[28..<32]), pointerX: f32(h[32..<36]), pointerY: f32(h[36..<40]),
                            cursorShown: u32(h[40..<44]) != 0, buttons: u32(h[44..<48]), modifiers: u32(h[48..<52]),
                            underCell: u32(h[52..<56]), underNode: u32(h[56..<60]), focusCell: u32(h[60..<64]), focusNode: u32(h[64..<68]),
                            grabCell: u32(h[68..<72]), grabNode: u32(h[72..<76]), writeUs: u32(h[76..<80]))
    var nodes: [TreeNode] = []
    for r in records where r.type == AGENT_NODE { nodes.append(try treeNode(r.payload)) }
    guard nodes.count == result, nodes.count == header.count else { throw Failure("tree node count differs from the reported count") }
    return Tree(header: header, nodes: nodes, count: result, us: (DispatchTime.now().uptimeNanoseconds - start) / 1000)
}

// ---- The boot space (docs/store.md, "The boot space", cell/agent.h) ---------

let slotNames = ["current", "good", "trial"]

struct RootInfo { // struct agent_root: a slot without its binaries
    let slot: Int
    let booted: Bool // marks the running build
    let isRoot: Bool // its header says it holds a root
    let otherVersion: UInt32? // a slot of another version than this Bedrock's, which it does not boot
    let attempts: UInt32
    let root: String, bedrock: String, initBinary: String // hashes
    let bedrockSize: UInt64, initSize: UInt64
    let sourceRoot: Bool
    let header: ArraySlice<UInt8>
    let words: String // the line
    var name: String { slot < slotNames.count ? slotNames[slot] : "slot \(slot)" }
    var binding: ArraySlice<UInt8> { header.dropFirst(140).prefix(32) }
    var lines: [String] {
        let mark = booted ? (sourceRoot ? " (running)" : " (booted from it)") : ""
        if let v = otherVersion { return ["\(name): version \(v), not a root" + mark] }
        if !isRoot { return ["\(name): empty" + mark] }
        return ["\(name): root \(root), attempts \(attempts)" + mark,
                "  bedrock \(bedrock), \(bedrockSize) bytes; init \(initBinary), \(initSize) bytes",
                sourceRoot ? "  G root code and binary: \(words)\n  build \(hashHex(binding))" : "  line: \(words)"]
    }
}

func parseRoot(_ p: [UInt8]) throws -> RootInfo {
    if p.count != 1288 { throw Failure("a ROOT of \(p.count) bytes") }
    let h = p[8...] // the slot's header, struct sys_boot_slot
    let magic = u64(h[8..<16]), version = u32(h[16..<20]), state = u32(h[20..<24])
    let slotMagic: UInt64 = 0x544F4C534E445247, slotVersion: UInt32 = 2 // GRDNSLOT, SYS_BOOT_SLOT_VERSION
    let lineLen = min(Int(u32(h[28..<32])), BOOT_LINE_MAX - 1)
    let sourceRoot = (3...5).contains(version) // SYS_BOOT_SLOT_SOURCE to _APPROVED
    return RootInfo(slot: Int(u32(p[0..<4])), booted: u32(p[4..<8]) != 0,
                    isRoot: magic == slotMagic && (version == slotVersion || sourceRoot) && state == 1,
                    otherVersion: magic == slotMagic && version != slotVersion && !sourceRoot ? version : nil,
                    attempts: u32(h[24..<28]),
                    root: hashHex(h[48..<80]), bedrock: hashHex(h[80..<112]), initBinary: hashHex(h[112..<144]),
                    bedrockSize: u64(h[32..<40]), initSize: u64(h[40..<48]),
                    sourceRoot: sourceRoot, header: h,
                    words: sourceRoot ? hashHex(h[264..<296]) + " " + hashHex(h[296..<328]) : String(decoding: h[264..<(264 + lineLen)], as: UTF8.self))
}

// A hash, or a file whose binary is pushed first: its hash.
func hashOrPush(_ c: Connection, _ x: String) throws -> String {
    if x.utf8.count == 64, (try? parseHash(x)) != nil { return x.lowercased() }
    return try push(c, binary: x).hash
}

struct StageResult {
    let trial: RootInfo
    let us: UInt64
}

// A request to init, asked again for a minute while it answers BUSY. It has
// a program built for a cell then, and takes nothing of any other request.
private func patientRequest(_ c: Connection, _ type: UInt32, _ payload: [UInt8]) throws -> (records: [(type: UInt32, payload: [UInt8])], result: Int64) {
    let until = portNow() + 60_000_000_000
    while true {
        let answer = try request(c, type, payload)
        if answer.result != SYS_E_BUSY || portNow() >= until { return answer }
        usleep(100_000)
    }
}

// A root into the trial slot: Bedrock's and init's binaries and the roles'
// (compositor, gateway, replicator, source, gpu, home; the gateway required), each a
// hash in the cache or a file pushed first. The line is the roles in that
// order, apps/init.c's root_keys.
func stage(_ c: Connection, bedrock: String, initBinary: String, roles: [(key: String, binary: String)]) throws -> StageResult {
    let bedrockHash = try parseHash(try hashOrPush(c, bedrock))
    let initHash = try parseHash(try hashOrPush(c, initBinary))
    var words: [String] = []
    for r in roles { words.append("\(r.key)=" + (try hashOrPush(c, r.binary))) }
    let line = Array(words.joined(separator: " ").utf8)
    if line.count >= BOOT_LINE_MAX { throw Failure("the line is \(line.count) bytes, more than \(BOOT_LINE_MAX - 1)") }
    let start = DispatchTime.now().uptimeNanoseconds
    let (records, result) = try patientRequest(c, AGENT_STAGE, bedrockHash + initHash + line + [UInt8](repeating: 0, count: BOOT_LINE_MAX - line.count))
    let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
    switch result {
    case INIT_E_NOBINARY: throw Failure("the binary cache lacks a binary the root names: push it first")
    case INIT_E_TOOBIG: throw Failure("a binary is larger than its region of a slot: 1,044,480 bytes for Bedrock, 1 MiB for init")
    case KV_E_CORRUPT: throw Failure("the binary cache's entry for a binary the root names is not that binary, and was deleted: push it again")
    case SYS_E_INVALID:
        throw Failure("the stage was refused (-1): a bad line, no gateway, a display owner without gpu=<x>")
    case ..<0: throw Failure("the stage was refused: \(result)")
    default: break
    }
    guard let p = records.first(where: { $0.type == AGENT_ROOT })?.payload else { throw Failure("no ROOT for the stage") }
    return StageResult(trial: try parseRoot(p), us: us)
}

func roots(_ c: Connection) throws -> [RootInfo] { try bootState(c).slots }

func bootState(_ c: Connection) throws -> (slots: [RootInfo], installation: [UInt8], proposal: String?) {
    let (records, result) = try request(c, AGENT_ROOTS, [])
    if result < 0 { throw Failure("the roots were refused: \(result)", busy: result == SYS_E_BUSY) }
    let slots = try records.filter { $0.type == AGENT_ROOT }.map { try parseRoot($0.payload) }
    let info = records.first { $0.type == AGENT_INSTALLATION }?.payload ?? []
    guard info.isEmpty || info.count == 48 else { throw Failure("invalid installation record") }
    let commit = info.dropFirst(16)
    return (slots, Array(info.prefix(16)), commit.allSatisfy { $0 == 0 } ? nil : hashHex(commit))
}

// ROOTS within the time, or nil: a request whose answer may never come,
// since it may reach an init that is halting.
func rootsWithin(_ c: Connection, timeoutMs: Int) throws -> [RootInfo]? {
    try sendRecord(c, AGENT_ROOTS, [])
    let deadline = portNow() + UInt64(timeoutMs) * 1_000_000
    var list: [RootInfo] = []
    while true {
        let now = portNow()
        if now >= deadline { return nil }
        guard let r = try recvRecord(c, timeoutMs: Int((deadline - now) / 1_000_000) + 1) else { return nil }
        switch r.type {
        case AGENT_ROOT: list.append(try parseRoot(r.payload))
        case AGENT_DONE:
            let p = r.payload
            guard p.count == 16, u32(p[0..<4]) == AGENT_ROOTS, u64(p[8..<16]) == 3, list.count == 3 else { return nil }
            return list
        case AGENT_ERROR: return nil
        default: break // a late answer to a request of the life before
        }
    }
}

func good(_ c: Connection) throws {
    try sendRecord(c, AGENT_GOOD, [])
    guard let result = try recvDone(c, timeoutMs: 5000) else { throw unanswered(c, "GOOD", 5) }
    if result == SYS_E_INVALID { throw Failure("GOOD was refused (-1): the instance was not booted from current") }
    if result < 0 { throw Failure("GOOD was refused: \(result)", busy: result == SYS_E_BUSY) }
}

struct ActivateResult {
    let connection: Connection // the one the restarted instance answered on
    let roots: [RootInfo]
    let fellBack: Bool // good's root runs, the activated one still in current
    let ms: UInt64 // ACTIVATE to the restarted instance's roots

    // What happened when it fell back: current had its attempts, or Bedrock could
    // not count one (no room in the store) and never booted it.
    func fellBackLine(_ name: String, _ want: String) -> String {
        let why = roots[0].attempts >= 2
            ? "the root \(want) failed twice"
            : "the root \(want) was not booted (Bedrock's console says why)"
        return "\(why), and \(name) runs good's root \(roots[1].root) after \(ms) ms"
    }
}

enum Activation {
    case sent(String) // a hash-only gateway restarted or timed out before DONE
    case committed(String) // a G root confirms itself; the old connection is closed
    case restarted(ActivateResult)
}

func activate(_ c: Connection, root: String) throws -> Activation {
    let hash = try parseHash(root)
    let digest = hashHex(hash[...])
    do {
        let slots = try roots(c)
        if slots.contains(where: { $0.isRoot && $0.sourceRoot && ($0.root == digest || hashHex($0.binding) == digest) }) {
            let outcome = try activateSource(c, hash: hash, digest: digest)
            close(c.fd)
            return outcome
        }
    } catch let e as Failure where e.lost {
        close(c.fd)
        throw e
    }
    return .restarted(try activatePackaged(c, hash: hash, want: digest))
}

private func activateSource(_ c: Connection, hash: [UInt8], digest: String) throws -> Activation {
    let acknowledged = hash + le32(1) // INIT_ACTIVATE_ACK
    try sendRecord(c, AGENT_ACTIVATE, acknowledged)
    let result: Int64?
    do {
        result = try recvDone(c, for: AGENT_ACTIVATE, timeoutMs: 30000)
    } catch let e as Failure where e.refused(AGENT_ACTIVATE, size: UInt32(acknowledged.count), reason: AGENT_E_SIZE) {
        // A stored gateway can list a G slot through today's init but accept
        // only the hash. Its size refusal precedes any request to init.
        try sendRecord(c, AGENT_ACTIVATE, hash)
        do {
            if let reply = try recvDone(c, for: AGENT_ACTIVATE, timeoutMs: 30000) {
                if reply != 0 { throw Failure("source root activation refused (\(reply))") }
                return .committed(digest)
            }
        } catch let e as Failure where e.refused(AGENT_ACTIVATE, size: 0, reason: AGENT_E_CLOSED)
            || e.refused(AGENT_ACTIVATE, size: 0, reason: AGENT_E_LATE) {
            // Restart can take the old gateway down before its DONE arrives.
        }
        return .sent(digest)
    }
    guard let result else { throw unanswered(c, "the activation of \(digest)", 30) }
    if result == INIT_E_UNTAGGED { throw Failure("this build was not prepared on this installation. Stage it again") }
    if result == INIT_E_BUILDS { throw Failure("two builds of \(digest) are staged. Activate one by the build hash that garden roots shows") }
    if result != 0 { throw Failure("source root activation refused (\(result))") }
    do { try sendRecord(c, AGENT_ACTIVATE, []) }
    catch { throw Failure("committed \(digest), but the restart receipt could not be sent", lost: true) }
    return .committed(digest)
}

// ACTIVATE, then the restarted instance: pings until a gateway answers and
// asks it for the roots, until it says it was booted from current with
// this root, or from good. Bytes sent as the restart begins are lost, and
// an answer may come from the life before, which never answers ROOTS once
// init has asked to halt: so every step retries, for 60 seconds, unless
// vzrun ended meanwhile. Then GOOD when it came up from current. A root
// good holds already is not on trial: Bedrock counts no attempt for it and
// there is nothing to declare. A Failure that is not lost leaves c open
// and the caller's; a lost one leaves none.
private func activatePackaged(_ c: Connection, hash: [UInt8], want: String) throws -> ActivateResult {
    let start = DispatchTime.now().uptimeNanoseconds
    do {
        try sendRecord(c, AGENT_ACTIVATE, hash)
    } catch let e as Failure where e.lost {
        close(c.fd) // a lost one leaves none
        throw e
    }
    // A restart can close the stream before DONE. The bridge's close error
    // ends this wait immediately and the new gateway's ROOTS decide below.
    if let result = try? recvDone(c, for: AGENT_ACTIVATE, timeoutMs: 1000) {
        if result == INIT_E_NOBINARY { throw Failure("no slot holds the root \(want): garden stage it first") }
        if result < 0 { throw Failure("the activation was refused: \(result)") }
    }
    var conn: Connection? = c
    var away = "" // why the last connection to another machine failed
    var made = false // conn is one made here, c closed: a descriptor's number says nothing, being reused
    while DispatchTime.now().uptimeNanoseconds - start < 60_000_000_000 {
        // vzrun ended: a VM that powered off where it would restart, as Bedrock
        // does when vzrun did not give the GPU ring back in time (docs/m7.md
        // 4), comes up from nothing; Bedrock's lines say why.
        // By itself vzrun removes its pid file as it exits: no file is no vzrun.
        if conn == nil, c.instance.host == nil, readPid(c.instance).map({ !alive($0) }) ?? standalone {
            throw Failure("\(c.instance.name)'s vzrun ended before it came up from the root \(want); the console:\n  "
                + consoleTail(c.instance, 20).joined(separator: "\n  "), lost: true)
        }
        if conn == nil {
            do {
                if let fd = try connectSocket(c.instance) {
                    conn = Connection(instance: c.instance, fd: fd)
                    made = true
                }
            } catch let e as Failure where c.instance.host != nil { away = "; " + e.message } // the next turn asks again
        }
        if let cc = conn {
            do {
                if try ping(cc, timeoutMs: 500) != nil, let list = try rootsWithin(cc, timeoutMs: 2000) {
                    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    if list[0].booted && list[0].isRoot && list[0].root == want {
                        if list[1].isRoot && list[1].root == want {
                            return ActivateResult(connection: cc, roots: list, fellBack: false, ms: ms)
                        }
                        if list[0].attempts >= 1 {
                            try good(cc)
                            return ActivateResult(connection: cc, roots: try roots(cc), fellBack: false, ms: ms)
                        }
                    }
                    // From good with this root still in current: it had its attempts. Any
                    // other answer is of a life the activation did not make (a refusal
                    // whose DONE came late): the loop goes on, to the timeout.
                    if list[1].booted && list[0].isRoot && list[0].root == want {
                        return ActivateResult(connection: cc, roots: list, fellBack: true, ms: ms)
                    }
                }
            } catch let e as Failure where e.lost {
                close(cc.fd) // vzrun closed it: a new one next turn
                conn = nil
            } catch let e as Failure where e.busy {
                // A Home that has just started has its programs built, and init
                // answers nothing else meanwhile.
            } catch let e as Failure where made {
                close(cc.fd) // a refusal on a connection made here: the caller has none to keep
                throw Failure(e.message, lost: true)
            }
        }
        usleep(100_000)
    }
    if let cc = conn { close(cc.fd) }
    throw Failure("\(c.instance.name) did not come up from the root \(want), nor from good, within 60 s\(away); the console:\n  "
        + consoleTail(c.instance, 20).joined(separator: "\n  "), lost: true)
}

// ---- Cells at run time (docs/m6.md 5) -------------------------------------

// ---- The binary cache (docs/source.md 9, cell/init.h) ------------------------

// A hash as garden writes it: 64 hexadecimal digits, whole.
func hashHex(_ h: ArraySlice<UInt8>) -> String { h.map { String(format: "%02x", $0) }.joined() }

private let base58Alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

// Home copies the full base58 hash, with one '1' for each leading zero byte.
func hashBase58(_ hash: [UInt8]) -> String {
    let zeros = hash.prefix(while: { $0 == 0 }).count
    var digits: [Int] = [] // least significant first
    for byte in hash.dropFirst(zeros) {
        var carry = Int(byte)
        for i in digits.indices {
            carry += digits[i] * 256
            digits[i] = carry % 58
            carry /= 58
        }
        while carry > 0 {
            digits.append(carry % 58)
            carry /= 58
        }
    }
    return String(repeating: "1", count: zeros) + String(decoding: digits.reversed().map { base58Alphabet[$0] }, as: UTF8.self)
}

// Accept the CLI and Home spellings only when they name exactly 32 bytes.
func bootSourceHash(_ word: String) -> String? {
    let digits = word.utf8
    if digits.count == 64 { return (try? parseHash(word)).map { hashHex($0[...]) } }
    guard (32...44).contains(digits.count) else { return nil }
    var bytes = [UInt8](repeating: 0, count: 32)
    for digit in digits {
        guard var carry = base58Alphabet.firstIndex(of: digit) else { return nil }
        for i in bytes.indices.reversed() {
            carry += Int(bytes[i]) * 58
            bytes[i] = UInt8(truncatingIfNeeded: carry)
            carry >>= 8
        }
        guard carry == 0 else { return nil }
    }
    guard bytes.prefix(while: { $0 == 0 }).count == digits.prefix(while: { $0 == base58Alphabet[0] }).count else { return nil }
    return hashHex(bytes[...])
}

// Exactly 64 characters, each 0-9, a-f or A-F; anything else is refused.
func parseHash(_ s: String) throws -> [UInt8] {
    func digit(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48 // 0-9
        case 97...102: return c - 87 // a-f
        case 65...70: return c - 55 // A-F
        default: return nil
        }
    }
    let digits = Array(s.utf8)
    guard digits.count == 64 else { throw Failure("\(s): a hash is 64 hexadecimal digits, written whole") }
    var out: [UInt8] = []
    for i in stride(from: 0, to: 64, by: 2) {
        guard let hi = digit(digits[i]), let lo = digit(digits[i + 1]) else {
            throw Failure("\(s): a hash is 64 hexadecimal digits, 0-9 and a-f")
        }
        out.append(hi << 4 | lo)
    }
    return out
}

struct PushResult {
    let hash: String
    let bytes: Int
    let stored: Bool // false: the cache held it, and nothing was stored
    let us: UInt64 // the first piece's send to the last one's DONE
    var line: String { "\(hash), \(bytes) bytes, " + (stored ? "stored" : "held already: nothing stored") + ", in \(us) us" }
}

// The binary's bytes into the instance's cache, named by their SHA-256. The
// file is read on the Mac, so it may be anywhere; a relative path is the
// repository's.
func push(_ c: Connection, binary: String) throws -> PushResult {
    guard let data = FileManager.default.contents(atPath: binary), !data.isEmpty else { throw Failure("\(binary): cannot read the binary") }
    let bytes = [UInt8](data)
    if bytes.count > CACHE_BINARY_MAX {
        throw Failure("\(binary) has \(bytes.count) bytes, exceeding the startup RAM limit of \(CACHE_BINARY_MAX) bytes for a binary")
    }
    let piece = AGENT_RECORD_MAX - 16
    let start = DispatchTime.now().uptimeNanoseconds
    var at = 0
    while true {
        let end = min(at + piece, bytes.count)
        let (records, result) = try patientRequest(c, AGENT_PUSH, le64(UInt64(bytes.count)) + le64(UInt64(at)) + bytes[at..<end])
        switch result {
        case INIT_E_TOOBIG: throw Failure("the running instance rejected \(binary) because \(bytes.count) bytes exceed its binary size limit")
        case SYS_E_FULL: throw Failure("the binary cache is at its cap with nothing to collect, or the store has no room for the bytes, so \(binary) has no room: garden unpin binaries, then garden collect")
        case SYS_E_INVALID: throw Failure("the push was refused (-1): a piece init does not take, as when another push began before this one ended, or " + collectionRefused)
        case ..<0: throw Failure("the push was refused: \(result)")
        case AGENT_PUSH_MORE where end < bytes.count:
            at = end
            continue
        case 0 where end == bytes.count, 1 where end == bytes.count: break
        default: throw Failure("the push of \(binary) was answered \(result) at byte \(end) of \(bytes.count)")
        }
        let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
        guard let m = records.first(where: { $0.type == AGENT_BINARY })?.payload, m.count == 48 else { throw Failure("no BINARY for the push") }
        return PushResult(hash: hashHex(m[0..<32]), bytes: bytes.count, stored: result == 0, us: us)
    }
}

struct StartResult {
    let cell: UInt32
    let hash: String
    let incarnation: UInt64
    let label: String
    let us: UInt64
    let unsaved: String // what the Garden says of a program it could not save whole
    var lines: [String] { ["cell \(cell) runs \(label), in \(us) us"] + (unsaved.isEmpty ? [] : [unsaved]) }
}

// A slot's share of memory as a start names it, of its cells' RAM, their
// Memory objects and their capability tables together: whole blocks of
// 2 MiB, up to RAM's 511 GiB (cell/sys.h, SYS_CELL_RAM_SIZE), which Bedrock
// checks too.
let ramShareRule = "a share of memory is a number of MiB, a multiple of 2 from 2 to 523264"
func ramShareValid(_ mib: UInt32) -> Bool { mib >= 2 && mib % 2 == 0 && mib <= 523264 }

// A literal digest can start on a boot without source. Names select the code
// hash at main, or the content hash of a C binary leaf.
func startHash(_ c: Connection, _ program: String) throws -> [UInt8] {
    if let digest = try? parseHash(program) { return digest }
    return try entryHashes(c, program, at: "main").code
}

func entryHashes(_ c: Connection, _ program: String, at revision: String) throws -> (source: [UInt8], code: [UInt8]) {
    var out: [UInt8] = [], err: [UInt8] = []
    let status = try sourceRequest(c, SourceRequest(kind: SOURCE_HASH, at: revision, name: program),
                                   out: { out += $0 }, err: { err += $0 })
    if status != 0 {
        throw Failure("\(program) at \(revision): " + sourceReason(c, status, err))
    }
    let fields = String(decoding: out, as: UTF8.self).split(whereSeparator: { $0.isWhitespace })
    guard fields.count == 3, fields[2] == program, let hash = try? parseHash(String(fields[1])) else {
        throw Failure("\(program) at \(revision) has no program hash")
    }
    return (try parseHash(String(fields[0])), hash)
}

// Init replaces the cell at label and, after wiring, pins the program that it saved there.
func start(_ c: Connection, hash program: String, label: String, client: Bool, discard: Bool, clipboard: Bool = false, vault: Bool = false, ramMiB: UInt32 = 0, selection: SourceRequest? = nil, watch: Bool = false) throws -> StartResult {
    let h = selection == nil ? try startHash(c, program) : [UInt8](repeating: 0, count: 32)
    let hash = selection == nil ? hashHex(h[...]) : program
    var linked: String?
    let labelBytes = Array(label.utf8)
    if labelBytes.isEmpty || labelBytes.count >= BOOT_PATH_MAX || labelBytes.contains(0) {
        throw Failure("\(label): a label is 1 to \(BOOT_PATH_MAX - 1) bytes")
    }
    let flags = (client ? CELL_CLIENT : 0) | (discard ? CELL_DISCARD : 0) | (clipboard ? 8 : 0) | (vault ? 16 : 0) | (watch ? 64 : 0)
    var payload = h + le32(flags) + le32(ramMiB) + labelBytes + [UInt8](repeating: 0, count: BOOT_PATH_MAX - labelBytes.count)
    if let selection { payload += try sourcePayload(selection) }
    let start = DispatchTime.now().uptimeNanoseconds
    var started: (cell: UInt32, incarnation: UInt64)?
    try sendRecord(c, AGENT_START, payload)
    // Up to eight pending boot-catalog entries and the direct binary may each wait 10 s for pins.
    var diagnostic: [UInt8] = [], unsaved: [UInt8] = []
    guard let result = try recvDone(c, for: AGENT_START, timeoutMs: 270000, onRecord: { type, bytes in
        if type == AGENT_SOURCE_OUT {
            guard selection != nil, linked == nil, bytes.count == 32 else { throw Failure("invalid linked app hash", lost: true) }
            linked = hashHex(bytes[...])
        } else if type == AGENT_SOURCE_ERR {
            if started == nil { diagnostic += bytes } else { unsaved += bytes }
        } else {
            guard started == nil, bytes.count == 16, u32(bytes[4..<8]) == 0, u64(bytes[8..<16]) != 0 else {
                throw Failure("invalid STARTED target", lost: true)
            }
            let cell = u32(bytes[0..<4]), incarnation = u64(bytes[8..<16])
            started = (cell, incarnation)
        }
    }) else { throw unanswered(c, "the start", 270) }
    let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
    let reason = String(decoding: diagnostic, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    switch result {
    case ..<0 where !reason.isEmpty: throw Failure("\(hash): \(reason)")
    case -2: throw Failure("\(hash): the program requires a different Bedrock binary")
    case -38: throw Failure("retirement pending (-38), unlock the vault and retry")
    case _ where selection != nil && linked == nil && (result == SYS_E_INVALID || result == -8):
        throw Failure(sourceRefusal(c, result))
    case -36: throw Failure("\(hash): no kept build, and nothing here can make one: this boot is not a verified installation, its Source is not the one its image names, or its installation has no compiler")
    case -37: throw Failure("\(hash): checked build failed verification")
    case INIT_E_INCOMPLETE: throw Failure("\(label) is saved, but a part of it is missing or damaged, so it was not started. garden console says what. For a binary or a runtime garden push the same bytes. Anything else, a damaged record too, needs a new save: garden run the program, or garden start it by name")
    case INIT_E_TOOBIG: throw Failure("\(hash): the program's built binary is larger than the 16,777,184 bytes a build gives init")
    case INIT_E_NOBINARY: throw Failure("the binary cache holds no binary \(hash): garden push it first")
    case SYS_E_FULL: throw Failure("\(hash): the start was refused (-5): no free cell slot, label pin or requested service port, the starts waiting for a slot at their limit, all 16 binary objects in use by live cells and cells they spawned, or a binary whose static data the machine's memory or the slot's share of memory does not hold")
    case KV_E_CORRUPT: throw Failure("corrupt cache entry for \(hash) deleted; retry the code start or push the binary again")
    case SYS_E_BUSY where selection != nil && linked == nil: throw Failure("a source build is already in progress")
    case SYS_E_BUSY: throw Failure("the start was refused (-7). Retry after desktop recovery or a replication write finishes. If the console reports a live writer for \(label), use garden cells to find it before starting another writer.")
    case -35: throw Failure("the start was refused: required executable resources could not be verified")
    case ..<0: throw Failure("the start was refused: \(result) (a client without a compositor, a bad label, a label with #, a label a system cell runs under, a share of memory that is not whole blocks of 2 MiB or more than 523,264 MiB, or a binary with incompatible flags, ISA or runtime digest, is -1)")
    default:
        guard let started = started, Int64(started.cell) == result else { throw Failure("START target missing or disagrees with DONE", lost: true) }
        guard selection == nil || linked != nil else { throw Failure("missing linked app hash", lost: true) }
        return StartResult(cell: started.cell, hash: linked ?? hash, incarnation: started.incarnation, label: label, us: us,
                           unsaved: String(decoding: unsaved, as: UTF8.self))
    }
}

func pinPayloadName(_ name: String) throws -> [UInt8] {
    let b = Array(name.utf8)
    if b.isEmpty || b.count > PIN_NAME_MAX || b.contains(0) { throw Failure("\(name): a pin's name is 1 to \(PIN_NAME_MAX) bytes") }
    return b
}

func pin(_ c: Connection, name: String, hash: String) throws {
    let b = try pinPayloadName(name)
    try sendRecord(c, AGENT_PIN, try parseHash(hash) + b + [UInt8](repeating: 0, count: 248 - b.count))
    guard let result = try recvDone(c, timeoutMs: 5000) else { throw unanswered(c, "the pin", 5) }
    if result == SYS_E_FULL { throw Failure("the pin was refused (-5): 64 pins already, or the binary cache at its cap with nothing to collect: garden unpin binaries, then garden collect") }
    if result == SYS_E_INVALID { throw Failure("the pin was refused (-1): a name init does not take, or " + collectionRefused) }
    if result < 0 { throw Failure("the pin was refused: \(result)") }
}

func unpin(_ c: Connection, name: String) throws {
    try sendRecord(c, AGENT_UNPIN, try pinPayloadName(name))
    guard let result = try recvDone(c, timeoutMs: 5000) else { throw unanswered(c, "the unpin", 5) }
    if result == INIT_E_NOBINARY { throw Failure("no pin named \(name)") }
    if result < 0 { throw Failure("the unpin was refused: \(result)") }
}

// Mark and sweep of the cache: the count of entries deleted, and the time.
// A push or a pin into a cache at its cap runs a collection for room, and
// is refused with that collection when it is (apps/init.c, room).
let collectionRefused = "the binary cache is at its cap and the collection for room was refused, since a slot of the boot space holds a root this init cannot read: garden collect says the same and garden roots shows the slots; when it is the trial slot, a root staged from binaries the cache holds replaces it"

func collect(_ c: Connection) throws -> (deleted: Int64, us: UInt64) {
    let start = DispatchTime.now().uptimeNanoseconds
    try sendRecord(c, AGENT_COLLECT, [])
    guard let result = try recvDone(c, timeoutMs: 10000) else { throw unanswered(c, "the collection", 10) }
    if result == SYS_E_INVALID {
        throw Failure("the collection was refused (-1), and nothing was deleted: a slot of the boot space holds a root this init cannot read, another version's or one whose line has a word it does not know, and it cannot tell which binaries that root names")
    }
    if result == INIT_E_INCOMPLETE { throw Failure("the collection was refused (-45), and nothing was deleted: the record of a saved program is damaged, so what it keeps is not known. garden binaries shows the pins; start that program anew or garden unpin it") }
    if result == -36 { throw Failure("collection needs a verified installation to authenticate cached dependencies") }
    if result == SYS_E_FULL { throw Failure("the collection was refused (-5), and deleted no binary: the store's device is too full to retire a binary or to write the cache's map, or the cache's compiled rows reach more than 4,096 keys. For a full device, garden collect again once the store has reclaimed what earlier collections retired; refused still, the room has to come from something else on the device") }
    if result < 0 { throw Failure("the collection was refused: \(result)") }
    return (result, (DispatchTime.now().uptimeNanoseconds - start) / 1000)
}

struct BinaryInfo { // struct agent_binary
    let hash: String
    let size: UInt64
    let pins: UInt32
    let cells: UInt32
}

struct PinInfo { // struct agent_pin
    let name: String
    let hash: String
}

struct Binaries {
    let binaries: [BinaryInfo]
    let pins: [PinInfo]
    var lines: [String] {
        binaries.map { i in
            let names = pins.filter { $0.hash == i.hash }.map { $0.name }
            return "binary \(i.hash): \(i.size) bytes; " + (names.isEmpty ? "not pinned" : "pinned as " + names.joined(separator: ", "))
                + "; " + (i.cells == 0 ? "no cell runs it" : i.cells == 1 ? "1 cell runs it" : "\(i.cells) cells run it")
        } + pins.map { p in "pin \(p.name): \(p.hash)" + (binaries.contains { $0.hash == p.hash } ? "" : ", not cached") }
    }
}

func binaries(_ c: Connection) throws -> Binaries {
    let (records, result) = try request(c, AGENT_BINARIES, [])
    if result < 0 { throw Failure("the listing was refused: \(result)") }
    var list: [BinaryInfo] = []
    var pins: [PinInfo] = []
    for r in records {
        let p = r.payload
        if r.type == AGENT_BINARY && p.count == 48 {
            list.append(BinaryInfo(hash: hashHex(p[0..<32]), size: u64(p[32..<40]), pins: u32(p[40..<44]), cells: u32(p[44..<48])))
        } else if r.type == AGENT_PINNED && p.count == 280 {
            pins.append(PinInfo(name: cstring(p[32...]), hash: hashHex(p[0..<32])))
        }
    }
    return Binaries(binaries: list, pins: pins)
}

struct LoadResult {
    let cell: UInt32
    let incarnation: UInt64
    let name: String
    let bytes: Int
    let us: UInt64 // the push's send to the start's DONE
    var line: String { "cell \(cell) runs \(name), \(bytes) bytes, in \(us) us" }
}

// A push and a start under the name a boot would give the binary,
// /garden/<path>, so that it finds the heap a boot-time run of the same
// binary made; the cell's index comes back.
func load(_ c: Connection, binary: String, client: Bool, discard: Bool, clipboard: Bool = false, vault: Bool = false, ramMiB: UInt32 = 0, watch: Bool = false) throws -> LoadResult {
    let cellName = "/garden/" + (try repoPath(binary))
    if Array(cellName.utf8).count >= BOOT_PATH_MAX { throw Failure("\(cellName): longer than a name may be") }
    let start0 = DispatchTime.now().uptimeNanoseconds
    let p = try push(c, binary: binary)
    let s = try start(c, hash: p.hash, label: cellName, client: client, discard: discard, clipboard: clipboard, vault: vault, ramMiB: ramMiB, watch: watch)
    return LoadResult(cell: s.cell, incarnation: s.incarnation, name: cellName, bytes: p.bytes, us: (DispatchTime.now().uptimeNanoseconds - start0) / 1000)
}

// A client's first frame: the tree is read until a node of the cell is
// shown in it or the seconds pass; the frame that drew it, and the time
// from the load's DONE, which is acceptance 6's "load to its first frame":
// the first in which a node of its is on the
// display. With a home (std.scene.Cell) a client is on the
// display only where the home's tree shows it: one whose nodes are there
// and not shown when the seconds are over is said so, shown false.
struct FirstFrame {
    let frame: UInt64
    let us: UInt64
    let shown: Bool
    var line: String {
        shown ? "its first frame is \(frame), \(us) us after the load"
              : "it put its nodes by frame \(frame), and the home does not show it: it is on screen once the home's tree has its picture"
    }
}

// TREE is optional inspection of an accepted launch. After a failed
// write a completion may still be readable. After an interrupted reply
// only a completion already read in full is safe to use.
func observeStart(_ c: Connection, cell: UInt32, incarnation: UInt64, client: Bool, name: String, wait: Double) throws
    -> (frame: FirstFrame?, inspectionError: Failure?, end: Completion?) {
    var frame: FirstFrame?
    var inspectionError: Failure?
    if client {
        do {
            frame = try firstFrame(c, seconds: 2, cell: cell, incarnation: incarnation)
        } catch let error as Failure where wait > 0 {
            inspectionError = error
        }
    }
    var end: Completion?
    let interrupted = inspectionError.map { $0.lost && !$0.writeFailed } ?? false
    if wait > 0 && (!interrupted || c.completion != nil) {
        end = try waitCompleted(c, seconds: wait, cell: cell, incarnation: incarnation, name: name)
    }
    return (frame, inspectionError, end)
}

func firstFrame(_ c: Connection, seconds: Double, cell: UInt32, incarnation: UInt64) throws -> FirstFrame? {
    let start = DispatchTime.now().uptimeNanoseconds
    let deadline = start + UInt64(seconds * 1_000_000_000)
    var hidden: FirstFrame? = nil
    while DispatchTime.now().uptimeNanoseconds < deadline {
        let t = try tree(c)
        let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
        if t.nodes.contains(where: { $0.cell == cell && $0.incarnation == incarnation && $0.shown }) { return FirstFrame(frame: t.header.frame, us: us, shown: true) }
        if hidden == nil && t.nodes.contains(where: { $0.cell == cell && $0.incarnation == incarnation }) { hidden = FirstFrame(frame: t.header.frame, us: us, shown: false) }
        if c.completion != nil { break }
        usleep(2000)
    }
    return hidden
}

// Only PAUSE and RESUME can still address whichever cell is in the slot.
func target(_ cell: UInt32, _ incarnation: UInt64) -> [UInt8] {
    incarnation == 0 ? le32(cell) : le32(cell) + le32(0) + le64(incarnation)
}

struct StopResult {
    let cell: UInt32
    let incarnation: UInt64
    var observedGone = false
    var inspectionError: Failure?

    var line: String {
        let accepted = "stop accepted for cell \(cell), incarnation \(incarnation)"
        if observedGone { return accepted + ". That incarnation is gone." }
        if let inspectionError { return accepted + ". Inspection failed. " + inspectionError.message }
        return accepted + ". Disappearance was not confirmed within the wait."
    }
}

// Freeze the target once. A racing replacement can cause a refusal, never
// a retry against its successor. STOP gives no right to take a Cell result.
func stop(_ c: Connection, cell: UInt32, incarnation: UInt64?, seconds: Double) throws -> StopResult {
    let id: UInt64
    if let incarnation {
        guard incarnation != 0 else { throw Failure("stop requires a nonzero incarnation") }
        id = incarnation
    } else {
        guard let current = try cells(c).first(where: { $0.index == cell }),
              current.state != 0 && current.state != 3 else {
            throw Failure("cell \(cell) is not running")
        }
        id = current.incarnation
    }
    try sendRecord(c, AGENT_STOP, target(cell, id))
    guard let result = try recvDone(c, for: AGENT_STOP, timeoutMs: 5000) else {
        throw unanswered(c, "the stop", 5)
    }
    if result == INIT_E_ROLE {
        throw Failure("init refuses to stop cell \(cell): it holds a role of the root and ends with the instance")
    }
    if result == -8 { throw Failure("the guest restarted. Inspect its cells again before stopping one.") }
    guard result == 0 else {
        throw Failure("stop refused for cell \(cell), incarnation \(id) (\(result))")
    }

    // DONE acknowledges the request. A slot in state DONE can still be
    // tearing down.
    var answer = StopResult(cell: cell, incarnation: id)
    // Include the whole inspection in the budget, even if the runner is
    // sending WAITING or only part of a record. Discard a partial turn.
    let deadline = (DispatchTime.now() + seconds).uptimeNanoseconds
    do {
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let current = try cells(c, until: deadline).first { $0.index == cell }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { break }
            guard let current, current.state != 0, current.incarnation == id else {
                answer.observedGone = true
                break
            }
            usleep(UInt32(min(20_000, (deadline - now) / 1000)))
        }
    } catch let error as Failure {
        answer.inspectionError = error
    }
    return answer
}

// A cell paused or resumed (cell/sys.h, "Pausing a cell"): what became of
// it as a line, or init's reason thrown. A paused cell runs no instruction
// and keeps everything it holds; what is sent to it waits for its resume.
struct PauseResult {
    let cell: UInt32
    let paused: Bool  // what the cell is now
    let changed: Bool // false: it was so already
    var line: String {
        let what = paused ? "paused" : "running"
        return changed ? "cell \(cell) is \(what)" : "cell \(cell) was \(what) already"
    }
}

func pause(_ c: Connection, cell: UInt32, incarnation: UInt64 = 0, resume: Bool) throws -> PauseResult {
    let verb = resume ? "resume" : "pause"
    try sendRecord(c, resume ? AGENT_RESUME : AGENT_PAUSE, target(cell, incarnation))
    guard let result = try recvDone(c, timeoutMs: 5000) else { throw unanswered(c, "the \(verb)", 5) }
    switch result {
    case 0, 1: return PauseResult(cell: cell, paused: !resume, changed: result == 0)
    case INIT_E_ROLE:
        throw Failure("init refuses to \(verb) cell \(cell): it holds a role of the root")
    default:
        throw Failure("the \(verb) was refused: \(result) (not a running cell, or one being stopped"
            + (incarnation == 0 ? ")" : ", or the cell of incarnation \(incarnation) is not the one in slot \(cell) now)"))
    }
}

// ---- The source graph (docs/source.md 6, cell/source.h) -----------------------

let AGENT_SOURCE: UInt32 = 22
let AGENT_SOURCE_OUT: UInt32 = 115, AGENT_SOURCE_ERR: UInt32 = 116, AGENT_SOURCE_FILE: UInt32 = 117, AGENT_SOURCE_BASE: UInt32 = 118
let SOURCE_OPEN: UInt32 = 1, SOURCE_SESSIONS: UInt32 = 2, SOURCE_ABORT: UInt32 = 3, SOURCE_PUT: UInt32 = 4, SOURCE_REPLACE_ALL: UInt32 = 5
let SOURCE_DELETE: UInt32 = 6, SOURCE_MOVE: UInt32 = 7, SOURCE_PLACE: UInt32 = 8, SOURCE_IMPORT: UInt32 = 9, SOURCE_COMMIT: UInt32 = 10
let SOURCE_MERGE: UInt32 = 11, SOURCE_CONFLICTS: UInt32 = 12, SOURCE_SHOW: UInt32 = 13, SOURCE_LIST: UInt32 = 14, SOURCE_FIND: UInt32 = 15
let SOURCE_CHECK: UInt32 = 16, SOURCE_HASH: UInt32 = 17, SOURCE_LOG: UInt32 = 18, SOURCE_DIFF: UInt32 = 19, SOURCE_EXPORT: UInt32 = 20
let SOURCE_PUBLISH: UInt32 = 22, SOURCE_ADD: UInt32 = 23, SOURCE_STATUS: UInt32 = 24
let SOURCE_BUILD: UInt32 = 30, SOURCE_BLOB_PUT: UInt32 = 31, SOURCE_BLOB_READ: UInt32 = 32
let SOURCE_ON_DEMAND: UInt32 = 33, SOURCE_EXPORT_RANGE: UInt32 = 34, SOURCE_DERIVE: UInt32 = 35
let SOURCE_DROP: UInt32 = 25, SOURCE_COLLECT: UInt32 = 26, SOURCE_PIN_TREE: UInt32 = 27
let SOURCE_AFTER: UInt32 = 0x1, SOURCE_BASE: UInt32 = 0x2, SOURCE_SESSION: UInt32 = 0x4
let SOURCE_REFS: UInt32 = 0x2000
let SOURCE_CHUNK: UInt32 = 0x8, SOURCE_IF_ROOT: UInt32 = 0x10, SOURCE_EXPORT_TEXT: UInt32 = 0x20, SOURCE_BUILD_PINNED: UInt32 = 0x200
let SOURCE_RUNTIME: UInt32 = 0x400, SOURCE_LINK: UInt32 = 0x800
let SOURCE_IF_SESSION: UInt32 = 0x40
let SOURCE_CONTINUE: Int64 = 4, SOURCE_CHANGED: Int64 = 5
let SOURCE_BLOB_RANGE = 2 << 20 // the most bytes one BLOB_READ answers (cell/source.h)
let SOURCE_IMPORT_MAX = 40 << 20 // lang/mirror_format.h: the complete framed file stream
let SOURCE_REQUEST_SIZE = 1376 // struct source_request
let SOURCE_WORD_SIZE = 72 // its session and where: a name of 64 bytes at most, its NUL, rounded to 8
let SOURCE_NAME_SIZE = 592 // its name and other: 584 bytes at most, its NUL, rounded to 8
let SOURCE_TEXT_MAX = AGENT_RECORD_MAX - SOURCE_REQUEST_SIZE // what a record holds after the request
let SOURCE_PATH_MAX = 1024 // a file's path under the tree's root
let SOURCE_AUTHOR_MAX = 255 // GRAPH_AUTHOR_MAX (lang/graph.h): a commit's author, in other

// A request, struct source_request: the kind, its flags and the fields it
// uses, as cell/source.h says by kind; every other field is zero, which
// the source cell holds the request to. at is the C field where, a word
// of Swift's.
struct SourceRequest {
    var kind: UInt32
    var flags: UInt32 = 0
    var base: [UInt8] = [] // IMPORT with SOURCE_BASE: a commit; COMMIT with SOURCE_IF_ROOT: a tree
    var session = ""
    var at = "" // a session, a ref or a commit; MERGE's and OPEN's ref
    var name = ""
    var other = ""
    var text: [UInt8] = [] // a put's or a replace-all's definitions, a commit's message, an import's files, a blob's bytes
    var columns: UInt32 = 0 // SHOW: the width its text is laid out at, or 0 for the canonical form
}

// What each name of a request is to its kind, for a refusal that says which.
func sourceFieldNames(_ kind: UInt32) -> (at: String, name: String, other: String) {
    switch kind {
    case SOURCE_OPEN: return ("the ref", "", "")
    case SOURCE_BLOB_READ: return ("the blob's id", "", "")
    case SOURCE_MERGE: return ("the ref", "", "the where merged in")
    case SOURCE_PUT, SOURCE_REPLACE_ALL, SOURCE_LIST: return ("where", "the namespace", "the name after")
    case SOURCE_MOVE: return ("where", "the name", "the new name")
    case SOURCE_PLACE: return ("where", "the name", "the name after")
    case SOURCE_COMMIT: return ("where", "the name", "the author")
    case SOURCE_DIFF: return ("the first where", "the name", "the second where")
    default: return ("where", "the name", "the second name")
    }
}

// The record's payload: the request's 1,376 bytes, little-endian, each name
// NUL-terminated and zero-padded to its field, then the text. A name too
// long for its field, or one with a NUL in it, and a text past
// SOURCE_TEXT_MAX are refused here, before anything is sent.
func sourcePayload(_ q: SourceRequest) throws -> [UInt8] {
    let names = sourceFieldNames(q.kind)
    func field(_ s: String, _ what: String, _ size: Int, _ max: Int) throws -> [UInt8] {
        let b = Array(s.utf8)
        if b.contains(0) { throw Failure("\(what) has a NUL in it") }
        if b.count > max { throw Failure("\(what) is \(b.count) bytes, more than its field holds, \(max)") }
        return b + [UInt8](repeating: 0, count: size - b.count)
    }
    if q.text.count > SOURCE_TEXT_MAX {
        throw Failure("the text is \(q.text.count) bytes, more than \(SOURCE_TEXT_MAX), what a record holds after the request")
    }
    if !q.base.isEmpty && q.base.count != 32 { throw Failure("a base of \(q.base.count) bytes, not a commit's 32") }
    var p = le32(q.kind) + le32(q.flags) + le32(UInt32(q.text.count)) + le32(q.columns)
    p += q.base.isEmpty ? [UInt8](repeating: 0, count: 32) : q.base
    p += try field(q.session, "the session", SOURCE_WORD_SIZE, SOURCE_WORD_SIZE - 8)
    p += try field(q.at, names.at, SOURCE_WORD_SIZE, SOURCE_WORD_SIZE - 8)
    p += try field(q.name, names.name, SOURCE_NAME_SIZE, SOURCE_NAME_SIZE - 8)
    p += try field(q.other, names.other, SOURCE_NAME_SIZE, q.kind == SOURCE_COMMIT ? SOURCE_AUTHOR_MAX : SOURCE_NAME_SIZE - 8)
    precondition(p.count == SOURCE_REQUEST_SIZE, "a source request of \(p.count) bytes")
    return p + q.text
}

// A FILE record's path, checked before anything on the Mac uses it as one:
// relative, UTF-8 with no NUL, no component empty or beginning with "."
// (so neither "." nor ".."), ending in ".g"; nil for one that is not.
func sourceFilePath(_ b: ArraySlice<UInt8>) -> String? {
    guard !b.contains(0), let path = String(bytes: b, encoding: .utf8), !b.isEmpty, b.suffix(2).elementsEqual(".g".utf8) else { return nil }
    let parts = b.split(separator: 47, omittingEmptySubsequences: false)
    if parts.contains(where: { $0.isEmpty || $0.first == 46 || $0.count > 255 }) { return nil }
    return path
}

// One operation on the instance's source graph (cell/agent.h, AGENT_SOURCE):
// the request, then its answers as they come: OUT's bytes to out and ERR's
// to err, each FILE's path and bytes to file (a file longer than a record
// holds comes in several of one path, in order, to be appended), the
// BASE's 32 bytes to base, until the DONE:
// a graph status, SOURCE_CONTINUE for a nonfinal import piece, or SYS_E_INVALID for no source
// cell or a request the cell refused. A record that is not one of these
// is refused once the DONE came, so that the stream stays in step; a
// caller applies an export's files only after a DONE of 0.
func sourceRequest(_ c: Connection, _ q: SourceRequest, out: ([UInt8]) -> Void, err: ([UInt8]) -> Void,
                   file: (String, ArraySlice<UInt8>) -> Void = { _, _ in }, base: ([UInt8]) -> Void = { _ in }) throws -> Int64 {
    try sendRecord(c, AGENT_SOURCE, try sourcePayload(q))
    let seconds = q.kind == SOURCE_BUILD ? 180 : 120 // between records, as in AgentPort.limits
    var bad: String? = nil
    while true {
        guard let r = try recvRecord(c, timeoutMs: seconds * 1000) else {
            throw unanswered(c, "the source request", seconds)
        }
        let p = r.payload
        switch r.type {
        case AGENT_SOURCE_OUT: out(p)
        case AGENT_SOURCE_ERR: err(p)
        case AGENT_SOURCE_FILE:
            let pathLen = p.count >= 8 ? Int(u32(p[0..<4])) : 0, len = p.count >= 8 ? Int(u32(p[4..<8])) : 0
            if pathLen < 1 || pathLen > SOURCE_PATH_MAX || 8 + pathLen + len != p.count {
                bad = bad ?? "a FILE record of \(p.count) bytes whose struct source_file does not add up to them"
            } else if let path = sourceFilePath(p[8..<(8 + pathLen)]) {
                file(path, p[(8 + pathLen)...])
            } else {
                bad = bad ?? "a FILE record whose path is not a relative path of the tree's to a .g file: \(cstring(p[8..<(8 + pathLen)]))"
            }
        case AGENT_SOURCE_BASE:
            if p.count == 32 { base(p) } else { bad = bad ?? "a BASE record of \(p.count) bytes" }
        case AGENT_DONE:
            if p.count != 16 || u32(p[0..<4]) != AGENT_SOURCE {
                throw Failure("a DONE of \(p.count) bytes for type \(p.count >= 4 ? u32(p[0..<4]) : 0) in a source answer", lost: true)
            }
            if let why = bad { throw Failure("the source cell of \(c.instance.name) answered with \(why)") }
            return Int64(bitPattern: u64(p[8..<16]))
        case AGENT_ERROR: throw refused(c, p)
        default: bad = bad ?? "a record of type \(r.type)"
        }
    }
}

// What a status below 0 means.
func sourceRefusal(_ c: Connection, _ status: Int64) -> String {
    if status == SYS_E_INVALID {
        return "the source operation was refused (-1): \(c.instance.name) has no source cell (a line of binaries names one with "
            + "source=<cell>, a root with garden stage source=), or the cell refused the request. "
            + "Without a source cell, garden push <binary> and garden start <the hash it prints> <label> still run a built program"
    }
    if status == -8 { // SYS_E_CLOSED
        return "the gateway or source cell of \(c.instance.name) is unavailable (-8)"
    }
    return "the source operation was refused: \(status)"
}

// Why a source request failed: the cell's diagnostics, or what the status
// means where it said nothing, as a gateway with no source cell does.
func sourceReason(_ c: Connection, _ status: Int64, _ diagnostics: [UInt8]) -> String {
    let said = String(decoding: diagnostics, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return said.isEmpty ? sourceRefusal(c, status) : said
}

// The port's error paths (docs/m6.md 8, acceptance 1): a record of a type
// the gateway does not know, then one whose size is past the limit with its
// payload, each answered with ERROR; a ping after them shows the stream in
// step and the gateway alive. The lines say what happened.
func test(_ c: Connection) throws -> [String] {
    var lines: [String] = []
    func expectError(_ what: String, _ reason: UInt32) throws {
        guard let r = try recvRecord(c, timeoutMs: 5000) else { throw Failure("no reply to \(what) within 5 s") }
        if r.type != AGENT_ERROR || r.payload.count != 16 || u32(r.payload[8..<12]) != reason {
            throw Failure("\(what): a reply that is not the ERROR expected: type \(r.type), \(r.payload.count) bytes")
        }
        lines.append("\(what): refused with reason \(reason), as expected")
    }
    try sendRecord(c, 999, [1, 2, 3, 4])
    try expectError("an unknown type", 1)
    let oversize = AGENT_RECORD_MAX + 1
    try sendRecord(c, AGENT_PING, [UInt8](repeating: 0, count: oversize))
    try expectError("a record of \(oversize) bytes", 2)
    try sendRecord(c, AGENT_PING, [1, 2, 3])
    try expectError("a ping of 3 bytes", 2)
    guard let us = try ping(c, timeoutMs: 2000) else { throw Failure("no pong after the bad records") }
    lines.append("pong in \(us) us after them: the stream is in step")
    return lines
}
