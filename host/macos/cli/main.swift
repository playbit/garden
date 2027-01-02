// host/macos/cli/main.swift: the Mac's program for Garden from the outside
// (docs/m6.md 7). It boots instances of Garden through vzrun, speaks the
// agent port's records (cell/agent.h) to the gateway cell, and speaks MCP
// to an agent. One program, one implementation of the records: port.swift
// has them and every operation as data, this file is the subcommands that
// print, mcp.swift the server that answers in JSON.
//
//   garden boot [-n <name>] [display=1|background=1|offscreen=1] <source-hash>
//   garden boot [-n <name>] [offscreen=1|background=1] [incognito=1] [display=<W>x<H>] [name=value]... [<binary>...]
//   garden ping [-n <name>] [-c <count>]
//   garden input [-n <name>] "<event>"... | -f <file>
//   garden load [-n <name>] [-w <seconds>] <binary> [client] [clipboard] [vault] [discard] [ram=<MiB>]
//   garden push [-n <name>] <binary>
//   garden start [-n <name>] [-w <seconds>] <hash-or-name> <label> [runtime=<hash> [at=<where>]] [client] [clipboard] [vault] [discard] [ram=<MiB>]
//   garden binaries|collect [-n <name>]
//   garden pin [-n <name>] <name> <hash>
//   garden unpin [-n <name>] <name>
//   garden retire [-n <name>] <data-label>
//   garden stop [-n <name>] [-w <seconds>] <cell> [<incarnation>]
//   garden pause|resume [-n <name>] <cell>
//   garden build [-n <name>] <app> [<where>]
//   garden run [-n <name>] [-w <seconds>] <program> [<where>] [client]
//   garden stage [-n <name>] <source-hash> [if=<review-hash>]
//   garden stage [-n <name>] bedrock=<x> init=<x> [compositor=<x>] gateway=<x> [replicator=<x> [storeowner=<x>]] [source=<x>] [gpu=<x>] [home=<x>] [llm=<x>] [quic=<x> gardenap=<x> vault=<x>] [clipboard=<x>] [fs=<x> [fsclient=<x>]]
//   garden roots [-n <name>] [home|<source-hash>]
//   garden good [-n <name>]
//   garden src [-n <name>] <operation> [words]
//   garden src [-n <name>] import [<session>] <directory> | export [<where>] <directory>
//   garden try [-n <name>] [offscreen=1|background=1] <root>
//   garden choose [-n <name>] <trial-binding> if=<review-hash>
//   garden activate [-n <name>] <root>
//   garden cells|spaces [-n <name>]
//   garden tree [-n <name>] [glyphs]
//   garden caps [-n <name>] <cell>
//   garden instances [<host>]
//   garden halt [-n <name>] [cut=1]
//   garden console [-n <name>] [-l <lines>]
//   garden test [-n <name>]
//   garden link [-w <seconds>] <a> <b>
//   garden mcp | garden mcp graph [-n <name>] | garden mcp project thread=<n> [-n <name>]
//   garden agent [-n <name>] [incognito=1]
//   garden host instances | boot|halt|console|connect <name> [words]
//   garden host only <name>...
//
// <name> can be <host>/<name>, an instance of another machine that ssh
// reaches, whose garden host answers (remote.swift).
//
// The flags are taken wherever they stand on the line, and "--" ends them:
// what follows is words, a text that looks like a flag among them, which is
// how a program passes a text it did not write (garden thread -n x -- say 2
// "$text").
//
// An instance is a vzrun process: its console in _build/<name>.console,
// its socket at _build/<name>.sock, its pid in _build/<name>.pid, its
// store in _build/<name>.store.img (the default instance, garden, shares
// run.sh's _build/store.img) and its peer
// socket at _build/<name>.peer.sock, which garden link joins to another
// instance's (docs/kvts.md 5). The repository is the one this binary was
// built into, as _build/Garden.app/Contents/MacOS/garden, which
// _build/garden links to. In a Garden.app that runs by itself (docs/vzrun.md
// 9) there is none: the one instance, garden, is the app as a double click
// starts it, its files are in the profile (GARDEN_PROFILE's directory, the
// one the app names or ~/.garden), which stands in for the repository's, and
// what needs a repository, the binaries and options of a boot's line, is
// refused; a program is built from the instance's source graph (mcp.swift).
// A boot with no binary boots a root out of the instance's boot space
// (docs/store.md, "The boot space"), which
// stage, roots, try, choose, activate and good work on. src is an operation on
// the instance's source graph, which its source cell holds: the
// operations of lang graph <store> (lang/cmdgraph.c), its words, its
// output and its exit status, and the mirror's import and export of a
// directory (docs/source.md 6 and 7; source.swift).
import Foundation
import CryptoKit

let usage = "usage: garden boot|ping|input|load|push|start|binaries|pin|unpin|collect|retire|stop|pause|resume|build|run|stage|roots|try|choose|activate|good|src|blob|thread|project|cells|caps|spaces|tree|shot|pixels|instances|halt|console|test|link|mcp|agent|host [-n <name>] [-c <count>] [-l <lines>] [-f <file>] [-w <seconds>] [-a <author>] [args...]"

// A direct boot can report that it never handed the instance to macOS.
// Once open is running, the VM can outlive both open and this command.
var failureExitStatus: Int32 = CommandLine.arguments.dropFirst().first == "boot" ? 2 : 1

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("garden: " + message + "\n").data(using: .utf8)!)
    exit(failureExitStatus)
}

#if GARDEN_MIRROR_TEST
if CommandLine.arguments.dropFirst() == ["test-mirror-root"] {
    do { try testMirrorRoot(); exit(0) }
    catch { fail(String(describing: error)) }
}
#endif

// run.sh chooses the bare or init boot before an instance exists.
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--binary-needs-resources" {
    do {
        let image = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]), options: .mappedIfSafe)
        print(try executableHasBlobs(image) ? "1" : "0")
        exit(0)
    } catch { fail(String(describing: error)) }
}

// Everything garden works on is the repository's: the kernel and the binaries
// it boots, the share, and the instances' files under _build. A Garden.app
// that runs by itself has no repository and what it boots within it
// (port.swift, standalone); a path is then the caller's.
if !standalone {
    if URL(fileURLWithPath: bundle).deletingLastPathComponent().lastPathComponent != "_build" {
        fail("\(bundle) is not in a repository's _build and holds no disk of its own: garden boots what the repository that built it holds, or the disk of a Garden.app that host/macos/package.sh made")
    }
    if !FileManager.default.changeCurrentDirectoryPath(repo) {
        fail("cannot enter \(repo)")
    }
}

var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty { fail(usage) }
let command = args.removeFirst()
var name = "garden"
var named = false // -n was given
var count = 1
var lines = 20
var file: String? = nil
var watchSeconds = 0.0
var author: String? = nil // garden thread say's and note's
var rest: [String] = []
var i = 0
while i < args.count {
    let a = args[i]
    if (a == "-n" || a == "-c" || a == "-l" || a == "-f" || a == "-w" || a == "-a") && i + 1 >= args.count { fail("\(a) needs a value") }
    switch a {
    case "-n": name = args[i + 1]; named = true; i += 2
    case "-f": file = args[i + 1]; i += 2
    case "-a": author = args[i + 1]; i += 2
    case "-w": guard let v = Double(args[i + 1]), v >= 0 else { fail("-w: not a number of seconds") }; watchSeconds = v; i += 2
    case "-c": guard let v = Int(args[i + 1]), v > 0 else { fail("-c: not a count") }; count = v; i += 2
    case "-l": guard let v = Int(args[i + 1]), v > 0 else { fail("-l: not a count") }; lines = v; i += 2
    case "--": rest.append(contentsOf: args[(i + 1)...]); i = args.count // what follows is words, a text that looks like a flag too
    default: rest.append(a); i += 1
    }
}

func showConsole(_ instance: Instance, _ n: Int) {
    for line in consoleTail(instance, n) { say("  " + line) }
}

// garden boot: a window in the foreground, unless offscreen=1 (no window,
// the compositor's frames on Bedrock's Display, as the tests run) or background=1 (the window
// without the keyboard); display=<W>x<H> sizes it; incognito=1 runs on a
// clone of the store image that the run throws away; service=0 leaves out
// the agent service that vzrun otherwise starts beside the instance
// (agent.swift); every other name=value
// word is Bedrock's, but mem=<MiB>, wgpu=null and pause=<seconds>, which are vzrun's, and
// the rest are the binaries; with none, the instance boots a root of its
// boot space, current's or system=<root>'s.
func bootSpec(_ words: [String]) throws -> BootSpec {
    var spec = BootSpec()
    for a in words {
        switch a {
        case "console=1": spec.console = true
        case "offscreen=1": spec.offscreen = true
        case "background=1": spec.background = true
        case "incognito=1": spec.incognito = true
        case "service=0": spec.service = false
        case "buildport=0": spec.buildPort = false
        case "network=0": spec.network = false
        default:
            for word in ["console=", "offscreen=", "background=", "incognito="] where a.hasPrefix(word) { throw Failure("\(a): \(word)1 or nothing") }
            if a.hasPrefix("buildport=") { throw Failure("use buildport=0 to boot without the installation key and compiler") }
            if a.hasPrefix("service=") { throw Failure("\(a): service=0, which leaves the agent service out, or nothing") }
            // vzrun's word and run.sh's, which Bedrock would take and ignore.
            if a.hasPrefix("fullscreen=") { throw Failure("\(a): garden boot has no fullscreen=; the window's green button makes it so") }
            // Bedrock's own store= names its device, which the boot gives it: a
            // store=<GiB> from before the store grew would reach Bedrock as a path.
            if a.hasPrefix("store=") { throw Failure("\(a): garden boot has no store=; the store's volume grows as it fills (docs/store.md)") }
            if a.hasPrefix("mem=") {
                guard !standalone, spec.memoryMiB == nil, let n = UInt32(a.dropFirst(4)), n > 0 else {
                    throw Failure("\(a): use mem=<MiB> once with a positive size in a checkout")
                }
                spec.memoryMiB = n
            } else if a.hasPrefix("display=") {
                spec.size = String(a.dropFirst("display=".count))
            } else if a.contains("=") {
                spec.options.append(a)
            } else {
                spec.binaries.append(a)
            }
        }
    }
    return spec
}

func bootCommand(_ instance: Instance) throws {
    var spec = try bootSpec(rest)
    if spec.binaries.count == 1, let word = spec.binaries.first, let hash = bootSourceHash(word) {
        try bootSource(instance, hash, spec)
        return
    }
    if spec.size == "1" && !spec.console { spec.size = nil } // already the default
    try bootAndSay(instance, spec)
}

func bootAndSay(_ instance: Instance, _ spec: BootSpec) throws {
    let r = try boot(instance, spec, didSpawnOpen: { failureExitStatus = 1 })
    close(r.connection.fd)
    if let path = r.created { say("garden: created \(path) (sparse, 1 TiB)") }
    say("garden: \(instance.name) is up as pid \(r.pid) after \(r.ms) ms; pong in \(r.us) us")
    showConsole(instance, lines)
}

// garden halt: an orderly end, or none: a gateway that does not answer
// leaves the instance as it is, for cut=1 to end by hand.
func haltAndSay(_ instance: Instance, _ words: [String]) throws {
    if words == ["cut=1"] {
        try cutPower(instance)
        say("garden: \(instance.name) ended as by a power cut, not halted")
    } else {
        guard words.isEmpty else { throw Failure("garden halt [-n <name>] [cut=1]") }
        do { try halt(try connect(instance)) }
        catch let e as Failure where readPid(instance).map(alive) ?? false {
            guard let fd = try? connectSocket(instance) else {
                throw Failure(e.message + ". Its pid file names a live process: it is still starting, or the number is another process's by now")
            }
            close(fd)
            throw Failure(e.message + ". It still runs: garden halt cut=1 ends it as a power cut does")
        }
        say("garden: \(instance.name) halted")
    }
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

// "client", "discard" and "ram=<MiB>" after a load's or a start's other
// words, or nothing: a client of the compositor, a development start
// (docs/lang.md 3, "A type that changed"), and the share of memory of the
// cell's slot, for it and the cells spawned under it, their RAM, their
// Memory objects and their capability tables together, where init gives
// one that names none a half of the machine (apps/init.c, START_SHARE_PART).
func startWords(_ words: ArraySlice<String>) throws -> (client: Bool, discard: Bool, clipboard: Bool, vault: Bool, ramMiB: UInt32) {
    var client = false
    var discard = false
    var clipboard = false
    var vault = false
    var ramMiB: UInt32 = 0
    for a in words {
        if a == "client" {
            client = true
        } else if a == "vault" {
            vault = true
        } else if a == "clipboard" {
            clipboard = true
        } else if a == "discard" {
            discard = true
        } else if a.hasPrefix("ram=") {
            guard let n = UInt32(a.dropFirst(4)), ramShareValid(n) else { throw Failure("\(a): \(ramShareRule)") }
            ramMiB = n
        } else {
            throw Failure("\(a): expected client, clipboard, vault, discard or ram=<MiB>")
        }
    }
    return (client, discard, clipboard, vault, ramMiB)
}

// A started cell, for a client its first frame, and with -w its end if it
// comes within the seconds.
func followStart(_ c: Connection, cell: UInt32, incarnation: UInt64, client: Bool, name: String) throws {
    let result = try observeStart(c, cell: cell, incarnation: incarnation, client: client, name: name, wait: watchSeconds)
    if let error = result.inspectionError {
        say("garden: first-frame inspection failed: " + error.message)
    } else if client {
        say("garden: " + (result.frame?.line ?? "no frame with cell \(cell) in it within 2 s"))
    }
    if watchSeconds > 0 {
        if let x = result.end {
            say("garden: " + x.line)
        } else {
            say("garden: cell \(cell), incarnation \(incarnation): outcome unknown")
        }
    }
}

// garden load <binary> [client] [clipboard] [vault] [discard] [ram=<MiB>]: a push and a start under
// /garden/<path>: the cell's index and, for a client, its first frame.
func loadCommand(_ instance: Instance) throws {
    guard let path = rest.first else { throw Failure("garden load <binary> [client] [clipboard] [vault] [discard] [ram=<MiB>]") }
    let w = try startWords(rest.dropFirst())
    let c = try connect(instance)
    defer { close(c.fd) }
    let r = try load(c, binary: path, client: w.client, discard: w.discard, clipboard: w.clipboard, vault: w.vault, ramMiB: w.ramMiB, watch: watchSeconds > 0)
    say("garden: " + r.line)
    try followStart(c, cell: r.cell, incarnation: r.incarnation, client: w.client, name: r.name)
}

// With an explicit runtime the gateway links the named G app and starts
// it in the same turn, before another client can collect the new pair.
func startCommand(_ instance: Instance) throws {
    guard rest.count >= 2 else { throw Failure("garden start <hash-or-name> <label> [runtime=<hash> [at=<where>]] [client] [clipboard] [vault] [discard] [ram=<MiB>]") }
    var options = rest.dropFirst(2)
    var selection: SourceRequest?
    if let option = options.first, option.hasPrefix("runtime=") {
        let hash = try parseHash(String(option.dropFirst(8)))
        options = options.dropFirst()
        var at = "main"
        if let option = options.first, option.hasPrefix("at=") {
            at = String(option.dropFirst(3))
            options = options.dropFirst()
        }
        selection = SourceRequest(kind: SOURCE_BUILD, flags: SOURCE_LINK, at: at, name: rest[0], other: hashHex(hash[...]))
    }
    let w = try startWords(options)
    let c = try connect(instance, probe: selection == nil)
    defer { close(c.fd) }
    let r = try start(c, hash: rest[0], label: rest[1], client: w.client, discard: w.discard,
                      clipboard: w.clipboard, vault: w.vault, ramMiB: w.ramMiB, selection: selection, watch: watchSeconds > 0)
    if selection != nil { say("garden: linked \(r.hash)") }
    for line in r.lines { say("garden: " + line) }
    try followStart(c, cell: r.cell, incarnation: r.incarnation, client: w.client, name: r.label)
}

func stopCommand(_ instance: Instance) throws {
    guard (1...2).contains(rest.count), let cell = UInt32(rest[0]), watchSeconds.isFinite else {
        throw Failure("garden stop <cell> [<incarnation>]")
    }
    var incarnation: UInt64?
    if rest.count == 2 {
        guard let id = UInt64(rest[1]), id != 0 else { throw Failure("expected a positive incarnation") }
        incarnation = id
    }
    try withConnection(instance) { c in
        let result = try stop(c, cell: cell, incarnation: incarnation, seconds: max(watchSeconds, 2))
        say("garden: " + result.line)
    }
}

// garden pause <cell>, garden resume <cell>: the cell paused, running no
// instruction and keeping all it holds, or resumed (cell/sys.h, "Pausing a
// cell"); what became of it, or init's reason for a role of the root.
func pauseCommand(_ instance: Instance, resume: Bool) throws {
    guard rest.count == 1, let cell = UInt32(rest[0]) else { throw Failure("garden \(resume ? "resume" : "pause") <cell>") }
    let c = try connect(instance)
    defer { close(c.fd) }
    say("garden: " + (try pause(c, cell: cell, resume: resume)).line)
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

// ---- The boot space (docs/store.md, "The boot space") ------------------------

func stageSource(_ c: Connection, _ digest: String, expected: String? = nil) throws -> Bool {
    let hash = try parseHash(digest)
    let bootstrap = standalone ? bundle + "/Contents/Resources/bootstrap" : "_build"
    let condition = try expected.map(parseHash) ?? []
    if expected == nil { _ = try push(c, binary: bootstrap + "/bedrock") }
    var trial: RootInfo?
    func stage() throws -> Int64 {
        try sendRecord(c, AGENT_STAGE_SOURCE, hash + condition)
        guard let result = try recvDone(c, for: AGENT_STAGE_SOURCE, timeoutMs: 2_550_000, onRecord: { type, p in
            if type == AGENT_ROOT { trial = try parseRoot(p) }
        }) else { throw unanswered(c, "the stage", 2550) }
        return result
    }
    // The checked root selects exactly one first cell before building.
    var result = try stage()
    if expected != nil {
        if result == -42 { throw Failure("installation, selection, current or trial changed since review. Inspect garden roots again") }
        if result == SYS_E_INVALID { throw Failure("conditional stage requires a verified, confirmed current system") }
        if result == INIT_E_NOBINARY || result == INIT_E_NOGBOOT {
            throw Failure("source stage failed: required boot content unavailable locally")
        }
    } else if result == INIT_E_NOBINARY || result == INIT_E_NOGBOOT {
        let image = result == INIT_E_NOGBOOT ? "bootstrap.g.bin" : "init.bin"
        _ = try push(c, binary: bootstrap + "/apps/" + image)
        // The push can collect Bedrock between staging requests.
        _ = try push(c, binary: bootstrap + "/bedrock")
        result = try stage()
    }
    if result == -39 { return false } // INIT_E_NOSOURCE
    if result == -40 { throw Failure("source stage failed: could not retain the local source closure and its blob receipts") }
    if result == -36 { throw Failure("source stage failed: a build is missing, and nothing here can make it: this boot is not a verified installation, its Source is not the one its image names, or its installation has no compiler") }
    if result == SYS_E_BUSY { throw Failure("source stage failed: source build or transfer is busy") }
    if result == -2 { throw Failure("source stage failed: incompatible Bedrock or unsupported executable") }
    if result == INIT_E_TOOBIG {
        throw Failure("source stage failed: the closure exceeds a slot limit (16 entries including services and the asset catalog, 4 MiB per G program, or a bootstrap binary too large for its region)")
    }
    if result == -6 { // SYS_E_RIGHTS
        throw Failure("source stage failed: the root requires external namespace bindings")
    }
    if result == INIT_E_ASSETS {
        throw Failure("source stage failed: cannot prepare the public boot catalog (missing or oversized resource, too many assets or invalid manifest)")
    }
    guard result == 0, let t = trial, t.slot == 2, t.sourceRoot, t.root == hashHex(hash[...]) else {
        throw Failure("source stage failed (\(result)): needs a local G root declaring its Bedrock digest, verified builds and both bootstrap binaries")
    }
    for line in t.lines { say(line) }
    return true
}

// garden stage bedrock=<x> init=<x> [compositor=<x>] gateway=<x> [replicator=<x> [storeowner=<x>]]
// [source=<x>] [gpu=<x>] [home=<x>] [llm=<x>] [quic=<x> gardenap=<x> vault=<x>] [clipboard=<x>] [fs=<x> [fsclient=<x>]]: each <x> a hash in the cache or a binary
// file, pushed first; the root's hash. The line names the roles in apps/init.c's order,
// root_keys.
func stageCommand(_ instance: Instance) throws {
    if (rest.count == 1 || rest.count == 2 && rest[1].hasPrefix("if=")) && !rest[0].contains("=") {
        let expected = rest.count == 2 ? String(rest[1].dropFirst(3)) : nil
        try withConnection(instance) { c in
            guard try stageSource(c, rest[0], expected: expected) else { throw Failure("source stage failed: incomplete local source closure") }
        }
        return
    }
    let roleKeys = ["compositor", "gateway", "replicator", "source", "gpu", "home", "quic", "gardenap", "clipboard", "fs", "fsclient", "vault", "storeowner", "llm"]
    var parts: [String: String] = [:]
    for a in rest {
        guard let eq = a.firstIndex(of: "="), (["bedrock", "init"] + roleKeys).contains(String(a[..<eq])),
            parts[String(a[..<eq])] == nil
        else { throw Failure("\(a): garden stage bedrock=<x> init=<x> [compositor=<x>] gateway=<x> [replicator=<x> [storeowner=<x>]] [source=<x>] [gpu=<x>] [home=<x>] [llm=<x>] [quic=<x> gardenap=<x> vault=<x>] [clipboard=<x>] [fs=<x> [fsclient=<x>]], each once") }
        parts[String(a[..<eq])] = String(a[a.index(after: eq)...])
    }
    guard let bedrock = parts["bedrock"], let initBinary = parts["init"], parts["gateway"] != nil else {
        throw Failure("garden stage needs bedrock=, init= and gateway=")
    }
    let roles = roleKeys.compactMap { k in parts[k].map { (key: k, binary: $0) } }
    try withConnection(instance) { c in
        let r = try stage(c, bedrock: bedrock, initBinary: initBinary, roles: roles)
        for line in r.trial.lines { say(line) }
        say("garden: staged the root \(r.trial.root) in \(r.us) us")
    }
}

// garden try <root>: a second instance, <name>-try, incognito on a clone of
// this one's store image, booted from the boot space with system=<root>.
func tryCommand(_ instance: Instance) throws {
    var words: [String] = []
    var root: String? = nil
    for a in rest {
        if a.contains("=") { words.append(a) } else if root == nil { root = a } else { throw Failure("garden try <root>") }
    }
    guard let r = root else { throw Failure("garden try <root>") }
    let trial = try Instance(instance.name + "-try")
    var spec = try bootSpec(words)
    if !spec.binaries.isEmpty { throw Failure("garden try boots no binary") }
    spec.options.append("system=" + (try hashHex(parseHash(r)[0..<32])))
    spec.incognito = true
    spec.store = instance.storePath
    spec.service = false // its Home's threads are a clone of the instance's, which the instance's service answers
    let b = try boot(trial, spec)
    close(b.connection.fd)
    say("garden: \(trial.name) is up from the root \(r) as pid \(b.pid) after \(b.ms) ms; pong in \(b.us) us")
    showConsole(trial, lines)
}

// garden activate <root>: the root made current and the instance restarted;
// then GOOD, or, when it came up from good, the failure.
func activateCommand(_ instance: Instance) throws {
    guard rest.count == 1 else { throw Failure("garden activate <root>") }
    let c = try connect(instance)
    let r: ActivateResult
    switch try activate(c, root: rest[0]) {
    case .sent(let digest):
        say("garden: sent activation for \(digest); commit unconfirmed. See \(instance.consoleHint) for the boot")
        return
    case .committed(let digest):
        say("garden: committed \(digest) to current for restart; see \(instance.consoleHint) for the boot")
        return
    case .restarted(let result): r = result
    }
    defer { close(r.connection.fd) }
    for line in r.roots.flatMap({ $0.lines }) { say(line) }
    if r.fellBack {
        throw Failure(r.fellBackLine(name, rest[0]))
    }
    say("garden: \(name) restarted from the root \(rest[0]) after \(r.ms) ms; it is current and good")
}

// ---- The source graph (docs/source.md 6 and 7) -----------------------------

// garden src <operation> [words]: lang graph <store> with the instance's
// graph in place of a file (lang/cmdgraph.c): the operation's output on
// stdout and its diagnostics on stderr as they come, a put's or a
// replace-all's text on stdin, and its status as the exit status, 0, 1, 2 or 3.
// What is refused before the operation runs, and a status below 0, which
// says the instance has no source cell or the cell refused the request,
// is said on stderr and exits 2, as lang graph's refusals do.
func srcCommand(_ instance: Instance) -> Never {
    func refuse(_ message: String) -> Never {
        FileHandle.standardError.write(("garden: " + message + "\n").data(using: .utf8)!)
        exit(2)
    }
    guard let op = rest.first, cliSourceForms.contains(where: { $0.op == op }) else { refuse(sourceUsage) }
    do {
        guard let plan = try sourcePlan(op, Array(rest.dropFirst()), text: { [UInt8](FileHandle.standardInput.readDataToEndOfFile()) }) else {
            refuse("usage: " + sourceForm(op))
        }
        let c = try connect(instance, probe: !plan.isBuild)
        let status = try sourceRun(c, plan, out: { FileHandle.standardOutput.write(Data($0)) }, err: { FileHandle.standardError.write(Data($0)) })
        close(c.fd)
        if status < 0 { refuse(sourceRefusal(c, status)) }
        if status > 3 { refuse("a status that is not lang graph's: \(status)") }
        exit(Int32(status))
    } catch let e as Failure {
        refuse(e.message)
    } catch {
        refuse("\(error)")
    }
}

// ---- The link (docs/kvts.md 1, 5) ------------------------------------------

// Forward peer traffic for the requested duration, defaulting to 60 seconds.
func linkCommand() throws {
    guard rest.count == 2 else { throw Failure("garden link <a> <b>") }
    let a = try Instance(rest[0]), b = try Instance(rest[1])
    guard a.host == nil && b.host == nil else { throw Failure("garden link joins two instances of this machine") }
    let link = try PeerLink(a.peerSocketPath, b.peerSocketPath)
    defer { link.end() }
    let start = DispatchTime.now().uptimeNanoseconds
    say("garden: \(a.name) and \(b.name) are linked")
    Thread.sleep(forTimeInterval: watchSeconds > 0 ? watchSeconds : 60)
    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    let sent = link.progress.bytes
    say("garden: \(a.name) to \(b.name): \(sent[0]) bytes; \(b.name) to \(a.name): \(sent[1]) bytes; \(ms) ms")
}

do {
    let instance = try Instance(name)
    if try remoteCommand(command, instance, rest, lines: lines) { exit(0) }
    switch command {
    case "boot": try bootCommand(instance)
    case "ping": try pingCommand(instance)
    case "input": try inputCommand(instance)
    case "load": try loadCommand(instance)
    case "push":
        guard rest.count == 1 else { throw Failure("garden push <binary>") }
        try withConnection(instance) { c in say("garden: " + (try push(c, binary: rest[0])).line) }
    case "start": try startCommand(instance)
    case "binaries":
        try withConnection(instance) { c in
            let l = try binaries(c)
            for line in l.lines { say(line) }
            say("garden: \(l.binaries.count) binaries, \(l.pins.count) pins")
        }
    case "pin":
        guard rest.count == 2 else { throw Failure("garden pin <name> <hash>") }
        try withConnection(instance) { c in try pin(c, name: rest[0], hash: rest[1]) }
        say("garden: \(rest[0]) pins \(rest[1])")
    case "retire":
        guard rest.count == 1 else { throw Failure("garden retire <data-label>") }
        let label = Array(rest[0].utf8)
        guard !label.isEmpty, label.count < BOOT_PATH_MAX, !label.contains(0) else { throw Failure("invalid data label") }
        try withConnection(instance) { c in
            try sendRecord(c, AGENT_RETIRE, label)
            guard let r = try recvDone(c, for: AGENT_RETIRE, timeoutMs: 20000) else { throw unanswered(c, "the retirement", 20) }
            if r == -38 { throw Failure("retirement pending (-38), unlock the vault and retry") }
            guard r == 0 else { throw Failure("data retirement refused (\(r))") }
        }
        say("garden: retired \(rest[0])")
    case "unpin":
        guard rest.count == 1 else { throw Failure("garden unpin <name>") }
        try withConnection(instance) { c in try unpin(c, name: rest[0]) }
        say("garden: \(rest[0]) unpinned")
    case "collect":
        try withConnection(instance) { c in
            let r = try collect(c)
            say("garden: \(r.deleted) binaries deleted in \(r.us) us")
        }
    case "build":
        // garden build <app> [<where>]: the one-app build (mcp.swift), at a
        // ref or a session of the instance's graph when where is given.
        guard rest.count == 1 || rest.count == 2 else { throw Failure("garden build <app> [<where>]") }
        let r: BuildResult
        if rest.count == 2 || (try? parseHash(rest[0])) != nil {
            let c = try connect(instance)
            defer { close(c.fd) }
            r = try buildAt(c, app: rest[0], at: rest.count == 2 ? rest[1] : "main")
        } else if standalone {
            let c = try connect(instance)
            defer { close(c.fd) }
            r = try buildByItself(c, app: rest[0])
        } else {
            r = try build(app: rest[0])
        }
        for line in r.lines { say(line) }
        say("garden: " + r.line)
    case "run":
        let client = rest.count > 1 && rest.last == "client"
        let words = rest.dropLast(client ? 1 : 0)
        guard words.count == 1 || words.count == 2 else { throw Failure("garden run <program> [<where>] [client]") }
        let c = try connect(instance, probe: false)
        defer { close(c.fd) }
        if words.count == 1, let hash = try? parseHash(words[0]) {
            try fetchSource(c, hashHex(hash[...]), peer: nil, onDemand: true)
        }
        let r = try runAt(c, program: words[0], at: words.count == 2 ? words[1] : "main", client: client, watch: watchSeconds > 0)
        say("garden: linked " + r.hash)
        for line in r.lines { say("garden: " + line) }
        try followStart(c, cell: r.cell, incarnation: r.incarnation, client: client, name: r.label)
    case "stop": try stopCommand(instance)
    case "pause": try pauseCommand(instance, resume: false)
    case "resume": try pauseCommand(instance, resume: true)
    case "stage": try stageCommand(instance)
    case "src": srcCommand(instance)
    case "blob":
        // garden blob put <file>, - for standard input: the bytes kept as a public
        // blob, their Blob ID printed; garden blob read <id>: its bytes on standard output.
        guard rest.count == 2, ["put", "read", "export-range"].contains(rest[0]) else { throw Failure("garden blob put <file> | garden blob read <id> | garden blob export-range <id>") }
        if rest[0] == "put" {
            try withConnection(instance) { c in say(try blobPutFile(c, rest[1]).id) }
        } else if rest[0] == "export-range" {
            try withConnection(instance) { c in
                var out = [UInt8](), err = [UInt8]()
                let status = try sourceRequest(c, SourceRequest(kind: SOURCE_EXPORT_RANGE, at: rest[1]),
                                               out: { out += $0 }, err: { err += $0 })
                try blobStatus(c, "export-range", status, err)
                FileHandle.standardOutput.write(Data(out))
            }
        } else {
            try withConnection(instance) { c in try blobRead(c, rest[1]) { FileHandle.standardOutput.write(Data($0)) } }
        }
    case "thread": try threadCommand(instance, author: author)
    case "project": try projectCommand(instance)
    case "roots":
        guard rest.count <= 1 else { throw Failure("garden roots [home|<source-hash>]") }
        try withConnection(instance) { c in
            let (list, installation, proposal) = try bootState(c)
            if !installation.isEmpty { say("installation " + hashHex(installation[...])) }
            for r in list { for line in r.lines { say(line) } }
            if !installation.isEmpty, let current = list.first(where: { $0.slot == 0 && $0.sourceRoot && $0.booted }),
               let trial = list.first(where: { $0.slot == 2 }) {
                var review = SHA256()
                review.update(data: Data(installation))
                let command: String
                if let selection = rest.first {
                    let selected: [UInt8]
                    if selection == "home" {
                        guard let proposal else { throw Failure("Home has no pending request") }
                        say("Home requests sys.garden.main at commit " + proposal)
                        let entry = try entryHashes(c, "sys.garden.main", at: proposal)
                        // Source reports a binary leaf's content digest in both fields.
                        guard entry.source != entry.code else {
                            throw Failure("sys.garden.main is a binary leaf. Review a G system entry.")
                        }
                        selected = entry.source
                    } else {
                        selected = try parseHash(selection)
                    }
                    review.update(data: Data(selected))
                    command = "stage " + hashHex(selected[...])
                } else {
                    guard trial.isRoot, trial.sourceRoot, trial.binding != current.binding else { return }
                    review.update(data: Data(current.binding))
                    review.update(data: Data(trial.binding))
                    command = "choose " + hashHex(trial.binding)
                }
                review.update(data: Data(current.header))
                review.update(data: Data(trial.header))
                say("garden: " + command + " if=" + hashHex(Array(review.finalize())[...]))
            } else if !rest.isEmpty {
                throw Failure("live staging requires a confirmed current system")
            }
            if !list.contains(where: { $0.booted }) { say("garden: \(name) has no slot holding the running build") }
        }
    case "choose":
        guard rest.count == 2, rest[1].hasPrefix("if=") else { throw Failure("garden choose <trial-binding> if=<review-hash>") }
        let build = try parseHash(rest[0]), review = try parseHash(String(rest[1].dropFirst(3)))
        try withConnection(instance) { c in
            let result: Int64?
            do {
                try sendRecord(c, AGENT_CHOOSE, build + review)
                result = try recvDone(c, for: AGENT_CHOOSE, timeoutMs: 30000)
            } catch let failure as Failure {
                throw Failure("\(failure.message). Inspect garden roots before taking further action")
            }
            guard let result else { throw Failure("choice unconfirmed. Inspect garden roots before taking further action") }
            switch result {
            case 0: say("garden: committed \(hashHex(build[...])) for next boot")
            case -42: throw Failure("installation, running build, selection or trial changed since review. Inspect garden roots again")
            case INIT_E_NOBINARY: throw Failure("prepared executable missing or corrupt")
            case INIT_E_UNTAGGED: throw Failure("this build was not prepared on this installation. Stage it again")
            case SYS_E_FULL: throw Failure("insufficient resources to verify or commit the choice")
            default: throw Failure("next boot choice refused (\(result))")
            }
        }
    case "try": try tryCommand(instance)
    case "activate": try activateCommand(instance)
    case "good":
        try withConnection(instance) { c in try good(c) }
        say("garden: current is good")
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
        // glyphs: each glyph run's glyph IDs and baseline origins too, for a check of shaping.
        if !rest.isEmpty && rest != ["glyphs"] { fail("garden tree [-n <name>] [glyphs]") }
        try withConnection(instance) { c in for line in try tree(c).lines(glyphs: !rest.isEmpty) { say(line) } }
    case "shot", "pixels":
        // Save the scene or a crop as an SDR PNG or linear P3 TIFF.
        // garden pixels prints a small SDR rectangle as a character per pixel.
        let numbers = rest.compactMap { Int($0) }
        if numbers.count != rest.count || !(numbers.count == 4 || (numbers.isEmpty && command == "shot")) {
            fail(command == "shot" ? "garden shot [x y w h] [-f <file.png|file.tiff>]" : "garden pixels x y w h")
        }
        let rect = numbers.isEmpty ? nil : (x: numbers[0], y: numbers[1], w: numbers[2], h: numbers[3])
        if command == "pixels", let no = textShotRefusal(numbers[2], numbers[3], picture: "garden shot") { fail(no) }
        try withConnection(instance) { c in
            let s = try shot(c, rect)
            if command == "pixels" {
                for line in try textShot(s, picture: "garden shot") { say(line) }
            } else {
                let path = file ?? shotPath(name, s)
                try writeShot(path, s)
                say(s.line)
                say("garden: \(path)")
            }
        }
    case "instances":
        guard rest.count <= 1 else { throw Failure("garden instances [<host>]") }
        for line in try rest.first.map(remoteInstances) ?? instances(held: [:]).map(\.line) { say(line) }
    case "host": try hostCommand(rest)
    case "test":
        try withConnection(instance) { c in for line in try test(c) { say("garden: " + line) } }
    case "halt":
        try haltAndSay(instance, rest)
    case "console": showConsole(instance, lines)
    case "link": try linkCommand()
    case "agent":
        guard rest.isEmpty || rest == ["incognito=1"] else { throw Failure("garden agent [-n <name>] [incognito=1]") }
        agentCommand(instance, throwaway: !rest.isEmpty)
    case "mcp":
        // turn= is the agent service's (turn.swift), also for a graph's thread.
        let mode = rest.first
        var words: [String: String] = [:]
        for w in rest.dropFirst() {
            let at = w.firstIndex(of: "=") ?? w.endIndex
            words[String(w[..<at])] = String(w[at...].dropFirst())
        }
        let thread = words["thread"].flatMap { UInt32($0) }.map(Int.init)
        guard mode == nil || mode == "graph" && Set(words.keys).isSubset(of: ["turn"])
            || mode == "project" && thread != nil && Set(words.keys).isSubset(of: ["thread", "turn"]) else {
            throw Failure("garden mcp | garden mcp graph [-n <name>] | garden mcp project thread=<n> [-n <name>]")
        }
        if named && mode == nil { throw Failure("garden mcp serves every instance, each call naming its own: -n is for garden mcp graph and garden mcp project") }
        let turn = try words["turn"].map { path -> Turn in
            guard let t = Turn.open(path) else { throw Failure("\(path): no such turn. It is over") }
            return t
        }
        serveMCP(graph: mode != nil, thread: thread, turn: turn, instance: mode == nil ? nil : instance)
    default: fail(usage)
    }
} catch let e as Failure {
    fail(e.message)
}
