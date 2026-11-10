// tools/garden/main.swift: the Mac's program for Garden from the outside
// (docs/m6.md 7). It boots instances of Garden through vzrun, speaks the
// agent port's records (cell/agent.h) to the gateway cell, and speaks MCP
// to an agent. One program, one implementation of the records: port.swift
// has them and every operation as data, this file is the subcommands that
// print, mcp.swift the server that answers in JSON.
//
//   garden boot [-n <name>] [offscreen=1|background=1] [incognito=1] [display=<W>x<H>] [name=value]... <image.bin>...
//   garden ping [-n <name>] [-c <count>]
//   garden input [-n <name>] "<event>"... | -f <file>
//   garden load [-n <name>] [-w <seconds>] <image.bin> [client]
//   garden push [-n <name>] <image.bin>
//   garden start [-n <name>] [-w <seconds>] <hash> <label> [client]
//   garden images|collect [-n <name>]
//   garden pin [-n <name>] <name> <hash>
//   garden unpin [-n <name>] <name>
//   garden stop [-n <name>] [-w <seconds>] <cell>
//   garden cells|spaces|tree [-n <name>]
//   garden caps [-n <name>] <cell>
//   garden instances
//   garden halt [-n <name>]
//   garden console [-n <name>] [-l <lines>]
//   garden test [-n <name>]
//   garden link [-w <seconds>] <a> <b>
//   garden mcp
//
// An instance is a vzrun process: its console in _build/<name>.console,
// its socket at _build/<name>.sock, its pid in _build/<name>.pid, its
// store in _build/<name>.store.img (the default instance, garden, shares
// run.sh's _build/store.img) and, booted with peer=<cell>, its peer
// socket at _build/<name>.peer.sock, which garden link joins to another
// instance's (docs/kvts.md 5). The repository is the one this binary was
// built into, as _build/garden.
import Foundation

let usage = "usage: garden boot|ping|input|load|push|start|images|pin|unpin|collect|stop|cells|caps|spaces|tree|instances|halt|console|test|link|mcp [-n <name>] [-c <count>] [-l <lines>] [-f <file>] [-w <seconds>] [args...]"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("garden: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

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

func showConsole(_ instance: Instance, _ n: Int) {
    for line in consoleTail(instance, n) { say("  " + line) }
}

// garden boot: a window in the foreground, unless offscreen=1 (no window,
// sv's memory display, as the tests run) or background=1 (the window
// without the keyboard); display=<W>x<H> sizes it; incognito=1 runs on a
// clone of the store image that the run throws away; every other name=value
// word is sv's, and the rest are the images.
func bootCommand(_ instance: Instance) throws {
    var spec = BootSpec()
    for a in rest {
        switch a {
        case "offscreen=1": spec.offscreen = true
        case "background=1": spec.background = true
        case "incognito=1": spec.incognito = true
        case "display=1": break // the default
        default:
            for word in ["offscreen=", "background=", "incognito="] where a.hasPrefix(word) { throw Failure("\(a): \(word)1 or nothing") }
            if a.hasPrefix("display=") {
                spec.size = String(a.dropFirst("display=".count))
            } else if a.contains("=") {
                spec.options.append(a)
            } else {
                spec.images.append(a)
            }
        }
    }
    let r = try boot(instance, spec)
    close(r.connection.fd)
    if let path = r.created { say("garden: created \(path) (sparse, 8193 extents of 2 MiB)") }
    say("garden: \(name) is up as pid \(r.pid) after \(r.ms) ms; pong in \(r.us) us")
    showConsole(instance, lines)
}

func pingCommand(_ instance: Instance) throws {
    let c = try connect(instance)
    defer { close(c.fd) }
    var times: [UInt64] = []
    for _ in 0..<count {
        guard let us = try ping(c, timeoutMs: 2000) else { throw Failure("no pong from \(name) within 2 s") }
        times.append(us)
    }
    if count == 1 {
        say("garden: pong in \(times[0]) us")
    } else {
        let mean = times.reduce(0, +) / UInt64(times.count)
        say("garden: \(count) pongs: min \(times.min()!), mean \(mean), max \(times.max()!) us")
    }
}

func inputCommand(_ instance: Instance) throws {
    let c = try connect(instance)
    defer { close(c.fd) }
    if let path = file {
        say("garden: " + (try replay(c, file: path)).line)
    } else {
        if rest.isEmpty { throw Failure("garden input \"<event>\"... or -f <file>") }
        let us = try input(c, events: rest)
        say("garden: \(rest.count) records taken in \(us) us")
    }
}

// "client" after a load's or a start's other words, or nothing.
func clientWord(_ words: ArraySlice<String>) throws -> Bool {
    var client = false
    for a in words {
        if a == "client" { client = true } else { throw Failure("\(a): not client") }
    }
    return client
}

// A started cell, for a client its first frame, and with -w its end if it
// comes within the seconds.
func followStart(_ c: Connection, cell: UInt32, client: Bool) throws {
    if client {
        if let f = try firstFrame(c, seconds: 2, cell: cell) { say("garden: " + f.line) } else { say("garden: no frame with cell \(cell) in it within 2 s") }
    }
    if watchSeconds > 0, let x = try watchExited(c, seconds: watchSeconds, cell: cell) { say("garden: " + x.line) }
}

// garden load <image> [client]: a push and a start under /garden/<path>:
// the cell's index and, for a client, its first frame.
func loadCommand(_ instance: Instance) throws {
    guard let path = rest.first else { throw Failure("garden load <image.bin> [client]") }
    let client = try clientWord(rest.dropFirst())
    let c = try connect(instance)
    defer { close(c.fd) }
    let r = try load(c, image: path, client: client)
    say("garden: " + r.line)
    try followStart(c, cell: r.cell, client: client)
}

// garden start <hash> <label> [client]: a cell from the cache.
func startCommand(_ instance: Instance) throws {
    guard rest.count >= 2 else { throw Failure("garden start <hash> <label> [client]") }
    let client = try clientWord(rest.dropFirst(2))
    let c = try connect(instance)
    defer { close(c.fd) }
    let r = try start(c, hash: rest[0], label: rest[1], client: client)
    say("garden: " + r.line)
    try followStart(c, cell: r.cell, client: client)
}

// garden stop <cell>: the cell ends as if it had exited; its EXITED is
// waited for, so the command says how it went.
func stopCommand(_ instance: Instance) throws {
    guard let first = rest.first, let cell = UInt32(first) else { throw Failure("garden stop <cell>") }
    let c = try connect(instance)
    defer { close(c.fd) }
    try stop(c, cell: cell)
    if let x = try watchExited(c, seconds: max(watchSeconds, 2), cell: cell) { say("garden: " + x.line) }
}

func capsCommand(_ instance: Instance) throws {
    guard let first = rest.first, let cell = UInt32(first) else { throw Failure("garden caps <cell>") }
    let c = try connect(instance)
    defer { close(c.fd) }
    let list = try caps(c, cell)
    for cap in list { say(cap.line) }
    say("garden: \(list.count) capabilities")
}

func withConnection(_ instance: Instance, _ body: (Connection) throws -> Void) throws {
    let c = try connect(instance)
    defer { close(c.fd) }
    try body(c)
}

// ---- The link (docs/kvts.md 1, 5) ------------------------------------------

// Bytes between the peer ports of two instances, each way: without -w,
// until a cell of each has exited, which their gateways say on the agent
// sockets the link holds meanwhile, or 60 seconds pass; with -w, for that
// many seconds, the agent sockets left to other commands, so that a
// garden load may run beside the link. Then how many bytes went.
func linkCommand() throws {
    guard rest.count == 2 else { throw Failure("garden link <a> <b>") }
    let a = try Instance(rest[0]), b = try Instance(rest[1])
    guard let pa = try connectPath(a.peerSocketPath) else { throw Failure("\(a.name) has no peer port: boot it with peer=<cell>") }
    guard let pb = try connectPath(b.peerSocketPath) else { throw Failure("\(b.name) has no peer port: boot it with peer=<cell>") }
    // The copy threads block on the sockets: connectPath makes them
    // non-blocking for the agent's records (sendRecord), not for a relay.
    for fd in [pa, pb] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK) }
    let timed = watchSeconds > 0
    var gateways: [Connection] = []
    if !timed {
        for x in [a, b] {
            guard let fd = try connectSocket(x) else { throw Failure("\(x.name) is not running: no agent socket") }
            gateways.append(Connection(instance: x, fd: fd))
        }
    }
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
    say("garden: \(a.name) and \(b.name) are linked")
    let seconds = timed ? watchSeconds : 60
    let deadline = start + UInt64(seconds * 1_000_000_000)
    var exited = [false, false]
    while !timed && !(exited[0] && exited[1]) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { break }
        var fds = gateways.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
        if poll(&fds, nfds_t(fds.count), Int32((deadline - now) / 1_000_000 + 1)) <= 0 { continue }
        for i in 0..<2 where fds[i].revents != 0 {
            let who = gateways[i].instance.name
            guard let r = try recvRecord(gateways[i], timeoutMs: 2000) else { throw Failure("the connection to \(who) closed") }
            if r.type != AGENT_EXITED { throw Failure("a record of type \(r.type) from \(who) while linked") }
            say("garden: \(who): " + (try parseExited(r.payload)).line)
            exited[i] = true
        }
    }
    if timed, DispatchTime.now().uptimeNanoseconds < deadline {
        usleep(UInt32((deadline - DispatchTime.now().uptimeNanoseconds) / 1000))
    }
    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    lock.lock()
    let sent = counts
    lock.unlock()
    for fd in [pa, pb] + gateways.map({ $0.fd }) { close(fd) }
    say("garden: \(a.name) to \(b.name): \(sent[0]) bytes; \(b.name) to \(a.name): \(sent[1]) bytes; \(ms) ms"
        + (timed || (exited[0] && exited[1]) ? "" : "; the time ran out"))
}

do {
    let instance = try Instance(name)
    switch command {
    case "boot": try bootCommand(instance)
    case "ping": try pingCommand(instance)
    case "input": try inputCommand(instance)
    case "load": try loadCommand(instance)
    case "push":
        guard rest.count == 1 else { throw Failure("garden push <image.bin>") }
        try withConnection(instance) { c in say("garden: " + (try push(c, image: rest[0])).line) }
    case "start": try startCommand(instance)
    case "images":
        try withConnection(instance) { c in
            let l = try images(c)
            for line in l.lines { say(line) }
            say("garden: \(l.images.count) images, \(l.pins.count) pins")
        }
    case "pin":
        guard rest.count == 2 else { throw Failure("garden pin <name> <hash>") }
        try withConnection(instance) { c in try pin(c, name: rest[0], hash: rest[1]) }
        say("garden: \(rest[0]) pins \(rest[1])")
    case "unpin":
        guard rest.count == 1 else { throw Failure("garden unpin <name>") }
        try withConnection(instance) { c in try unpin(c, name: rest[0]) }
        say("garden: \(rest[0]) unpinned")
    case "collect":
        try withConnection(instance) { c in
            let r = try collect(c)
            say("garden: \(r.deleted) images deleted in \(r.us) us")
        }
    case "stop": try stopCommand(instance)
    case "cells":
        try withConnection(instance) { c in for cell in try cells(c) { say(cell.line) } }
    case "caps": try capsCommand(instance)
    case "spaces":
        try withConnection(instance) { c in
            let list = try spaces(c)
            for space in list { say(space.line) }
            say("garden: \(list.count) spaces")
        }
    case "tree":
        try withConnection(instance) { c in for line in try tree(c).lines { say(line) } }
    case "instances":
        for info in try instances(held: [:]) { say(info.line) }
    case "test":
        try withConnection(instance) { c in for line in try test(c) { say("garden: " + line) } }
    case "halt":
        try halt(try connect(instance))
        say("garden: \(name) halted")
        showConsole(instance, lines)
    case "console": showConsole(instance, lines)
    case "link": try linkCommand()
    case "mcp": serveMCP()
    default: fail(usage)
    }
} catch let e as Failure {
    fail(e.message)
}
