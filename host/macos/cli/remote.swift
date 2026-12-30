// host/macos/cli/remote.swift: an instance on another machine, named
// <host>/<name> (docs/m6.md 7, "An instance on another machine").
//
// <host> is a destination of the person's own ssh, which finds the machine
// and authenticates both ends. There is no listener of Garden's. The client
// runs one command there, garden host, whose five requests are what the host
// itself answers: instances, boot, halt, console and connect. connect turns
// the session's input and output into a connection to the instance's agent
// socket, which carries the records of cell/agent.h as a local one does, so
// everything the gateway answers is the code of port.swift, unchanged.
//
// Neither side falls back to an instance of the client's machine, and
// nothing is sent twice: a request whose reply is lost has an unknown
// outcome, which the caller inspects.
import Foundation

// The words of a request are split at spaces by the far side and never
// quoted: a shell there, or the forced command's own reading of
// SSH_ORIGINAL_COMMAND, then sees the same words as were sent.
private func plainWord(_ s: String) -> Bool {
    !s.isEmpty && s.utf8.allSatisfy { c in
        (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || "._-/=:,+@".utf8.contains(c)
    }
}

// A host as ssh takes it, an alias of ~/.ssh/config or <user>@<machine>. One
// that starts with a hyphen would be an option of ssh's.
func remoteHost(_ s: String) throws -> String {
    guard plainWord(s), !s.contains("/"), !s.hasPrefix("-") else { throw Failure("not a host for ssh: \"\(s)\"") }
    return s
}

private func startHost(_ host: String, _ words: [String], input: FileHandle, output: Any) throws -> (process: Process, errors: FileHandle) {
    for w in words where !plainWord(w) { throw Failure("\"\(w)\": a word for \(host) has only letters, digits and ._-/=:,+@") }
    // A file and not a pipe: a connection that ssh shares and keeps
    // (ControlPersist) may hold the descriptor after this command ends.
    var name = Array((NSTemporaryDirectory() + "garden-ssh.XXXXXX").utf8CString)
    let fd = mkstemp(&name)
    guard fd >= 0 else { throw Failure("cannot make a file for ssh's messages: \(String(cString: strerror(errno)))") }
    unlink(name)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let errors = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env") // the person's ssh, by PATH
    // No question to a terminal, no forwarding the person's configuration
    // may ask for, and a silent path is given up after 15 seconds.
    p.arguments = ["ssh", "-T", "-a", "-x", "-o", "BatchMode=yes", "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=10",
                   "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "--", host, "garden", "host"] + words
    p.standardInput = input
    p.standardOutput = output
    p.standardError = errors
    try p.run()
    return (p, errors)
}

// What ssh or the host's garden said on its way out.
private func hostFailure(_ host: String, _ p: Process, _ errors: FileHandle) -> Failure {
    p.waitUntilExit()
    try? errors.seek(toOffset: 0)
    var said = String(decoding: (try? errors.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if said.hasPrefix("garden: ") { said = String(said.dropFirst(8)) }
    if said.isEmpty { said = "ended with status \(p.terminationStatus) and no message" }
    switch p.terminationStatus {
    case 255: return Failure("no connection to \(host), or it was lost: \(said)", lost: true) // ssh's own status
    case 127: return Failure("\(host) runs no garden for this login: \(said)")
    default: return Failure("\(host): \(said)")
    }
}

// One request that the host answers in text.
func askHost(_ host: String, _ words: [String]) throws -> [String] {
    let output = Pipe()
    let (p, errors) = try startHost(host, words, input: .nullDevice, output: output)
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    if words.first == "boot" { failureExitStatus = p.terminationStatus == 2 ? 2 : 1 }
    guard p.terminationStatus == 0 else {
        let e = hostFailure(host, p, errors)
        let changes = e.lost && ["boot", "halt"].contains(words[0])
        throw changes ? Failure(e.message + ". If \(host) took the request its outcome is unknown: see garden instances \(host)", lost: true) : e
    }
    return text.split(separator: "\n").map(String.init)
}

func remoteInstances(_ host: String) throws -> [String] {
    try askHost(try remoteHost(host), ["instances"]).map { host + "/" + $0 }
}

// The agent stream. The host's first record says that the instance's socket
// is open there: a failure before it means that no request was sent.
func connectRemote(_ host: String, _ name: String) throws -> Int32 {
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure("cannot make a socket for ssh") }
    let far = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    var ours = true
    defer { if ours { close(pair[0]) } }
    var one: Int32 = 1, size = Int32(AGENT_RECORD_MAX)
    for fd in pair {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        for option in [SO_SNDBUF, SO_RCVBUF] where setsockopt(fd, SOL_SOCKET, option, &size, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            throw Failure("cannot size the socket for ssh")
        }
    }
    guard setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
        throw Failure("cannot configure the socket for ssh")
    }
    let (p, errors) = try startHost(host, ["connect", name], input: far, output: far)
    try far.close()
    guard let first = readExactly(pair[0], opened.count, timeoutMs: 30_000, until: .max) else {
        if !streamEnded(pair[0]) {
            p.terminate()
            throw Failure("\(host) did not open a connection to \(name) within 30 s")
        }
        throw hostFailure(host, p, errors)
    }
    guard first == opened else {
        p.terminate()
        throw Failure("\(host) answered with something else than garden host: does its shell print at login?")
    }
    _ = fcntl(pair[0], F_SETFL, fcntl(pair[0], F_GETFL) | O_NONBLOCK) // as connectPath
    ours = false
    return pair[0]
}

// A WAITING of no milliseconds, which recvRecord passes over.
private let opened = le32(AGENT_WAITING) + le32(4) + le32(0)

// ---- The host's side ---------------------------------------------------------

// garden host <request>, or, as the forced command of a key in
// authorized_keys, garden host only <name>...: then the request is the one
// sshd puts in SSH_ORIGINAL_COMMAND and names those instances alone. That
// keeps a key to its names, not in a sandbox: the agent port can replace the
// system, which has the checkout as a writable share (docs/m6.md 7). A name that is not among them is refused in the same words whether
// the instance exists or not.
func hostCommand(_ given: [String]) throws {
    var words = given
    var only: [String]?
    if words.first == "only" {
        only = Array(words.dropFirst())
        let asked = (ProcessInfo.processInfo.environment["SSH_ORIGINAL_COMMAND"] ?? "").split(separator: " ").map(String.init)
        guard asked.starts(with: ["garden", "host"]) else { throw Failure("this key runs garden host and nothing else") }
        words = Array(asked.dropFirst(2))
    }
    if words.first == "boot" { failureExitStatus = 2 }
    // Another client than ours may have sent these, over ssh's own command line.
    for w in words where !plainWord(w) { throw Failure("a word has only letters, digits and ._-/=:,+@") }
    if words == ["instances"] {
        for info in try instances(held: [:]) where only?.contains(info.name) ?? true { say(info.line) }
        return
    }
    guard words.count >= 2 else { throw Failure("garden host instances | boot|halt|console|connect <name> [words]") }
    let name = words[1], more = Array(words.dropFirst(2))
    if let only, !only.contains(name) { throw Failure("this key may not manage \(name)") }
    let instance = try Instance(name)
    guard instance.host == nil else { throw Failure("\(name) is on another machine still: name its host") }
    guard standalone || instanceNames().contains(name) else { throw Failure("there is no instance \(name) here") }
    switch words[0] {
    case "boot":
        // The system is the one the instance's boot space holds. A line of
        // binaries reads this machine's files, and is for a command here.
        guard standalone || FileManager.default.fileExists(atPath: instance.storePath) else {
            throw Failure("\(name) has no store of its own to boot from")
        }
        var spec = try bootSpec(more)
        guard spec.binaries.isEmpty, !spec.console, spec.options.allSatisfy({ $0.hasPrefix("system=") }) else {
            throw Failure("a boot from another machine takes system=<root> and how to run it, not binaries or their options")
        }
        for root in spec.options where (try? parseHash(String(root.dropFirst(7)))) == nil {
            throw Failure("\(root): system=<root>, all 64 digits of its hash")
        }
        if standalone && spec.size == "1" { spec.size = nil } // Garden.app's window is what it always has
        // Whoever asks is not at this display: a window is by request.
        if !standalone && spec.size == nil && !spec.background { spec.offscreen = true }
        try bootAndSay(instance, spec)
    case "halt": try haltAndSay(instance, more)
    case "console":
        guard more.count == 1, let n = Int(more[0]), n > 0 else { throw Failure("garden host console <name> <lines>") }
        for line in try console(instance, n) { say(line) }
    case "connect":
        guard more.isEmpty else { throw Failure("garden host connect <name>") }
        try carry(instance)
    default: throw Failure("garden host has no request \(words[0])")
    }
}

// Bytes both ways between this process and the instance's agent socket until
// either end closes. The gateway may still be booting or absent, which the
// client's ping finds out as it does on its own machine.
private func carry(_ instance: Instance) throws {
    let c = try connect(instance, probe: false)
    _ = fcntl(c.fd, F_SETFL, fcntl(c.fd, F_GETFL) & ~O_NONBLOCK)
    guard writeAll(1, opened, opened.count) else { return }
    func copy(_ from: Int32, _ to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true { // Bound: the connection
            let n = read(from, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 || !writeAll(to, buffer, n) { return }
        }
    }
    Thread { copy(0, c.fd); exit(0) }.start() // the client is gone
    copy(c.fd, 1)
}

// ---- The client's side of the subcommands --------------------------------------

// The subcommands that are the host's to answer: true when this was one.
// What needs the instance's files or process is refused by name.
func remoteCommand(_ command: String, _ instance: Instance, _ words: [String], lines: Int) throws -> Bool {
    guard let host = instance.host else { return false }
    switch command {
    case "boot", "halt":
        for line in try askHost(host, [command, instance.there] + words) { say(line) }
    case "console":
        for line in try askHost(host, [command, instance.there, String(lines)]) { say(line) }
    case "try", "agent": throw Failure("garden \(command) is for an instance of this machine, not \(instance.name)")
    default: return false
    }
    return true
}
