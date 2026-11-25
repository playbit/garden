// host/macos/cli/agent.swift: garden agent, Garden.app's agent service
// (docs/home.md 3, docs/vzrun.md 9). vzrun starts it beside an instance
// whose line has service=1, which garden boot and the app by itself put
// there, and it lives as long as the instance: vzrun's SIGTERM at its exit
// ends it, or the end of vzrun's process. A request of its own that got
// no answer in its time, as behind slow turns of other clients', or a
// connection that ends, is a pass that failed: it says so on its log and
// connects anew, a second between tries (attach). It does two things.
//
// It answers Home's threads with a harness, Claude Code's claude, found by
// the person's login shell's PATH, since an app started from the Finder has
// none of it, and in the places its installers use. It tells Home who
// answers (THREAD_SET of the agent), again at every pass, since Home keeps
// it nowhere, or, with no harness, that no one does, which Home shows as
// no agent connected; and once a waiting message it cannot answer, a note
// in the thread that says that Claude Code is not installed and where to
// get it. Every
// two seconds it asks for the threads; the thread whose waiting message it
// saw first is given to the harness, one thread at a time, oldest first:
// claude -p with garden mcp graph
// attached and the allowed and refused tools below, in a Claude Code
// session of the thread's own that later messages resume, run in the
// service's directory so that it reads no project's instructions. It reads
// the harness's events as they come (--output-format stream-json
// --verbose): each tool the agent uses becomes the thread's activity, in a
// few plain words (activityWords), so that the person sees it work, and
// the activity is cleared when the harness ends. The agent's words to the
// thread are its garden_thread_say; when it said none while the harness
// ran and the thread still waits, the harness's result is said for it, or
// a note that it could not answer, and the thread is not given again until
// the person writes again; when it said one and the person wrote after it,
// the thread waits for the new message and is given again. A run that
// resumed the thread's session and failed forgets the session, and the
// thread is given once more to a new one before a note says it could not
// answer. The end of a run is the harness's process's end, and a harness
// that says nothing for ten minutes, or runs for an hour, is ended, with
// a note in the thread (runLimits).
//
// And it runs programs for Home (docs/home.md 7): it tells vzrun it is the
// runner (RUNNER), so that a RUN_ASKED, which the gateway sends unasked when
// Home's Run is pressed, comes to it; it builds the program at the where
// named, pushes and starts it as the compositor's client under
// <program>@<where>, as garden run does (mcp.swift, runAt), and says what
// became of it in a RAN: the cell, or the build's or the start's lines.
//
// Its files are under the instance's directory, the repository's _build or
// the profile: <name>.agent.log, its lines, which vzrun opens for it, and
// <name>.agent/, the harness's configuration, each thread's session id and
// the harness's output of its last run. An instance on a clone of its store
// that the run throws away, vzrun's incognito=1, which vzrun passes on, has
// those in <name>.agent.<pid>/ instead, deleted at the service's end: the
// next such run under the name is of another store, whose threads must find
// neither these sessions nor these counts of messages tried.
//
// For tests, GARDEN_AGENT_HARNESS names a program run in place of claude,
// with claude's arguments: a stand-in that prints a stream's events and
// says its answer with garden thread say; one that does not exist is no
// harness found; GARDEN_AGENT_LIMITS sets a run's limits shorter.
// garden boot passes both on to vzrun, and vzrun to the service.
import AppKit
import Foundation

let agentName = "Claude"
let getClaude = "https://claude.com/claude-code"

// garden mcp graph's tools the agent has, and those refused by name: what
// ends or replaces the instance, what deletes binaries, what reads a file
// of the Mac's, and the agent's name and activity, which are the service's
// to say. The harness's own tools are off (--tools ""), so it has no file
// and no shell of the Mac's, and garden mcp graph itself refuses every
// tool and argument that names a file or a directory of the Mac:
// garden_src's import and export, garden_input's file, garden_screenshot's
// save, push, load, stage and boot (mcp.swift, graphRefusal).
let allowedTools = ["threads", "thread_read", "thread_say", "thread_set", "src", "apps", "cells", "caps", "spaces", "tree",
                    "console", "binaries", "roots", "instances", "start", "stop", "pause", "resume", "screenshot", "pixels", "input",
                    "build", "run"]
let refusedTools = ["boot", "halt", "stage", "try", "activate", "good", "pin", "unpin", "collect", "push", "load",
                    "thread_agent", "thread_activity"]

var agentEnding: sig_atomic_t = 0

func agentSay(_ line: String) {
    let stamp = DateFormatter()
    stamp.dateFormat = "HH:mm:ss"
    say("\(stamp.string(from: Date())) garden agent: " + line)
}

// ---- The harness ----

// Where the harness is, and the PATH it and the builds run with, the login
// shell's; nil for no harness.
struct Harness {
    let path: String?
    let why: String // when there is none
}

func findHarness(_ shellPath: String?) -> Harness {
    if let named = ProcessInfo.processInfo.environment[harnessVariable] {
        if FileManager.default.isExecutableFile(atPath: named) { return Harness(path: named, why: "") }
        return Harness(path: nil, why: "\(harnessVariable) names \(named), which is no program")
    }
    for dir in (shellPath ?? "").split(separator: ":") {
        let p = String(dir) + "/claude"
        if FileManager.default.isExecutableFile(atPath: p) { return Harness(path: p, why: "") }
    }
    let home = NSHomeDirectory()
    for p in [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    where FileManager.default.isExecutableFile(atPath: p) {
        return Harness(path: p, why: "")
    }
    return Harness(path: nil, why: "no claude on the login shell's PATH nor where its installers put it")
}

// The person's login shell's PATH, as a terminal has it: the shell from the
// user's record, run as a login shell, then as an interactive one too when
// that has no claude, since some set PATH only for those. Ten seconds each,
// for the marker's whole line, which ends the read: a helper the shell's
// startup left in the background may hold the pipe open long after the
// shell exited, and its end is not waited for.
func loginPath() -> String? {
    var shell = "/bin/zsh"
    if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell { shell = String(cString: s) }
    var found: String? = nil
    for flags in [["-l"], ["-l", "-i"]] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = flags + ["-c", "printf '\\n__garden_path=%s\\n' \"$PATH\""]
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return found }
        let line = markerLine(pipe.fileHandleForReading.fileDescriptor, "__garden_path=", seconds: 10)
        pipe.fileHandleForReading.closeFile()
        if p.isRunning { p.terminate() }
        guard let line else { continue }
        found = line
        if found!.split(separator: ":").contains(where: { FileManager.default.isExecutableFile(atPath: String($0) + "/claude") }) {
            return found
        }
    }
    return found
}

// What follows marker on the first whole line of fd's bytes that starts
// with it, once that line's end came; nil when the bytes ended first or it
// did not come in the seconds.
func markerLine(_ fd: Int32, _ marker: String, seconds: UInt64) -> String? {
    let deadline = DispatchTime.now().uptimeNanoseconds + seconds * 1_000_000_000
    var out: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true { // Bound: the deadline
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline { return nil }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, Int32((deadline - now) / 1_000_000) + 1)
        if ready < 0 && errno != EINTR { return nil }
        if ready <= 0 { continue }
        let got = read(fd, &chunk, chunk.count)
        if got < 0 && errno == EINTR { continue }
        if got <= 0 { return nil }
        out += chunk[0..<got]
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast() // the last is not whole yet
        if let line = lines.first(where: { $0.hasPrefix(marker) }) { return String(line.dropFirst(marker.count)) }
    }
}

// What a tool the agent used is, in a few words for the thread's activity.
func activityWords(_ tool: String, _ input: [String: Any]) -> String {
    let name = tool.hasPrefix("mcp__garden__garden_") ? String(tool.dropFirst("mcp__garden__garden_".count)) : tool
    func s(_ key: String) -> String { (input[key] as? String) ?? "" }
    let args = (input["args"] as? [String]) ?? []
    switch name {
    case "threads": return "reading the threads"
    case "thread_read": return "reading the thread"
    case "thread_say": return (input["note"] as? Bool ?? false) ? "adding a note" : "answering"
    case "thread_set": return "naming the thread"
    case "src":
        let op = s("operation")
        // The words garden src takes: a where first, then the name, for most.
        let name = args.count >= 2 ? args[1] : args.first ?? ""
        switch op {
        case "show", "list", "find", "hash": return "reading " + (name.isEmpty ? "the source" : name)
        case "put", "replace": return "putting " + (args.count >= 2 ? args[1] : "definitions")
        case "delete": return "deleting " + name
        case "move": return "renaming " + name
        case "place": return "placing " + name
        case "check": return "checking " + (args.first ?? "the source")
        case "commit": return "committing " + (args.first ?? "")
        case "merge": return "merging into " + (args.first ?? "")
        case "open": return "opening " + (args.count >= 2 ? args[1] : "a session")
        case "diff": return "comparing " + args.prefix(2).joined(separator: " and ")
        case "log": return "reading the log"
        case "apps": return "listing the apps"
        default: return op + " on the source"
        }
    case "apps": return "listing the apps"
    case "build": return "building " + s("app") + (s("where").isEmpty ? "" : " at " + s("where"))
    case "run": return "running " + s("program") + (s("where").isEmpty ? "" : " at " + s("where"))
    case "screenshot": return "looking at the screen"
    case "pixels": return "looking at pixels"
    case "tree": return "reading the screen"
    case "input": return "using the app"
    case "cells": return "looking at the cells"
    case "caps": return "looking at a cell's capabilities"
    case "console": return "reading the console"
    case "stop": return "stopping cell \((input["cell"] as? Int).map(String.init) ?? "")"
    case "start": return "starting " + s("label")
    case "spaces", "binaries", "roots", "instances": return "looking at the instance"
    default: return name
    }
}

// The longest start of s, whole characters, of at most max bytes of UTF-8:
// a cut at a byte in the middle of a character is no text at all.
func utf8Prefix(_ s: String, _ max: Int) -> String {
    var end = s.startIndex
    var bytes = 0
    for ch in s { // Bound: the characters of s
        bytes += ch.utf8.count
        if bytes > max { break }
        end = s.index(after: end)
    }
    return String(s[..<end])
}

// One line, at most a thread's activity: control characters out, cut.
func activityLine(_ s: String) -> String {
    var out = String(s.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : Character($0) })
    while out.utf8.count > THREAD_ACTIVITY_MAX { out.removeLast() }
    return out
}

// The prompt the harness is given for thread n, whose ref is branched from
// base (AgentService.prepare).
func agentPrompt(_ t: ThreadInfo, base: String) -> String {
    let n = t.number
    return """
        A person is writing to you in Garden Home, in thread \(n) (\(t.name)). The person watches Home while you work.

        Read the thread with garden_thread_read (thread \(n)). Its last messages from the person are waiting for you: do what they ask, with the garden tools, and answer in the thread with garden_thread_say (thread \(n), author "\(agentName)"). Your answer on the output is not shown to the person; only what you say in the thread is.

        - Home shows the person what you are doing as you go, from the tools you use: you need not say it. Keep what you say in the thread short and plain: a few sentences. Name the definitions and cells you touched.
        - A change to source is made in this thread's session, "\(t.session)", on its ref, "\(t.ref)", never on main. The thread was started from \(base): the ref was branched from \(base) and the session opened on it before you started (garden_src sessions lists it). Should the session be gone, open it again (open \(t.ref) \(t.session)), but only on a ref that exists: an open on a ref that does not exist gives an empty tree, so branch the ref from \(base) first (merge \(t.ref) \(base)). Home shows the session as it is written, so the person sees the work grow: put one definition at a time, or a few that belong together, in the order that reads well, a type before what uses it, each next to what it works with, and check the session as you go (check \(t.session)). Commit to the ref when the work stands (commit \(t.session) <message>); the session stays open. The person merges the thread when they like it.
        - Before you say you are done, build what you made, run it and look at it: garden_run (program, where "\(t.session)", client true for an app that draws) starts it and gives its cell; garden_tree says where its tile and its nodes are, since the desktop tiles its clients and garden_input goes to the whole display, at the display's coordinates; use the app with garden_input, read the tree again, take garden_screenshot to see how it looks and garden_console for its lines. Then stop what you started with garden_stop, unless the person asked to keep it running. The person can run it too, with Run on its page in Home.
        - An action on a running cell or on data takes effect at once. Unless the person asked for exactly that action, ask first in the thread and stop.
        - A message that begins "About <name>:" names what the person had selected in Home when they wrote it, a definition or a namespace by its full name, or a cell: that is what "this" in the message means.
        - When you understand what the thread is about, give it a short name and a one-sentence summary with garden_thread_set.
        - If you cannot do what is asked, say so in the thread and say why.
        """
}

// The harness running for a thread: its process, its events' pipe and what
// was read of them. The run's end is the process's end, not its output's:
// a harness that closes its output and stays runs on, and one whose child
// keeps the pipe open has ended all the same.
final class Run {
    let thread: UInt32
    let process: Process
    let events: FileHandle // non-blocking
    var eventsOpen = true // the harness has not closed its output
    var pending: [UInt8] = []
    var result = "" // the stream's result event's text: the agent's output
    var activity = ""
    let newId: String? // the session id given, kept once the run ended well
    let startMessages: UInt32 // the thread's messages when it began: those after are the run's
    let started: UInt64
    var lastEvent: UInt64 // the last bytes of the harness's output, or its start
    var stopped: String? = nil // why the service ended it, past a limit
    var killAt: UInt64 = 0 // when it is killed, if the end the service asked for has not come
    init(thread: UInt32, process: Process, events: FileHandle, newId: String?, startMessages: UInt32) {
        self.thread = thread
        self.process = process
        self.events = events
        self.newId = newId
        self.startMessages = startMessages
        started = DispatchTime.now().uptimeNanoseconds
        lastEvent = started
    }
}

// What a run may take: ten minutes with no event from the harness, an hour
// in all. GARDEN_AGENT_LIMITS, "<idle>,<total>" in seconds, sets them
// shorter, for tests alone; garden boot passes it on to vzrun as it does
// the harness's variable.
let limitsVariable = "GARDEN_AGENT_LIMITS"
let runLimits: (idle: UInt64, total: UInt64) = {
    let s: UInt64 = 1_000_000_000
    guard let v = ProcessInfo.processInfo.environment[limitsVariable] else { return (600 * s, 3600 * s) }
    let w = v.split(separator: ",").compactMap { UInt64($0) }
    guard w.count == 2, w[0] > 0, w[1] > 0 else {
        agentSay("\(limitsVariable)=\(v) is not <idle>,<total> in seconds: the limits are ten minutes and an hour")
        return (600 * s, 3600 * s)
    }
    return (min(w[0], 600) * s, min(w[1], 3600) * s) // shorter only, and no product past a UInt64
}()

func duration(_ ns: UInt64) -> String {
    let s = ns / 1_000_000_000
    return s >= 3600 && s % 3600 == 0 ? "\(s / 3600) h" : s >= 60 && s % 60 == 0 ? "\(s / 60) min" : "\(s) s"
}

// ---- The service ----

final class AgentService {
    let instance: Instance
    let state: String // <home>/<name>.agent, or .agent.<pid> for a store the run throws away
    var c: Connection
    let harness: Harness
    let shellPath: String?
    var run: Run? = nil
    var firstSeen: [UInt32: UInt64] = [:] // when a thread was first seen waiting, for oldest first
    var noHomeSaid = false
    var nameRefusedSaid = false // the home refused the agent's name, which was said on the log
    var activityRefusedSaid = false // the same for a thread's activity
    var unsaid: [UInt32: UInt32] = [:] // a thread's messages when the home took nothing said for a run: not given again while so

    init(instance: Instance, connection: Connection, harness: Harness, shellPath: String?, state: String) {
        self.instance = instance
        self.c = connection
        self.harness = harness
        self.shellPath = shellPath
        self.state = state
    }

    // A thread's files are named by its number and its first message: a
    // thread 2 of another store under this instance's name, one made anew
    // where the last was deleted, is another thread, and must find neither
    // this one's harness session nor its count of messages tried. The first
    // message does not change, so the name is kept for the service's life.
    var files: [UInt32: String] = [:]

    func file(_ n: UInt32) -> String {
        if let f = files[n] { return f }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a
        guard let r = try? threadRead(c, thread: n, first: 0, max: 1) else { return "\(state)/thread-\(n)-unread" }
        for b in (r.messages.first?.text ?? "").utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        let f = "\(state)/thread-\(n)-" + String(h, radix: 16)
        files[n] = f
        return f
    }

    func tried(_ n: UInt32) -> UInt32? {
        (try? String(contentsOfFile: file(n) + ".tried", encoding: .utf8)).flatMap { UInt32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func setTried(_ n: UInt32, _ messages: UInt32) {
        try? "\(messages)\n".write(toFile: file(n) + ".tried", atomically: true, encoding: .utf8)
    }

    // A pass: the threads asked for, the agent said, then a waiting thread
    // given to the harness when none runs. A refusal of the threads is said
    // once; a home that refuses the agent's name is one that shows none,
    // which is said once too, and the threads are served all the same.
    func pass() throws {
        do {
            let list = try threads(c)
            noHomeSaid = false
            // With no harness no agent is named: Home then says that none is
            // connected, and a waiting thread gets the note below, which says why.
            do { try threadAgent(c, name: harness.path != nil ? agentName : "") } catch let e as Failure where !e.lost {
                if !nameRefusedSaid { agentSay("the home shows no agent's name: \(e.message)") }
                nameRefusedSaid = true
            }
            if run != nil { return }
            let now = DispatchTime.now().uptimeNanoseconds
            var waiting: [ThreadInfo] = []
            for t in list where t.state == 2 && t.waiting > 0 && tried(t.number) != t.messages && unsaid[t.number] != t.messages {
                if firstSeen[t.number] == nil { firstSeen[t.number] = now }
                waiting.append(t)
            }
            for k in firstSeen.keys where !waiting.contains(where: { $0.number == k }) { firstSeen[k] = nil }
            guard let t = waiting.min(by: { (firstSeen[$0.number]!, $0.number) < (firstSeen[$1.number]!, $1.number) }) else { return }
            if harness.path == nil {
                _ = try threadSay(c, thread: t.number, text: "No agent answers here: Claude Code is not installed on this Mac (\(harness.why)). "
                    + "Install it from \(getClaude), then quit Garden and open it again.", author: "Garden", note: true)
                setTried(t.number, t.messages + 1)
                agentSay("thread \(t.number): a message waits and no harness was found; a note says so")
                return
            }
            try start(t)
        } catch let e as Failure where !e.lost {
            if !noHomeSaid { agentSay(e.message) }
            noHomeSaid = true
        }
    }

    // The thread's ref and session made before the harness runs: the ref
    // branched from the thread's origin, the branch the person started it
    // from in Home, when the graph has none of its name, and the session
    // opened on it unless one of its name is open. An open on a ref that
    // does not exist is not refused: it opens an empty tree, as a graph's
    // first commit needs (lang/graph.c), and an agent that opened before it
    // branched then writes into that. A diff of a ref with itself is how
    // the ref is asked for: 0 when it is there. An origin the graph has no
    // ref of, as stable before the first Promote, has the ref branched
    // from main, which the log says. A graph that refuses a step, or an
    // instance with no source cell, is said on the log and left to the
    // agent, whose prompt has the steps. The result is the ref the
    // thread's ref is branched from, which the prompt names.
    func prepare(_ t: ThreadInfo) throws -> String {
        func op(_ q: SourceRequest) throws -> (status: Int64, out: String) {
            var out: [UInt8] = []
            let status = try sourceRequest(c, q, out: { out += $0 }, err: { _ in })
            return (status, String(decoding: out, as: UTF8.self))
        }
        var base = t.origin.isEmpty ? "main" : t.origin
        if t.ref.isEmpty || t.session.isEmpty { return base }
        do {
            if try base != "main" && op(SourceRequest(kind: SOURCE_DIFF, at: base, other: base)).status != 0 {
                agentSay("thread \(t.number): it was started from \(base), which the source graph has no ref of: its ref is branched from main")
                base = "main"
            }
            if try op(SourceRequest(kind: SOURCE_DIFF, at: t.ref, other: t.ref)).status != 0 {
                let status = try op(SourceRequest(kind: SOURCE_MERGE, at: t.ref, other: base)).status
                if status != 0 {
                    agentSay("thread \(t.number): \(t.ref) was not branched from \(base): the source graph said status \(status)")
                    return base
                }
            }
            let open = try op(SourceRequest(kind: SOURCE_SESSIONS))
            if open.status != 0 || open.out.split(separator: "\n").contains(where: { $0.split(separator: " ").first.map(String.init) == t.session }) {
                return base
            }
            let status = try op(SourceRequest(kind: SOURCE_OPEN, session: t.session, at: t.ref)).status
            if status != 0 { agentSay("thread \(t.number): \(t.session) was not opened on \(t.ref): the source graph said status \(status)") }
        } catch let e as Failure where !e.lost {
            agentSay("thread \(t.number): its ref and session were not made ready: \(e.message)")
        }
        return base
    }

    func start(_ t: ThreadInfo) throws {
        let n = t.number
        let base = try prepare(t)
        var sessionFlag: [String]
        var newId: String? = nil
        if let id = try? String(contentsOfFile: file(n) + ".session", encoding: .utf8) {
            sessionFlag = ["--resume", id.trimmingCharacters(in: .whitespacesAndNewlines)]
        } else {
            newId = UUID().uuidString.lowercased()
            sessionFlag = ["--session-id", newId!]
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: harness.path!)
        p.arguments = ["-p", agentPrompt(t, base: base), "--mcp-config", state + "/mcp.json", "--strict-mcp-config",
                       "--tools", "", "--allowedTools", allowedTools.map { "mcp__garden__garden_" + $0 }.joined(separator: ","),
                       "--disallowedTools", refusedTools.map { "mcp__garden__garden_" + $0 }.joined(separator: ","),
                       "--output-format", "stream-json", "--verbose"] + sessionFlag
        p.currentDirectoryURL = URL(fileURLWithPath: state)
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        FileManager.default.createFile(atPath: file(n) + ".err", contents: nil)
        p.standardError = FileHandle(forWritingAtPath: file(n) + ".err")
        FileManager.default.createFile(atPath: file(n) + ".out", contents: nil)
        do { try p.run() } catch {
            agentSay("thread \(n): cannot run \(harness.path!): \(error)")
            setTried(n, t.messages)
            return
        }
        agentSay("thread \(n) (\(t.name)): a message waits; \(harness.path!) runs as pid \(p.processIdentifier)")
        let fd = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) // read after its end, as much as is there
        run = Run(thread: n, process: p, events: pipe.fileHandleForReading, newId: newId, startMessages: t.messages)
        try setActivity("reading the thread")
    }

    // The thread's activity said; a home that refuses it is one that shows
    // none, which is said on the log once, and a lost connection thrown,
    // which the loop connects anew for.
    func setActivity(_ text: String) throws {
        guard let r = run else { return }
        let line = activityLine(text)
        if line == r.activity { return }
        r.activity = line
        do { try threadActivity(c, thread: r.thread, text: line.isEmpty ? nil : line) } catch let e as Failure where !e.lost {
            if !activityRefusedSaid { agentSay("thread \(r.thread): the home shows no activity: \(e.message)") }
            activityRefusedSaid = true
        }
    }

    // The harness's bytes: whole lines are events.
    func events(_ bytes: [UInt8]) throws {
        guard let r = run else { return }
        if let h = FileHandle(forWritingAtPath: file(r.thread) + ".out") {
            h.seekToEndOfFile()
            h.write(Data(bytes))
            h.closeFile()
        }
        r.pending += bytes
        while let nl = r.pending.firstIndex(of: 10) {
            let line = Data(r.pending[0..<nl])
            r.pending.removeFirst(nl + 1)
            guard let any = try? JSONSerialization.jsonObject(with: line), let e = any as? [String: Any] else { continue }
            try event(e)
        }
    }

    func event(_ e: [String: Any]) throws {
        guard let r = run else { return }
        switch e["type"] as? String {
        case "assistant":
            let content = ((e["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            for item in content where item["type"] as? String == "tool_use" {
                let words = activityWords(item["name"] as? String ?? "", item["input"] as? [String: Any] ?? [:])
                agentSay("thread \(r.thread): \(words)")
                try setActivity(words)
            }
        case "result":
            r.result = e["result"] as? String ?? ""
        default: break
        }
    }

    // What the harness wrote, as much as there is: false at the end of its
    // output, which is not its end.
    func readEvents() throws {
        guard let r = run, r.eventsOpen else { return }
        var chunk = [UInt8](repeating: 0, count: 65536)
        for _ in 0..<64 { // Bound: 4 MiB a turn of the loop; the rest the next
            let got = read(r.events.fileDescriptor, &chunk, chunk.count)
            if got > 0 {
                r.lastEvent = DispatchTime.now().uptimeNanoseconds
                try events(Array(chunk[0..<got]))
                continue
            }
            if got == 0 || errno != EAGAIN { r.eventsOpen = false }
            return
        }
    }

    // The run looked at, on every turn of the loop: its process's end is
    // the run's, its output read to where it is; past a limit it is
    // ended, SIGTERM and five seconds later SIGKILL.
    func watch() throws {
        guard let r = run else { return }
        if !r.process.isRunning {
            try readEvents()
            try ended()
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        if r.stopped == nil {
            if now - r.lastEvent > runLimits.idle {
                r.stopped = "nothing came from it for \(duration(runLimits.idle))"
            } else if now - r.started > runLimits.total {
                r.stopped = "it ran for \(duration(runLimits.total))"
            }
            if let why = r.stopped {
                agentSay("thread \(r.thread): the harness is ended: \(why)")
                r.process.terminate()
                r.killAt = now + 5_000_000_000
            }
        } else if now > r.killAt && r.killAt != 0 {
            agentSay("thread \(r.thread): the harness did not end at SIGTERM: SIGKILL")
            kill(r.process.processIdentifier, SIGKILL)
            r.killAt = 0
        }
    }

    // The harness ended: the activity cleared, and what was added to the
    // thread while it ran read. When the agent said an answer there, the
    // run answered: nothing is said for it, and a thread that waits again,
    // the person having written after the answer, is not marked tried, so
    // that the next pass gives it to the harness again. When it said none,
    // the harness's result is said for it, cut to what a message holds at a
    // character's end, or, when there is none or the home refused it, a
    // note that it could not answer, or for a run the service ended, a note
    // that says why. What went in marks the thread's count as tried, which
    // keeps it from being given again until the person writes again; when
    // the home took nothing, as with its store full, nothing is marked, and
    // the thread is not given again while this service runs and the count
    // stays, since a harness's answer would meet the same refusal.
    func ended() throws {
        guard let r = run else { return }
        let status = r.process.terminationStatus
        r.events.closeFile() // a child of the harness that holds the pipe holds it alone
        try? setActivity("")
        run = nil
        if status == 0, let id = r.newId { try? id.write(toFile: file(r.thread) + ".session", atomically: true, encoding: .utf8) }
        if status != 0 { agentSay("thread \(r.thread): the harness ended with status \(status) (\(file(r.thread)).err)") }
        firstSeen[r.thread] = nil
        let list = try threads(c)
        guard let t = list.first(where: { $0.number == r.thread }) else { return }
        let added = try threadRead(c, thread: t.number, first: r.startMessages, max: UInt32.max).messages
        let answered = added.contains { $0.who == WHO_AGENT }
        // A run that resumed the thread's session and failed: the session
        // may be one the harness can no longer resume, so it is forgotten,
        // and the thread given once more, to a new one, before any note.
        if r.newId == nil && status != 0 && r.stopped == nil && !answered {
            try? FileManager.default.removeItem(atPath: file(r.thread) + ".session")
            agentSay("thread \(r.thread): the run that resumed its session failed: the session is forgotten, and a new one is given the thread")
            return
        }
        var said: String? = nil
        if let why = r.stopped {
            if try sayFor(t.number, "The agent was stopped: \(why).", author: "Garden", note: true) { said = "a note that it was stopped" }
        } else if answered {
            agentSay("thread \(r.thread): done" + (t.waiting > 0 ? "; the person wrote again while it ran, and it is given again" : ""))
            return
        } else if t.waiting > 0 {
            let text = r.result.trimmingCharacters(in: .whitespacesAndNewlines)
            if try status == 0 && !text.isEmpty && sayFor(t.number, utf8Prefix(text, THREAD_TEXT_MAX), author: agentName, note: false) {
                said = "the harness's result"
            } else if try sayFor(t.number, "The agent could not answer (status \(status)).", author: "Garden", note: true) {
                said = "a note that it could not answer"
            }
        } else {
            said = "nothing, since the thread does not wait"
        }
        let after = try threads(c).first(where: { $0.number == r.thread })
        guard let said else {
            unsaid[r.thread] = after?.messages ?? t.messages
            agentSay("thread \(r.thread): done; no answer of the agent's came, and the home took nothing said for it: "
                + "it is not given again while this service runs, until the person writes")
            return
        }
        setTried(r.thread, after?.messages ?? t.messages)
        agentSay("thread \(r.thread): done; no answer of the agent's came, and \(said) was said for it")
    }

    // A message said in the thread for the agent, false when the home
    // refused it, which is said on the log; a lost connection thrown.
    func sayFor(_ thread: UInt32, _ text: String, author: String, note: Bool) throws -> Bool {
        do { _ = try threadSay(c, thread: thread, text: text, author: author, note: note) } catch let e as Failure where !e.lost {
            agentSay("thread \(thread): what was said for the agent was refused: \(e.message)")
            return false
        }
        return true
    }

    // ---- Runs ----

    // A RUN_ASKED: struct agent_run, its id, the program and where. Built,
    // pushed and started as garden run does, and what became of it said in
    // a RAN (cell/agent.h). A connection lost on the way is thrown: vzrun
    // then says the run failed, the service gone.
    func runAsked(_ p: [UInt8]) throws {
        if p.count != 208 {
            agentSay("a RUN_ASKED of \(p.count) bytes, passed over")
            return
        }
        let id = u32(p[0..<4])
        let program = cstring(p[8..<136]), at = cstring(p[136..<208])
        agentSay("run \(id): \(program) at \(at)")
        var status: UInt32 = 0, cell: UInt32 = 0, text = ""
        do {
            switch u32(p[4..<8]) {
            case 0:
                let r = try runAt(c, program: program, at: at, client: true)
                cell = r.start.cell
                text = r.start.line
                agentSay("run \(id): cell \(cell)")
            case 1:
                let hash = try parseHash(program)
                guard at.isEmpty else { throw Failure("Share expects a source hash alone.") }
                var diagnostics: [UInt8] = []
                let result = try sourceRequest(c, SourceRequest(kind: SOURCE_PUBLISH, at: hashHex(hash[...])),
                                               out: { _ in }, err: { diagnostics += $0 })
                guard result == 0 else {
                    throw Failure(diagnostics.isEmpty ? "Could not publish this source hash." : String(decoding: diagnostics, as: UTF8.self))
                }
                let board = NSPasteboard.general
                board.clearContents()
                guard board.setString(hashBase58(hash), forType: .string) else {
                    throw Failure("Published, but the Mac clipboard could not be written.")
                }
                status = 3
            default:
                throw Failure("Unknown Home request.")
            }
        } catch let e as Failure {
            if e.lost { throw e }
            status = 1
            text = e.message
            agentSay("run \(id): " + (text.split(separator: "\n").first.map(String.init) ?? ""))
        } catch {
            status = 1
            text = "\(error)"
        }
        var t = Array(text.utf8)
        if t.count > RAN_TEXT_MAX { t = Array(t[0..<RAN_TEXT_MAX]) }
        do {
            _ = try request(c, AGENT_RAN, le32(id) + le32(status) + le32(cell) + le32(0) + t)
        } catch let e as Failure where !e.lost {
            agentSay("run \(id): the outcome did not reach Home: \(e.message)")
        }
    }
}

// A RAN's text at most: what one message to the home holds beside the
// record's header and struct agent_ran (cell/agent.h, AGENT_RAN_TEXT_MAX).
let RAN_TEXT_MAX = 4000 - 8 - 16

// A connection to the instance's gateway that vzrun took as the runner
// (RUNNER), once the gateway answers; nil once vzrun is gone or a signal
// came. The first, as the guest boots, is tried for 120 seconds; one made
// again, after a connection was lost, for as long as vzrun runs, a second
// apart. A runner already there is another service, and this one ends,
// but for the ten seconds after a loss, in which it is the connection this
// service had, which vzrun lets go of once it reads its end.
func attach(_ instance: Instance, again: Bool) -> Connection? {
    let start = DispatchTime.now().uptimeNanoseconds
    while agentEnding == 0 { // Bound: vzrun's life, or 120 s
        // vzrun writes its pid file before it starts the service.
        guard let pid = readPid(instance), alive(pid) else { return nil }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if !again && elapsed > 120_000_000_000 {
            agentSay("\(instance.name) did not answer in 120 s")
            exit(1)
        }
        if let fd = try? connectSocket(instance) {
            let c = Connection(instance: instance, fd: fd)
            if let pong = try? ping(c, timeoutMs: 1000), pong > 0 {
                do {
                    try sendRecord(c, AGENT_RUNNER, [])
                    let r = try recvDone(c, timeoutMs: 5000)
                    if r == 0 { return c }
                    if r == SYS_E_BUSY && (!again || elapsed > 10_000_000_000) {
                        agentSay("another agent service runs programs for \(instance.name): this one ends")
                        exit(1)
                    }
                    if r != SYS_E_BUSY { agentSay("vzrun did not take this connection as the runner: \(String(describing: r))") }
                } catch let e as Failure {
                    agentSay("the runner was not said: \(e.message)")
                } catch {}
            }
            close(fd)
        }
        usleep(again ? 1_000_000 : 250_000)
    }
    return nil
}

// The service's files of a store the run throws away, deleted at its end.
var agentThrowaway: String? = nil

// garden agent: the service, until the instance ends or a signal comes;
// throwaway for an instance whose store the run throws away (above).
func agentCommand(_ instance: Instance, throwaway: Bool) -> Never {
    var action = sigaction()
    action.__sigaction_u.__sa_handler = { _ in agentEnding = 1 }
    sigemptyset(&action.sa_mask)
    action.sa_flags = 0
    for sig in [SIGTERM, SIGHUP, SIGINT] { sigaction(sig, &action, nil) }
    if standalone { linkSkill() }
    let state = home + "/" + instance.name + ".agent" + (throwaway ? ".\(getpid())" : "")
    // A throwaway run's directory starts empty: one of this name is a run's
    // whose service ended without its exit handler, by a signal it does not
    // take or a trap, and whose process id this one has now.
    if throwaway { try? FileManager.default.removeItem(atPath: state) }
    do { try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true) } catch {
        agentSay("cannot make \(state): \(error)")
        exit(1)
    }
    if throwaway {
        agentThrowaway = state
        atexit { if let d = agentThrowaway { try? FileManager.default.removeItem(atPath: d) } }
    }
    // Resolve the harness with the person's login PATH.
    let path = loginPath()
    if let p = path { setenv("PATH", p, 1) }
    let harness = findHarness(path)
    agentSay(harness.path.map { "the harness is \($0)" } ?? "no harness: \(harness.why)")
    // garden mcp graph as the harness starts it: this garden, on the profile
    // this service has, when it has one, serving this instance alone.
    var server: [String: Any] = ["command": bundle + "/Contents/MacOS/garden", "args": ["mcp", "graph", "-n", instance.name]]
    if let p = profile { server["env"] = ["GARDEN_PROFILE": p] }
    if let json = try? JSONSerialization.data(withJSONObject: ["mcpServers": ["garden": server]], options: [.withoutEscapingSlashes, .sortedKeys]) {
        FileManager.default.createFile(atPath: state + "/mcp.json", contents: json)
    }
    // The instance's gateway, once it answers: the guest boots meanwhile.
    guard let first = attach(instance, again: false) else {
        if agentEnding != 0 { exit(0) }
        agentSay("\(instance.name) is not running")
        exit(1)
    }
    var c = first
    agentSay("serving \(instance.name)")
    let service = AgentService(instance: instance, connection: c, harness: harness, shellPath: path, state: state)
    exitedHandler = { _, x in agentSay(x.line) }
    var lastPass: UInt64 = 0
    while agentEnding == 0 { // Bound: the instance's life
        do {
            while !runsAsked.isEmpty { try service.runAsked(runsAsked.removeFirst()) }
            try service.watch()
            let now = DispatchTime.now().uptimeNanoseconds
            if now - lastPass >= 2_000_000_000 {
                try service.pass()
                lastPass = DispatchTime.now().uptimeNanoseconds
                continue
            }
            var fds = [pollfd(fd: c.fd, events: Int16(POLLIN), revents: 0)]
            if let r = service.run, r.eventsOpen { fds.append(pollfd(fd: r.events.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            // While a harness runs the loop turns at least twice a second, to
            // see its process end and its limits.
            var left = Int32((lastPass + 2_000_000_000 - now) / 1_000_000 + 1)
            if service.run != nil { left = min(left, 500) }
            if poll(&fds, nfds_t(fds.count), left) < 0 { continue }
            if fds[0].revents != 0 {
                var peek: UInt8 = 0
                if recv(c.fd, &peek, 1, MSG_PEEK) <= 0 { throw Failure("the connection to \(instance.name) closed", lost: true) }
                if let r = try recvRecord(c, timeoutMs: 2000), r.type == AGENT_EXITED {
                    exitedHandler(instance, try parseExited(r.payload))
                }
            }
            if fds.count == 2 && fds[1].revents != 0 { try service.readEvents() }
        } catch let e as Failure where e.lost {
            // A request with no answer in its time, or the connection's end:
            // a pass that failed. The service connects anew while vzrun runs.
            // A run asked for on the connection that ended is not run: vzrun
            // told the home it failed when its runner went (agentport.swift),
            // and the home may have asked again since.
            agentSay(e.message + ": connecting anew")
            if !runsAsked.isEmpty { agentSay("\(runsAsked.count) run asked for before the connection ended is dropped: the home was told it failed") }
            runsAsked.removeAll()
            close(c.fd)
            guard let again = attach(instance, again: true) else { break }
            c = again
            service.c = again
            lastPass = 0
            agentSay("serving \(instance.name) again")
        } catch let e as Failure {
            agentSay(e.message)
        } catch {
            agentSay("\(error)")
        }
    }
    if let r = service.run {
        r.process.terminate()
        agentSay("the harness for thread \(r.thread) was ended")
    }
    agentSay("\(instance.name) ended: the service ends")
    exit(0)
}
