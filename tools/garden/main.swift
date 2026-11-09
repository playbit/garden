// tools/garden/main.swift: the Mac's program for Garden from the outside
// (docs/m6.md 7). It boots instances of Garden through vzrun, speaks the
// agent port's records (cell/agent.h, mirrored here as vzrun mirrors
// virtio) to the gateway cell, and will speak MCP to an agent. One
// program, one implementation of the records.
//
//   garden boot [-n <name>] [display=1] [name=value]... <image.bin>...
//   garden ping [-n <name>] [-c <count>]
//   garden input [-n <name>] "<event>"... | -f <file>
//   garden load [-n <name>] [-w <seconds>] <image.bin> [client]
//   garden stop [-n <name>] [-w <seconds>] <cell>
//   garden cells|spaces|tree [-n <name>]
//   garden caps [-n <name>] <cell>
//   garden halt [-n <name>]
//   garden console [-n <name>] [-l <lines>]
//   garden test [-n <name>]
//   garden link [-w <seconds>] <a> <b>
//
// An instance is a vzrun process: its console in _build/<name>.console,
// its socket at _build/<name>.sock, its pid in _build/<name>.pid, its
// store in _build/<name>.store.img (the default instance, garden, shares
// run.sh's _build/store.img) and, booted with peer=<cell>, its peer
// socket at _build/<name>.peer.sock, which garden link joins to another
// instance's (docs/kvts.md 5). The repository is the one this binary was
// built into, as _build/garden.
import Foundation

let AGENT_PING: UInt32 = 1, AGENT_INPUT: UInt32 = 2, AGENT_LOAD: UInt32 = 3, AGENT_STOP: UInt32 = 4, AGENT_HALT: UInt32 = 8
let AGENT_CELLS: UInt32 = 5, AGENT_CAPS: UInt32 = 6, AGENT_TREE: UInt32 = 7, AGENT_SPACES: UInt32 = 9
let AGENT_CELL: UInt32 = 102, AGENT_CAP: UInt32 = 103, AGENT_TREE_HEADER: UInt32 = 104, AGENT_NODE: UInt32 = 105, AGENT_SPACE: UInt32 = 109
let AGENT_EXITED: UInt32 = 106
let BOOT_PATH_MAX = 232 // SYS_BOOT_PATH_MAX: a name with its NUL
let CELL_CLIENT: UInt32 = 1
let INPUT_MOVE: UInt32 = 1, INPUT_BUTTON: UInt32 = 2, INPUT_WHEEL: UInt32 = 3, INPUT_KEY: UInt32 = 4
let AGENT_PONG: UInt32 = 101, AGENT_DONE: UInt32 = 107, AGENT_ERROR: UInt32 = 108
let EXIT_STOPPED: Int64 = -1, EXIT_FAULTED: Int64 = -2

let usage = "usage: garden boot|ping|input|load|stop|cells|caps|spaces|tree|halt|console|test|link [-n <name>] [-c <count>] [-l <lines>] [-f <file>] [-w <seconds>] [args...]"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("garden: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

func say(_ message: String) {
    FileHandle.standardOutput.write((message + "\n").data(using: .utf8)!)
}

// The repository: this binary is <repo>/_build/garden.
let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repo = binary.deletingLastPathComponent().deletingLastPathComponent().path
if !FileManager.default.changeCurrentDirectoryPath(repo) {
    fail("cannot enter \(repo)")
}

var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty { fail(usage) }
let command = args.removeFirst()
var name = "garden"
var count = 1
var lines = 20
var file: String? = nil
var watchSeconds = 0.0
var rest: [String] = []
var i = 0
while i < args.count {
    let a = args[i]
    if (a == "-n" || a == "-c" || a == "-l" || a == "-f" || a == "-w") && i + 1 >= args.count { fail("\(a) needs a value") }
    switch a {
    case "-n": name = args[i + 1]; i += 2
    case "-f": file = args[i + 1]; i += 2
    case "-w": guard let v = Double(args[i + 1]), v >= 0 else { fail("-w: not a number of seconds") }; watchSeconds = v; i += 2
    case "-c": guard let v = Int(args[i + 1]), v > 0 else { fail("-c: not a count") }; count = v; i += 2
    case "-l": guard let v = Int(args[i + 1]), v > 0 else { fail("-l: not a count") }; lines = v; i += 2
    default: rest.append(a); i += 1
    }
}
func agentSocketPath(_ instance: String) -> String { "\(repo)/_build/\(instance).sock" }
func peerSocketPath(_ instance: String) -> String { "\(repo)/_build/\(instance).peer.sock" }
let socketPath = agentSocketPath(name)
let consolePath = "_build/\(name).console"
let pidPath = "_build/\(name).pid"
let storePath = name == "garden" ? "_build/store.img" : "_build/\(name).store.img"

// ---- The socket and the records --------------------------------------------

func connectSocket() -> Int32? { connectPath(socketPath) }

func connectPath(_ path: String) -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return nil }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    if bytes.count >= MemoryLayout.size(ofValue: addr.sun_path) { fail("the socket's path is too long: \(path)") }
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
    return fd
}

func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
func le64(_ v: UInt64) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
func u32(_ b: ArraySlice<UInt8>) -> UInt32 { b.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
func u64(_ b: ArraySlice<UInt8>) -> UInt64 { b.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } }

func writeAll(_ fd: Int32, _ bytes: [UInt8], _ count: Int) -> Bool {
    var done = 0
    while done < count {
        let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + done, count - done) }
        if n <= 0 { return false }
        done += n
    }
    return true
}

func sendRecord(_ fd: Int32, _ type: UInt32, _ payload: [UInt8]) {
    let bytes = le32(type) + le32(UInt32(payload.count)) + payload
    if !writeAll(fd, bytes, bytes.count) { fail("the connection to \(name) closed") }
}

// Exactly n bytes, or nil when the wait for them passes the timeout or the
// connection closes.
func readExactly(_ fd: Int32, _ n: Int, timeoutMs: Int) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: n)
    var done = 0
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
    while done < n {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { return nil }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&p, 1, Int32((deadline - now) / 1_000_000 + 1))
        if ready <= 0 { return nil }
        let got = out.withUnsafeMutableBytes { read(fd, $0.baseAddress! + done, n - done) }
        if got <= 0 { return nil }
        done += got
    }
    return out
}

func recvRecord(_ fd: Int32, timeoutMs: Int) -> (type: UInt32, payload: [UInt8])? {
    guard let h = readExactly(fd, 8, timeoutMs: timeoutMs) else { return nil }
    let type = u32(h[0..<4]), size = Int(u32(h[4..<8]))
    if size > 0x100000 { fail("a record of \(size) bytes from the gateway") }
    if size == 0 { return (type, []) }
    guard let p = readExactly(fd, size, timeoutMs: timeoutMs) else { return nil }
    return (type, p)
}

// A cell's end, as the gateway reports it unasked (docs/m6.md 5).
func exitedLine(_ p: [UInt8]) -> String {
    if p.count != 248 { fail("an EXITED record of \(p.count) bytes") }
    let cell = u32(p[0..<4]), fault = u32(p[4..<8]), code = Int64(bitPattern: u64(p[8..<16]))
    let name = String(decoding: p[16...].prefix { $0 != 0 }, as: UTF8.self)
    let how = fault != 0 ? "faulted" : code == EXIT_STOPPED ? "stopped" : "exited with \(code)"
    return "cell \(cell) (\(name)) \(how)"
}

func sayExited(_ p: [UInt8]) {
    say("garden: " + exitedLine(p))
}

// The reply to a request: its DONE, with any EXITED on the way said; nil
// when none comes in time.
func recvDone(_ fd: Int32, timeoutMs: Int) -> Int64? {
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
    while true {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { return nil }
        guard let r = recvRecord(fd, timeoutMs: Int((deadline - now) / 1_000_000) + 1) else { return nil }
        switch r.type {
        case AGENT_EXITED: sayExited(r.payload)
        case AGENT_DONE:
            if r.payload.count != 16 { fail("a DONE of \(r.payload.count) bytes") }
            return Int64(bitPattern: u64(r.payload[8..<16]))
        case AGENT_ERROR:
            fail("the gateway refused the request: reason \(r.payload.count == 16 ? u32(r.payload[8..<12]) : 0)")
        default: fail("a reply that is not DONE: type \(r.type)")
        }
    }
}

// EXITED records for seconds, said as they come (-w).
func watch(_ fd: Int32, _ seconds: Double) {
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1_000_000_000)
    while DispatchTime.now().uptimeNanoseconds < deadline {
        let left = Int((deadline - DispatchTime.now().uptimeNanoseconds) / 1_000_000) + 1
        guard let r = recvRecord(fd, timeoutMs: left) else { return }
        if r.type == AGENT_EXITED { sayExited(r.payload) } else { say("garden: a record of type \(r.type) while watching") }
    }
}

// One ping: the round trip in microseconds, or nil without a pong in time.
func ping(_ fd: Int32, timeoutMs: Int) -> UInt64? {
    let start = DispatchTime.now().uptimeNanoseconds
    sendRecord(fd, AGENT_PING, le64(start))
    guard let r = recvRecord(fd, timeoutMs: timeoutMs) else { return nil }
    if r.type != AGENT_PONG || r.payload.count != 8 || u64(r.payload[0..<8]) != start {
        fail("a reply to a ping that is not its pong: type \(r.type), \(r.payload.count) bytes")
    }
    return (DispatchTime.now().uptimeNanoseconds - start) / 1000
}

// ---- The instance -----------------------------------------------------------

func readPid() -> pid_t? {
    guard let s = try? String(contentsOfFile: pidPath, encoding: .utf8), let p = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return p
}

func alive(_ pid: pid_t) -> Bool {
    return kill(pid, 0) == 0
}

func consoleTail(_ n: Int) -> [String] {
    guard let s = try? String(contentsOfFile: consolePath, encoding: .utf8) else { return [] }
    // The kernel's lines end in a return and a newline, sv's in a newline.
    let all = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    return Array(all.suffix(n))
}

func showConsole(_ n: Int) {
    for line in consoleTail(n) { say("  " + line) }
}

func boot() {
    if let pid = readPid(), alive(pid) { fail("\(name) is running as pid \(pid): garden halt first") }
    // run.sh's job: sv's options before the --, the images after it as paths
    // on the share; display= is vzrun's.
    var options = ""
    var images = ""
    var display: String? = nil
    var peer = false // peer=<cell> and replicator=<cell> are sv's and ask vzrun for the peer port (docs/kvts.md 5, kvr.md 3)
    for a in rest {
        if a.hasPrefix("display=") {
            display = a
        } else if a.contains("=") {
            if a.hasPrefix("peer=") || a.hasPrefix("replicator=") { peer = true }
            if a.hasPrefix("frames=") {
                try? FileManager.default.createDirectory(atPath: "_build/frames", withIntermediateDirectories: true)
                for f in (try? FileManager.default.contentsOfDirectory(atPath: "_build/frames")) ?? [] where f.hasSuffix(".png") {
                    try? FileManager.default.removeItem(atPath: "_build/frames/" + f)
                }
            }
            options += " " + a
        } else {
            if !FileManager.default.isReadableFile(atPath: a) { fail("\(a): no such file") }
            images += " /garden/" + a
        }
    }
    if images.isEmpty { fail("no image to run") }
    for f in ["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio"]
    where !FileManager.default.isReadableFile(atPath: f) {
        fail("\(f): no such file (did you run build.sh?)")
    }
    if !FileManager.default.isReadableFile(atPath: storePath) {
        // A named instance's own store, sparse, as build.sh makes _build/store.img.
        let fd = open(storePath, O_WRONLY | O_CREAT, 0o644)
        if fd < 0 || ftruncate(fd, off_t(8193) * 2_097_152) < 0 { fail("cannot create \(storePath)") }
        close(fd)
        say("garden: created \(storePath) (sparse, 8193 extents of 2 MiB)")
    }
    let cmdline = "console=hvc0 share=garden thp_anon=2M:always" + options + " --" + images
    var argv = [
        "_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", cmdline, "2048", "4",
        "share=" + repo, "disk=" + storePath,
    ]
    if let d = display { argv.append(d) }
    argv.append("agent=" + socketPath)
    if peer { argv.append("peer=" + peerSocketPath(name)) }
    // Its own session, its console in the file, nothing on its stdin.
    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, consolePath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
    var pid: pid_t = 0
    let cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let r = posix_spawn(&pid, argv[0], &actions, &attr, cargs, environ)
    if r != 0 { fail("cannot start vzrun: \(String(cString: strerror(r)))") }
    try? "\(pid)\n".write(toFile: pidPath, atomically: true, encoding: .utf8)
    // Up when the gateway answers: the socket exists at once, but a record
    // sent before the guest opened the port is dropped, so ping until one
    // comes back.
    let start = DispatchTime.now().uptimeNanoseconds
    while DispatchTime.now().uptimeNanoseconds - start < 30_000_000_000 {
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid {
            showConsole(lines)
            fail("vzrun exited with status \(status >> 8) before the gateway answered")
        }
        if let fd = connectSocket() {
            if ping(fd, timeoutMs: 300) != nil {
                let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let us = ping(fd, timeoutMs: 2000) ?? 0
                close(fd)
                say("garden: \(name) is up as pid \(pid) after \(ms) ms; pong in \(us) us")
                showConsole(lines)
                return
            }
            close(fd)
        }
        usleep(100_000)
    }
    showConsole(lines)
    fail("the gateway of \(name) did not answer within 30 s")
}

func pingCommand() {
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    var times: [UInt64] = []
    for _ in 0..<count {
        guard let us = ping(fd, timeoutMs: 2000) else { fail("no pong from \(name) within 2 s") }
        times.append(us)
    }
    close(fd)
    if count == 1 {
        say("garden: pong in \(times[0]) us")
    } else {
        let mean = times.reduce(0, +) / UInt64(times.count)
        say("garden: \(count) pongs: min \(times.min()!), mean \(mean), max \(times.max()!) us")
    }
}

func halt() {
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    sendRecord(fd, AGENT_HALT, [])
    guard let r = recvRecord(fd, timeoutMs: 5000), r.type == AGENT_DONE else { fail("no DONE from \(name) for HALT within 5 s") }
    close(fd)
    if let pid = readPid() {
        let start = DispatchTime.now().uptimeNanoseconds
        while alive(pid) && DispatchTime.now().uptimeNanoseconds - start < 10_000_000_000 { usleep(50_000) }
        if alive(pid) { fail("\(name) answered HALT but pid \(pid) is still running") }
        try? FileManager.default.removeItem(atPath: pidPath)
    }
    say("garden: \(name) halted")
    showConsole(lines)
}

// ---- Input (docs/m6.md 4) ---------------------------------------------------

// One event in the words of an input= script (sv/input_script.c): "move X
// Y", "down|up left|middle|right", "wheel DX DY" with one of them nonzero,
// "key CODE down|up|repeat"; a struct sys_input of 32 bytes with time 0.
func inputRecord(_ event: String) -> [UInt8] {
    let w = event.split(separator: " ").map(String.init)
    func number(_ s: String) -> Int32 {
        guard let v = Int32(s) else { fail("\(event): \(s) is not a number") }
        return v
    }
    var kind: UInt32 = 0, code: UInt32 = 0, value: Int32 = 0, x: Int32 = 0, y: Int32 = 0
    switch w.first ?? "" {
    case "move":
        if w.count != 3 { fail("\(event): move X Y") }
        kind = INPUT_MOVE
        x = number(w[1])
        y = number(w[2])
    case "down", "up":
        if w.count != 2 { fail("\(event): down|up left|middle|right") }
        kind = INPUT_BUTTON
        value = w[0] == "down" ? 1 : 0
        switch w[1] {
        case "left": code = 1
        case "middle": code = 2
        case "right": code = 3
        default: fail("\(event): a button is left, middle or right")
        }
    case "wheel":
        if w.count != 3 { fail("\(event): wheel DX DY") }
        kind = INPUT_WHEEL
        let dx = number(w[1]), dy = number(w[2])
        if (dx != 0) == (dy != 0) { fail("\(event): a wheel step is one of DX and DY") }
        code = dx != 0 ? 1 : 0
        value = dx != 0 ? dx : dy
    case "key":
        if w.count != 3 { fail("\(event): key CODE down|up|repeat") }
        kind = INPUT_KEY
        code = UInt32(number(w[1]))
        switch w[2] {
        case "down": value = 1
        case "up": value = 0
        case "repeat": value = 2
        default: fail("\(event): a key goes down, up or repeat")
        }
    default: fail("\(event): not move, down, up, wheel or key")
    }
    return le32(kind) + le32(code) + le32(UInt32(bitPattern: value)) + le32(UInt32(bitPattern: x))
        + le32(UInt32(bitPattern: y)) + le32(0) + le64(0)
}

// The records to the gateway, answered with DONE and INPUT_WRITE's result:
// the round trip in microseconds.
func sendInput(_ fd: Int32, _ records: [[UInt8]]) -> UInt64 {
    let start = DispatchTime.now().uptimeNanoseconds
    sendRecord(fd, AGENT_INPUT, records.flatMap { $0 })
    guard let r = recvRecord(fd, timeoutMs: 5000) else { fail("no DONE for the input within 5 s") }
    if r.type != AGENT_DONE || r.payload.count != 16 { fail("a reply to the input that is not DONE: type \(r.type)") }
    let result = Int64(bitPattern: u64(r.payload[8..<16]))
    if result < 0 { fail("sv refused the input: \(result) (a pointer outside the display, or a bad event?)") }
    return (DispatchTime.now().uptimeNanoseconds - start) / 1000
}

// garden input "<event>"...: the events as one INPUT_WRITE, now. garden
// input -f <file>: a script's lines, "<ms> <event>", each at its time from
// the replay's start, which stands for the script's zero, so that a replay
// keeps the file's timing, the first event's wait included (docs/m6.md 8,
// acceptance 2).
func input() {
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    if let path = file {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
        var events: [(ms: UInt64, record: [UInt8])] = []
        for line in text.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            guard let space = s.firstIndex(of: " "), let ms = UInt64(s[..<space]) else { fail("\(path): \(s): not <ms> <event>") }
            events.append((ms, inputRecord(String(s[s.index(after: space)...]).trimmingCharacters(in: .whitespaces))))
        }
        if events.isEmpty { fail("\(path): no events") }
        var times: [UInt64] = []
        let start = DispatchTime.now().uptimeNanoseconds
        for e in events {
            let due = start + e.ms * 1_000_000
            while DispatchTime.now().uptimeNanoseconds < due { usleep(200) }
            times.append(sendInput(fd, [e.record]))
        }
        let total = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        say("garden: \(events.count) records over \(total) ms; a record to its DONE: min \(times.min()!), mean \(times.reduce(0, +) / UInt64(times.count)), max \(times.max()!) us")
    } else {
        if rest.isEmpty { fail("garden input \"<event>\"... or -f <file>") }
        let us = sendInput(fd, rest.map(inputRecord))
        say("garden: \(rest.count) records taken in \(us) us")
    }
    close(fd)
}

// ---- The inspector (docs/m6.md 6) --------------------------------------------

// A request whose reply is records then DONE: the records, and DONE's result.
func request(_ type: UInt32, _ payload: [UInt8]) -> (records: [(type: UInt32, payload: [UInt8])], result: Int64) {
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    sendRecord(fd, type, payload)
    var records: [(type: UInt32, payload: [UInt8])] = []
    while true {
        guard let r = recvRecord(fd, timeoutMs: 10000) else { fail("no DONE within 10 s") }
        switch r.type {
        case AGENT_EXITED: sayExited(r.payload)
        case AGENT_DONE:
            if r.payload.count != 16 { fail("a DONE of \(r.payload.count) bytes") }
            close(fd)
            return (records, Int64(bitPattern: u64(r.payload[8..<16])))
        case AGENT_ERROR: fail("the gateway refused the request: reason \(r.payload.count == 16 ? u32(r.payload[8..<12]) : 0)")
        default: records.append(r)
        }
    }
}

func i32(_ b: ArraySlice<UInt8>) -> Int32 { Int32(bitPattern: u32(b)) }
func cstring(_ b: ArraySlice<UInt8>) -> String { String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
func hex(_ v: UInt64) -> String { String(v, radix: 16) }

func rightsName(_ r: UInt32) -> String {
    var parts: [String] = []
    if r & 1 != 0 { parts.append("READ") }
    if r & 2 != 0 { parts.append("WRITE") }
    if r & 4 != 0 { parts.append("SEND") }
    if r & 8 != 0 { parts.append("RECV") }
    return parts.isEmpty ? "no rights" : parts.joined(separator: "|")
}

func cells() {
    let (records, result) = request(AGENT_CELLS, [])
    if result < 0 { fail("sv refused: \(result)") }
    let states = ["free", "runnable", "waiting", "done"]
    for r in records where r.type == AGENT_CELL && r.payload.count == 256 {
        let p = r.payload
        let index = u32(p[0..<4]), state = Int(u32(p[4..<8])), code = Int64(bitPattern: u64(p[8..<16]))
        let exits = u64(p[16..<24]), flags = u64(p[24..<32]), cellName = cstring(p[32...])
        var what: [String] = []
        if flags & 1 != 0 { what.append("holds the Display and the Input") }
        if flags & 4 != 0 { what.append("the gateway") }
        if flags & 8 != 0 { what.append("a client of the compositor") }
        let stateName = state < states.count ? states[state] : "state \(state)"
        if state == 0 {
            say("cell \(index): free, the last exit \(code)")
        } else {
            say("cell \(index): \(cellName), \(stateName), \(exits) exits" + (what.isEmpty ? "" : "; " + what.joined(separator: ", ")) + (state == 3 ? ", exit \(code)" : ""))
        }
    }
}

func caps() {
    guard let first = rest.first, let cell = UInt32(first) else { fail("garden caps <cell>") }
    let (records, result) = request(AGENT_CAPS, le32(cell))
    if result < 0 { fail("sv refused: \(result) (no such cell?)") }
    let kinds = ["?", "Memory", "Channel", "Space", "Display", "Input", "System"]
    for r in records where r.type == AGENT_CAP && r.payload.count == 48 {
        let p = r.payload
        let slot = u32(p[0..<4]), kind = Int(u32(p[4..<8])), rights = u32(p[8..<12]), object = u32(p[12..<16])
        let size = u64(p[16..<24]), mapped = u64(p[24..<32]), peer = Int64(bitPattern: u64(p[32..<40]))
        var line = "slot \(slot): \(kind < kinds.count ? kinds[kind] : "kind \(kind)") \(rightsName(rights)), object \(object)"
        switch kind {
        case 1: line += ", \(size) bytes" + (mapped != 0 ? ", mapped at 0x\(hex(mapped))" : "")
        case 2: line += ", \(size) waiting" + (peer >= 0 ? ", the other end cell \(peer)" : ", the other end sv's or nobody's")
        case 3: line += ", \(size) blocks"
        default: break
        }
        say(line)
    }
    say("garden: \(result) capabilities")
}

func spaces() {
    let (records, result) = request(AGENT_SPACES, [])
    if result < 0 { fail("sv refused: \(result)") }
    for (i, r) in records.enumerated() where r.type == AGENT_SPACE && r.payload.count == 64 {
        let p = r.payload
        let id0 = u64(p[0..<8]), id1 = u64(p[8..<16]), blocks = u64(p[16..<24]), generation = u64(p[24..<32])
        let flags = u64(p[32..<40]), openBy = u64(p[40..<48])
        var holders: [String] = []
        for c in 0..<64 where openBy & (UInt64(1) << UInt64(c)) != 0 { holders.append("\(c)") }
        say("space \(i): \(String(format: "%016llx%016llx", id0, id1)), \(blocks) blocks, generation \(generation)" + (flags != 0 ? ", flags \(flags)" : "") + (holders.isEmpty ? "" : ", open by cell " + holders.joined(separator: ", ")))
    }
    say("garden: \(result) spaces")
}

func tree() {
    let start = DispatchTime.now().uptimeNanoseconds
    let (records, result) = request(AGENT_TREE, [])
    let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
    if result == -1 { fail("no compositor: the tree object exists only with compositor= and gateway=") }
    if result < 0 { fail("sv refused: \(result)") }
    guard let h = records.first(where: { $0.type == AGENT_TREE_HEADER })?.payload, h.count == 128 else { fail("no tree header") }
    func ref(_ cell: UInt32, _ node: UInt32) -> String { node == 0 ? "none" : "cell/\(cell)/node/\(node)" }
    say("frame \(u64(h[0..<8])): \(u32(h[16..<20]))x\(u32(h[20..<24])), \(u32(h[24..<28])) tiles, \(u32(h[28..<32])) clients; pointer \(i32(h[32..<36])),\(i32(h[36..<40]))" + (u32(h[40..<44]) != 0 ? " shown" : "") + " over \(ref(u32(h[52..<56]), u32(h[56..<60]))); focus \(ref(u32(h[60..<64]), u32(h[64..<68]))); grab \(ref(u32(h[68..<72]), u32(h[72..<76]))); buttons \(u32(h[44..<48])), modifiers \(u32(h[48..<52]))" + (u32(h[12..<16]) != 0 ? "; TRUNCATED" : ""))
    let kinds = ["?", "group", "rect", "image", "text"]
    for r in records where r.type == AGENT_NODE && r.payload.count == 416 {
        let p = r.payload
        let cell = u32(p[0..<4]), x = i32(p[8..<12]), y = i32(p[12..<16])
        let visX = i32(p[16..<20]), visY = i32(p[20..<24]), visW = u32(p[24..<28]), visH = u32(p[28..<32]), depth = Int(u32(p[32..<36]))
        let scrollX = i32(p[36..<40]), scrollY = i32(p[40..<44])
        // struct scene_node at 48: id 0, parent 4, kind 8, order 12, x 16, y 20, w 24, h 28, color 32,
        // flags 36, duration 40, easing 44, scroll 48 and 52, src 56 to 72, text_size 72
        let id = u32(p[48..<52]), kind = Int(u32(p[56..<60])), w = u32(p[72..<76]), hh = u32(p[76..<80]), color = u32(p[80..<84]), flags = u32(p[84..<88])
        let textSize = Int(u32(p[120..<124]))
        var line = String(repeating: "  ", count: depth) + "cell/\(cell)/node/\(id) \(kind < kinds.count ? kinds[kind] : "kind \(kind)") at \(x),\(y)"
        if w != 0 || hh != 0 { line += " \(w)x\(hh)" }
        line += visW != 0 && visH != 0 ? " visible \(visX),\(visY) \(visW)x\(visH)" : " not visible"
        if kind == 2 || kind == 4 { line += " color \(String(format: "%08x", color))" }
        if kind == 1 && (scrollX != 0 || scrollY != 0) { line += " scroll \(scrollX),\(scrollY)" }
        if kind == 4 { line += " \"" + String(decoding: p[160..<(160 + min(textSize, 256))], as: UTF8.self) + "\"" }
        var f: [String] = []
        if flags & 1 != 0 { f.append("animate") }
        if flags & 2 != 0 { f.append("input") }
        if flags & 4 != 0 { f.append("scroll") }
        if !f.isEmpty { line += " [" + f.joined(separator: " ") + "]" }
        say(line)
    }
    say("garden: \(result) nodes in \(us) us; the compositor wrote it in \(u32(h[76..<80])) us")
}

// ---- Cells at run time (docs/m6.md 5) -------------------------------------

// garden load <image> [client]: the image's bytes to the gateway under the
// name a boot would give it, /garden/<path>, so that it finds the heap a
// boot-time run of the same image made; the cell's index comes back.
func load() {
    guard let path = rest.first else { fail("garden load <image.bin> [client]") }
    var flags: UInt32 = 0
    for a in rest.dropFirst() {
        if a == "client" { flags |= CELL_CLIENT } else { fail("\(a): not client") }
    }
    guard let image = FileManager.default.contents(atPath: path), !image.isEmpty else { fail("\(path): cannot read the image") }
    let cellName = "/garden/" + path
    let nameBytes = Array(cellName.utf8)
    if nameBytes.count >= BOOT_PATH_MAX { fail("\(cellName): longer than a name may be") }
    var payload = nameBytes + [UInt8](repeating: 0, count: BOOT_PATH_MAX - nameBytes.count)
    payload += le32(flags) + le32(UInt32(image.count)) + [UInt8](image)
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    let start = DispatchTime.now().uptimeNanoseconds
    sendRecord(fd, AGENT_LOAD, payload)
    guard let result = recvDone(fd, timeoutMs: 10000) else { fail("no DONE for the load within 10 s") }
    let us = (DispatchTime.now().uptimeNanoseconds - start) / 1000
    if result < 0 { fail("sv refused the load: \(result) (no free slot is -5, a client without a compositor -1)") }
    say("garden: cell \(result) runs \(cellName), \(image.count) bytes, in \(us) us")
    if watchSeconds > 0 { watch(fd, watchSeconds) }
    close(fd)
}

// garden stop <cell>: the cell ends as if it had exited; its EXITED is
// waited for, so the command says how it went.
func stop() {
    guard let first = rest.first, let cell = UInt32(first) else { fail("garden stop <cell>") }
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    sendRecord(fd, AGENT_STOP, le32(cell))
    guard let result = recvDone(fd, timeoutMs: 5000) else { fail("no DONE for the stop within 5 s") }
    if result < 0 { fail("sv refused the stop: \(result) (not a running cell, or the compositor or the gateway)") }
    watch(fd, max(watchSeconds, 2))
    close(fd)
}

// The port's error paths (docs/m6.md 8, acceptance 1): a record of a type
// the gateway does not know, then one whose size is past the limit with its
// payload, each answered with ERROR; a ping after them shows the stream in
// step and the gateway alive.
func test() {
    guard let fd = connectSocket() else { fail("\(name) is not running: no socket at \(socketPath)") }
    func expectError(_ what: String, _ reason: UInt32) {
        guard let r = recvRecord(fd, timeoutMs: 5000) else { fail("no reply to \(what) within 5 s") }
        if r.type != AGENT_ERROR || r.payload.count != 16 || u32(r.payload[8..<12]) != reason {
            fail("\(what): a reply that is not the ERROR expected: type \(r.type), \(r.payload.count) bytes")
        }
        say("garden: \(what): refused with reason \(reason), as expected")
    }
    sendRecord(fd, 999, [1, 2, 3, 4])
    expectError("an unknown type", 1)
    let oversize = 0x100000 + 1
    sendRecord(fd, AGENT_PING, [UInt8](repeating: 0, count: oversize))
    expectError("a record of \(oversize) bytes", 2)
    sendRecord(fd, AGENT_PING, [1, 2, 3])
    expectError("a ping of 3 bytes", 2)
    guard let us = ping(fd, timeoutMs: 2000) else { fail("no pong after the bad records") }
    say("garden: pong in \(us) us after them: the stream is in step")
    close(fd)
}

// ---- The link (docs/kvts.md 1, 5) ------------------------------------------

// Bytes between the peer ports of two instances, each way: without -w,
// until a cell of each has exited, which their gateways say on the agent
// sockets the link holds meanwhile, or 60 seconds pass; with -w, for that
// many seconds, the agent sockets left to other commands, so that a
// garden load may run beside the link. Then how many bytes went.
func link() {
    guard rest.count == 2 else { fail("garden link <a> <b>") }
    let a = rest[0], b = rest[1]
    guard let pa = connectPath(peerSocketPath(a)) else { fail("\(a) has no peer port: boot it with peer=<cell>") }
    guard let pb = connectPath(peerSocketPath(b)) else { fail("\(b) has no peer port: boot it with peer=<cell>") }
    let timed = watchSeconds > 0
    let ga = timed ? -1 : (connectPath(agentSocketPath(a)) ?? -1)
    let gb = timed ? -1 : (connectPath(agentSocketPath(b)) ?? -1)
    if !timed && (ga < 0 || gb < 0) { fail("\(ga < 0 ? a : b) is not running: no agent socket") }
    let lock = NSLock()
    var counts = [0, 0] // a to b, b to a
    func copy(_ from: Int32, _ to: Int32, _ which: Int) {
        Thread {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true { // until a side closes
                let n = read(from, &buf, buf.count)
                if n <= 0 || !writeAll(to, buf, n) { return }
                lock.lock()
                counts[which] += n
                lock.unlock()
            }
        }.start()
    }
    copy(pa, pb, 0)
    copy(pb, pa, 1)
    let start = DispatchTime.now().uptimeNanoseconds
    say("garden: \(a) and \(b) are linked")
    let seconds = timed ? watchSeconds : 60
    let deadline = start + UInt64(seconds * 1_000_000_000)
    let gateways = [ga, gb], names = [a, b]
    var exited = [false, false]
    while !timed && !(exited[0] && exited[1]) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { break }
        var fds = [pollfd(fd: ga, events: Int16(POLLIN), revents: 0), pollfd(fd: gb, events: Int16(POLLIN), revents: 0)]
        if poll(&fds, 2, Int32((deadline - now) / 1_000_000 + 1)) <= 0 { continue }
        for i in 0..<2 where fds[i].revents != 0 {
            guard let r = recvRecord(gateways[i], timeoutMs: 2000) else { fail("the connection to \(names[i]) closed") }
            if r.type != AGENT_EXITED { fail("a record of type \(r.type) from \(names[i]) while linked") }
            say("garden: \(names[i]): " + exitedLine(r.payload))
            exited[i] = true
        }
    }
    if timed {
        let left = deadline - DispatchTime.now().uptimeNanoseconds
        usleep(UInt32(left / 1000))
    }
    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    lock.lock()
    let sent = counts
    lock.unlock()
    for fd in [pa, pb, ga, gb] where fd >= 0 { close(fd) }
    say("garden: \(a) to \(b): \(sent[0]) bytes; \(b) to \(a): \(sent[1]) bytes; \(ms) ms"
        + (timed ? "" : exited[0] && exited[1] ? "" : "; the time ran out"))
}

switch command {
case "boot": boot()
case "input": input()
case "load": load()
case "stop": stop()
case "cells": cells()
case "caps": caps()
case "spaces": spaces()
case "tree": tree()
case "test": test()
case "ping": pingCommand()
case "halt": halt()
case "console": showConsole(lines)
case "link": link()
default: fail(usage)
}
