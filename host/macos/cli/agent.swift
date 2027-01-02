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
// get it. Every two seconds it asks for the threads and gives those with a
// waiting message to the harness, oldest first: one turn at a time in a
// thread, and turnsMax at once in all, of which one may be about Garden's
// own source, since those share the screen. A turn is claude -p, Opus at
// high effort (agentModel), with no tool of its own (--tools "") and one
// garden mcp, run in the service's directory so that it reads no project's
// instructions, in a Claude Code session of the thread's own that later
// turns resume. In a project's conversation the service checks the tools
// that the harness says it gave the agent, and ends one that has more.
//
// A project's conversation is answered by Codex where the person chose it
// (codex.swift). The service then tells Home whether each of the two can
// answer, and never gives one's conversation to the other. Each has its own
// session in a conversation. A turn whose conversation was given to the other
// is stopped.
//
// It reads the harness's events as they come (--output-format stream-json
// --verbose): each tool the agent uses becomes the thread's activity, in a
// few plain words (activityWords), and the activity is cleared when the
// harness ends. The agent's words to the thread are its garden_thread_say;
// when it said none, the harness's result is said for it, or a note that
// it could not answer. What the person wrote during a turn, and its agent
// did not read, gets the next one.
//
// A turn has a file (turn.swift), which its garden mcp asks before every
// tool. The person's Stop, the end of the branch's grant or of a limit
// (runLimits) writes there that the turn is over, and then the harness is
// ended. The next turn of the thread starts once no request of the last is
// on its way. A turn that ended badly after it changed something is never
// given again: a note says so and the person goes on. One that had changed
// nothing is given again when the service or Garden ended under it, or when
// it resumed a session, which may be one that cannot be resumed. A first turn
// that fails by itself gets a note.
//
// Its files are under the instance's directory, the repository's _build or
// the profile: <name>.agent.log, its lines, which vzrun opens for it, and
// <name>.agent/, each thread's harness configuration, session id, turn and
// the harness's output of its last run. An instance on a clone of its store
// that the run throws away, vzrun's incognito=1, which vzrun passes on, has
// those in <name>.agent.<pid>/ instead, deleted at the service's end: the
// next such run under the name is of another store, whose threads must find
// neither these sessions nor these counts of messages tried.
//
// For tests, GARDEN_AGENT_HARNESS names a program run in place of claude,
// with claude's arguments: a stand-in that prints a stream's events and
// says its answer with garden thread say; one that does not exist is no
// harness found; GARDEN_AGENT_CODEX does the same for codex, and with only
// the first there is no Codex; GARDEN_AGENT_LIMITS sets a run's limits
// shorter. garden boot passes all on to vzrun, and vzrun to the service.
import Foundation

let agentName = "Claude", codexName = "Codex"
let getClaude = "https://claude.com/claude-code"

// The model and reasoning effort the harness is asked for, Opus at high
// effort, in place of the model the person's Claude Code settings name.
// Claude Code's CLAUDE_CODE_EFFORT_LEVEL still overrides the effort, and a
// maxEffortLevel in its settings still caps it.
let agentModel = "opus"
let agentEffort = "high"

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

func findHarness(_ shellPath: String?, _ program: String = "claude", _ variable: String = harnessVariable) -> Harness {
    if let named = ProcessInfo.processInfo.environment[variable] {
        if FileManager.default.isExecutableFile(atPath: named) { return Harness(path: named, why: "") }
        return Harness(path: nil, why: "\(variable) names \(named), which is no program")
    }
    if ProcessInfo.processInfo.environment[harnessVariable] != nil { return Harness(path: nil, why: "\(variable) names none") }
    for dir in (shellPath ?? "").split(separator: ":") {
        let p = String(dir) + "/" + program
        if FileManager.default.isExecutableFile(atPath: p) { return Harness(path: p, why: "") }
    }
    let home = NSHomeDirectory()
    for p in [home + "/.local/bin/", home + "/.claude/local/", "/opt/homebrew/bin/", "/usr/local/bin/"].map({ $0 + program })
    where FileManager.default.isExecutableFile(atPath: p) {
        return Harness(path: p, why: "")
    }
    return Harness(path: nil, why: "no \(program) on the login shell's PATH nor where its installers put it")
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
    case "thread_files": return "listing " + (s("path").isEmpty ? "the branch's files" : s("path"))
    case "thread_file": return "reading " + s("path")
    case "thread_edit": return "editing " + s("path")
    case "thread_save": return "saving " + s("path")
    case "thread_tests": return "reading the test results"
    case "thread_test": return "testing " + s("program")
    case "thread_layout": return "laying out " + s("path")
    case "thread_test_stop": return "stopping a test"
    case "thread_review": return "asking for a review"
    case "src":
        let op = s("operation")
        // The words garden src takes: a where first, then the name, for most.
        let name = args.count >= 2 ? args[1] : args.first ?? ""
        switch op {
        case "show", "list", "find", "hash": return "reading " + (name.isEmpty ? "the source" : name)
        case "put", "replace-all": return "putting " + (args.count >= 2 ? args[1] : "definitions")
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
    let n = t.number, name = agentName
    return """
        A person is writing to you in Garden Home, in thread \(n) (\(t.name)). The person watches Home while you work.

        Read the thread with garden_thread_read (thread \(n)). Its last messages from the person are waiting for you: do what they ask, with the garden tools, and answer in the thread with garden_thread_say (thread \(n), author "\(name)"). Your answer on the output is not shown to the person; only what you say in the thread is.

        - Home shows the person what you are doing as you go, from the tools you use: you need not say it. Keep what you say in the thread short and plain: a few sentences. Name the definitions and cells you touched.
        - A change to source is made in this thread's session, "\(t.session)", on its ref, "\(t.ref)", never on main. The thread was started from \(base): the ref was branched from \(base) and the session opened on it before you started (garden_src sessions lists it). Should the session be gone, open it again (open \(t.ref) \(t.session)), but only on a ref that exists: an open on a ref that does not exist gives an empty tree, so branch the ref from \(base) first (merge \(t.ref) \(base)). Home shows the session as it is written, so the person sees the work grow: put one definition at a time, or a few that belong together, in the order that reads well, a type before what uses it, each next to what it works with, and check the session as you go (check \(t.session)). Commit to the ref when the work stands (commit \(t.session) <message>); the session stays open. The person merges the thread when they like it.
        - Before you say you are done, build what you made, run it and look at it: garden_run (program, where "\(t.session)", client true for an app that draws) starts it and gives its cell; garden_tree says where its tile and its nodes are, since the desktop tiles its clients and garden_input goes to the whole display, at the display's coordinates; use the app with garden_input, read the tree again, take garden_screenshot to see how it looks and garden_console for its lines. Then stop what you started with garden_stop, unless the person asked to keep it running. The person can run it too, with Run on its page in Home.
        - An action on a running cell or on data takes effect at once. Unless the person asked for exactly that action, ask first in the thread and stop.
        - A message that begins "About <name>:" names what the person had selected in Home when they wrote it, a definition or a namespace by its full name, or a cell: that is what "this" in the message means.
        - When you understand what the thread is about, give it a short name and a one-sentence summary with garden_thread_set.
        - If you cannot do what is asked, say so in the thread and say why.
        """
}

// The prompt for thread n when it is the conversation of a project's
// branch, whose files are in no source graph.
func projectPrompt(_ t: ThreadInfo, name: String) -> String {
    let n = t.number
    return """
        A person is writing to you in Garden Home, in the conversation of a branch of their project, thread \(n) (\(t.name)). The person watches Home while you work.

        Read the thread with garden_thread_read (thread \(n)). Its last messages from the person are waiting for you: do what they ask, and answer in the thread with garden_thread_say (thread \(n), author "\(name)"). Your answer on the output is not shown to the person; only what you say in the thread is.

        - The branch is a version of the project's files with saves of its own. The person lets agents edit this one branch and can stop that at any time. Four tools reach its files, all with thread \(n): garden_thread_files lists a folder, garden_thread_file reads a file and its revision, or some lines of a long one, garden_thread_edit replaces one piece of a file, garden_thread_save saves a whole file with the revision you read, or a new one without. Change a file with garden_thread_edit where you can: it leaves the rest as it is. Nothing else reaches them. garden_src is another tree, Garden's own source.
        - A constant such as const NAME str = blob "<id>" names an asset by its bytes. Before you change an asset, note the blob that a read of it gives, and afterwards replace it in each constant that has it by the blob that the save or edit gave you. Otherwise the program keeps the old bytes. A constant that names a path, as blob "./x.wgsl", needs no change.
        - A save shows on the person's page at once, and they may be editing the same file. If a save is refused as a conflict, read the file again, make your change in what it says now, and save that. An edit that is refused as a conflict can be made again as it is. Never put an older text back.
        - Change only what was asked for and keep the rest of each file as it is. A file that ends in .g is written in G, Garden's language. garden_src shows Garden's own source as an example. It only reads here.
        - Editing does not let you run anything. If the person also lets agents run tests here, garden_thread_tests gives the branch's revision, the runs that are left and earlier results, and garden_thread_test builds that revision and runs one program from it that needs no window, file or network. A result is of the revision it names and of no later save. A result that was lost is neither a pass nor a failure: say so, and ask before you use another run for it. If a result names files that you changed under unformatted, ask garden_thread_layout for each, save what it gives and test again. When a revision is ready, garden_thread_review asks the person to review exactly it, with the run that shows your change.
        - Say only what a result shows. If you may not run tests, say what you changed and that you have not run it. The person can press Run on the branch's page to try it, and only the person puts it into Main, with Review....
        - Home shows the person what you are doing as you go, from the tools you use. Keep what you say in the thread short and plain: a few sentences. Name the files you saved.
        - If the thread says that the person stopped you, or a note says that a turn was stopped or interrupted, look at the files and the test results first. What you began then may be done. Do again nothing that is already there.
        - If a tool says that the person does not let agents edit, or that the branch is closed, stop, and say in the thread what you did and did not do.
        - If you cannot do what is asked, say so in the thread and say why.
        """
}

// The harness running for a thread: its process, its events' pipe and what
// was read of them. The run's end is the process's end, not its output's:
// a harness that closes its output and stays runs on, and one whose child
// keeps the pipe open has ended all the same.
final class Run {
    let thread: UInt32
    let project: Bool
    let turn: Turn
    let process: Process
    let events: FileHandle // non-blocking
    let provider: UInt32
    var name: String { provider == PROVIDER_CODEX ? codexName : agentName }
    var eventsOpen = true // the harness has not closed its output
    var pending: [UInt8] = []
    var result = "" // the stream's result event's text: the agent's output
    var activity = ""
    var newId: String? // a new session's id, kept once the run ended well: Claude Code is given it, Codex says it
    let resumed: Bool
    var seen: UInt32 // the thread's messages that were looked at for the person's Stop
    let started: UInt64
    var lastEvent: UInt64 // the last bytes of the harness's output, or its start
    var stopped: String? = nil // why the service ended it
    var stoppedAt: UInt64 = 0
    var killAt: UInt64? = nil // once it was asked to end: when it is killed if it has not
    init(thread: UInt32, project: Bool, turn: Turn, process: Process, events: FileHandle, provider: UInt32, newId: String?, resumed: Bool, seen: UInt32) {
        self.provider = provider
        self.resumed = resumed
        self.thread = thread
        self.project = project
        self.turn = turn
        self.process = process
        self.events = events
        self.newId = newId
        self.seen = seen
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

// The turns that run at once. Each is a harness of its own on this Mac, and
// Home builds and tests one program at a time for all of them.
let turnsMax = 2

// What a note adds about a turn that did not end by itself.
let turnKept = " What it saved is kept, and something else that it had begun may be done too. Write here to have it look and go on."

final class AgentService {
    let instance: Instance
    let state: String // <home>/<name>.agent, or .agent.<pid> for a store the run throws away
    var c: Connection
    let harness: Harness
    let codex: Codex? // none for no codex on this Mac
    var codexWhy: String // why it cannot answer, empty when it can
    var question: Codex.Question? = nil // whether it can, asked for a turn of its
    var asked: UInt64 = 0 // when that was
    let shellPath: String?
    var runs: [UInt32: Run] = [:] // by thread, so a conversation has one turn at a time
    var firstSeen: [UInt32: UInt64] = [:] // when a thread was first seen waiting, for oldest first
    var noHomeSaid = false
    var nameRefusedSaid = false // the home refused the agent's name, which was said on the log
    var activityRefusedSaid = false // the same for a thread's activity
    var unsaid: [UInt32: UInt32] = [:] // a thread's messages when the home took nothing said for a run: not given again while so

    init(instance: Instance, connection: Connection, harness: Harness, codex: Codex?, shellPath: String?, state: String) {
        self.codex = codex
        codexWhy = codex == nil ? "Codex is not installed on this Mac" : ""
        self.instance = instance
        self.c = connection
        self.harness = harness
        self.shellPath = shellPath
        self.state = state
        ask()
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

    // Whether its files are known. A thread that could not be read may have a
    // turn there that is not settled, so nothing starts for it.
    func named(_ n: UInt32) -> Bool {
        _ = file(n)
        return files[n] != nil
    }

    // Each provider has a session of its own in a conversation.
    func sessionFile(_ n: UInt32, _ provider: UInt32) -> String { file(n) + (provider == PROVIDER_CODEX ? ".codex" : ".session") }

    func tried(_ n: UInt32) -> UInt32? {
        (try? String(contentsOfFile: file(n) + ".tried", encoding: .utf8)).flatMap { UInt32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func setTried(_ n: UInt32, _ messages: UInt32) {
        try? "\(messages)\n".write(toFile: file(n) + ".tried", atomically: true, encoding: .utf8)
    }

    func cannot(_ provider: UInt32) -> Bool { provider == PROVIDER_CODEX ? !codexWhy.isEmpty : harness.path == nil }

    // A note said that the provider cannot answer the message that waits. It
    // gets the message once it can, and so does another one that the person chooses.
    func unable(_ t: ThreadInfo) -> Bool { (try? String(contentsOfFile: file(t.number) + ".unable", encoding: .utf8)) == "\(t.messages) \(t.provider)\n" }

    func setUnable(_ t: ThreadInfo) { // the note is one more message
        try? "\(t.messages + 1) \(t.provider)\n".write(toFile: file(t.number) + ".unable", atomically: true, encoding: .utf8)
    }

    func ask() {
        question = codex.map { Codex.Question($0) }
        asked = DispatchTime.now().uptimeNanoseconds
    }

    // The person wrote while the last turn ran, and its agent answered without
    // having read that. Home takes any answer for one to all before it, so
    // this is kept here until a turn has read it.
    func unread(_ n: UInt32) -> Bool { FileManager.default.fileExists(atPath: file(n) + ".unread") }

    func setUnread(_ n: UInt32, _ is_: Bool) {
        if is_ { FileManager.default.createFile(atPath: file(n) + ".unread", contents: nil) } else { unlink(file(n) + ".unread") }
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
            do {
                try threadProvider(c, PROVIDER_CLAUDE, why: harness.path != nil ? nil : "Claude Code is not installed on this Mac")
                try threadProvider(c, PROVIDER_CODEX, why: codexWhy.isEmpty ? nil : codexWhy)
            } catch let e as Failure where !e.lost { } // a home that shows no choice
            try stops(list)
            try leftovers(list)
            let now = DispatchTime.now().uptimeNanoseconds
            var waiting: [ThreadInfo] = []
            for t in list where t.state == 2 && runs[t.number] == nil && left[t.number] == nil && (t.waiting > 0 || !(t.ref.isEmpty && t.origin.isEmpty) && unread(t.number))
                && named(t.number) && tried(t.number) != t.messages && !(unable(t) && cannot(t.provider)) {
                if firstSeen[t.number] == nil { firstSeen[t.number] = now }
                waiting.append(t)
            }
            for k in firstSeen.keys where !waiting.contains(where: { $0.number == k }) { firstSeen[k] = nil }
            waiting.sort { (firstSeen[$0.number]!, $0.number) < (firstSeen[$1.number]!, $1.number) }
            // An answer is for a turn that starts now. Codex can be updated before a later one.
            if runs.count == turnsMax || !waiting.contains(where: { $0.provider == PROVIDER_CODEX }) {
                if let a = question?.answer {
                    codexWhy = a.why
                    question = nil
                } else if !codexWhy.isEmpty && question == nil && now > asked + 30_000_000_000 && list.contains(where: { $0.provider == PROVIDER_CODEX }) {
                    ask() // Home says that it cannot answer, which the person may have put right
                }
            }
            var held = 0 // places kept for a turn whose question has no answer yet
            for t in waiting {
                if t.provider == PROVIDER_CODEX {
                    if runs.count == turnsMax { break }
                    // Asked anew for every turn: the person may have signed in, or Codex was updated.
                    if question == nil { ask() }
                    guard let now = codex == nil ? (model: nil, why: codexWhy) : question!.answer else { // at a later pass
                        held = 1
                        continue
                    }
                    question = nil
                    if now.why != codexWhy { try? threadProvider(c, PROVIDER_CODEX, why: now.why.isEmpty ? nil : now.why) }
                    codexWhy = now.why
                    guard let model = now.model else {
                        if unable(t) { continue }
                        _ = try threadSay(c, thread: t.number, text: "Codex cannot answer: \(now.why). Nothing was sent to it, and no other agent was asked. "
                            + (codex == nil ? "Install it, then quit Garden and open it again" : "It gets this message once it can")
                            + ", or press Use Claude Code.", author: "Garden", note: true)
                        setUnable(t)
                        agentSay("thread \(t.number): a message waits for Codex, which cannot answer: \(now.why)")
                        continue
                    }
                    try start(t, model)
                    continue
                }
                if harness.path == nil {
                    _ = try threadSay(c, thread: t.number, text: "No agent answers here: Claude Code is not installed on this Mac (\(harness.why)). "
                        + "Install it from \(getClaude), then quit Garden and open it again.", author: "Garden", note: true)
                    setUnable(t)
                    agentSay("thread \(t.number): a message waits and no harness was found; a note says so")
                    continue
                }
                if runs.count + held >= turnsMax { break }
                // Two agents of Garden's own source would share the screen, the
                // pointer and the keys.
                if !t.ref.isEmpty && runs.values.contains(where: { !$0.project }) { continue }
                try start(t)
            }
        } catch let e as Failure where !e.lost {
            if !noHomeSaid { agentSay(e.message) }
            noHomeSaid = true
        }
    }

    // What the person did to a running turn's conversation: a Stop there, or
    // the branch closed to agents. A project that only does not answer, as
    // while Home starts again, ends no turn.
    func stops(_ list: [ThreadInfo]) throws {
        for r in runs.values where r.stopped == nil {
            guard let t = list.first(where: { $0.number == r.thread }) else { continue }
            if r.project && t.provider != r.provider {
                stop(r, "the person asked another agent to answer here")
            } else if r.project && t.origin.isEmpty {
                let why = try threadFilesResult(c, t.number, FILES_LIST, path: "").result
                if why == -301 { stop(r, "the person stopped agents on this branch") }
                if why == -302 { stop(r, "the branch was closed") }
            } else if t.messages > r.seen {
                let added = try threadRead(c, thread: t.number, first: r.seen, max: UInt32.max).messages
                r.seen += UInt32(added.count)
                if added.contains(where: { $0.who == WHO_STOP }) { stop(r, "the person stopped it") }
            }
        }
    }

    // First nothing more is taken from the turn, then its harness ends (watch).
    func stop(_ r: Run, _ why: String) {
        agentSay("thread \(r.thread): the turn is stopped: \(why)")
        r.stopped = why
        r.stoppedAt = DispatchTime.now().uptimeNanoseconds
        r.turn.end()
    }

    // Turns with no harness of this service: it or Garden ended meanwhile, or
    // the conversation could not be read when they ended. Each is settled in
    // its conversation before that is given to a harness again.
    var left: [UInt32: Turn] = [:]

    func leftovers(_ list: [ThreadInfo]) throws {
        left = [:]
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: state)) ?? []).filter { $0.hasSuffix(".turn") }
        if names.isEmpty { return }
        for t in list where runs[t.number] == nil && names.contains(where: { $0.hasPrefix("thread-\(t.number)-") }) {
            let own = (file(t.number) as NSString).lastPathComponent + "-"
            guard let name = names.first(where: { $0.hasPrefix(own) }), let turn = Turn.open(state + "/" + name) else { continue } // another store's, or nothing to read yet
            left[t.number] = turn
        }
        for (n, turn) in left {
            turn.end()
            // Without the person's leave its conversation cannot be read, and it waits.
            guard let t = list.first(where: { $0.number == n }), !(t.ref.isEmpty && t.origin.isEmpty), unsaid[n] != t.messages else { continue }
            if turn.drained { _ = try settle(turn, nil) } // list is older than what this says: the next pass may start one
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

    // model is Codex's, for a turn of its.
    func start(_ t: ThreadInfo, _ model: String? = nil) throws {
        let n = t.number
        let base = try prepare(t)
        let provider = model == nil ? PROVIDER_CLAUDE : PROVIDER_CODEX
        let held = (try? String(contentsOfFile: sessionFile(n, provider), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newId = held == nil && model == nil ? UUID().uuidString.lowercased() : nil
        let project = t.ref.isEmpty
        let turn = try Turn.make(file(n), thread: n, messages: t.messages, author: model == nil ? agentName : codexName, provider: provider)
        var server: [String: Any] = ["command": bundle + "/Contents/MacOS/garden",
                                     "args": ["mcp"] + (project ? ["project", "thread=\(n)"] : ["graph"]) + ["turn=" + turn.path, "-n", instance.name]]
        if let p = profile { server["env"] = ["GARDEN_PROFILE": p] }
        try JSONSerialization.data(withJSONObject: ["mcpServers": ["garden": server]], options: [.withoutEscapingSlashes, .sortedKeys])
            .write(to: URL(fileURLWithPath: file(n) + ".mcp.json"))
        let p = Process()
        let program = model == nil ? harness.path! : codex!.path
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = model.map { codex!.arguments(model: $0, server: server, resume: held, prompt: projectPrompt(t, name: codexName)) }
            ?? ["-p", project ? projectPrompt(t, name: agentName) : agentPrompt(t, base: base), "--model", agentModel, "--effort", agentEffort,
                       "--mcp-config", file(n) + ".mcp.json", "--strict-mcp-config",
                       "--tools", "", "--allowedTools", (project ? projectTools : allowedTools).map { "mcp__garden__garden_" + $0 }.joined(separator: ","),
                       "--disallowedTools", refusedTools.map { "mcp__garden__garden_" + $0 }.joined(separator: ","),
                       "--output-format", "stream-json", "--verbose"] + (held.map { ["--resume", $0] } ?? ["--session-id", newId!])
        p.currentDirectoryURL = URL(fileURLWithPath: state)
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        FileManager.default.createFile(atPath: file(n) + ".err", contents: nil)
        p.standardError = FileHandle(forWritingAtPath: file(n) + ".err")
        FileManager.default.createFile(atPath: file(n) + ".out", contents: nil)
        do { try p.run() } catch {
            agentSay("thread \(n): cannot run \(program): \(error)")
            setTried(n, t.messages)
            turn.settle()
            return
        }
        agentSay("thread \(n) (\(t.name)): a message waits; \(program) runs as pid \(p.processIdentifier)")
        let fd = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) // read after its end, as much as is there
        let r = Run(thread: n, project: project, turn: turn, process: p, events: pipe.fileHandleForReading, provider: provider, newId: newId, resumed: held != nil, seen: t.messages)
        runs[n] = r
        try setActivity(r, "reading the thread")
    }

    // The thread's activity said; a home that refuses it is one that shows
    // none, which is said on the log once, and a lost connection thrown,
    // which the loop connects anew for.
    func setActivity(_ r: Run, _ text: String) throws {
        let line = activityLine(text)
        if line == r.activity { return }
        r.activity = line
        do { try threadActivity(c, thread: r.thread, text: line.isEmpty ? nil : line) } catch let e as Failure where !e.lost {
            if !activityRefusedSaid { agentSay("thread \(r.thread): the home shows no activity: \(e.message)") }
            activityRefusedSaid = true
        }
    }

    // The harness's bytes: whole lines are events.
    func events(_ r: Run, _ bytes: [UInt8]) throws {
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
            try event(r, e)
        }
    }

    // One of codex exec --json. Its exec calls garden's tools, which are items
    // of their own.
    func codexEvent(_ r: Run, _ e: [String: Any]) throws {
        switch e["type"] as? String {
        case "thread.started": if !r.resumed { r.newId = e["thread_id"] as? String }
        case "turn.failed", "error":
            r.result = (e["error"] as? [String: Any])?["message"] as? String ?? e["message"] as? String ?? r.result
        case "item.started", "item.completed":
            let item = e["item"] as? [String: Any] ?? [:]
            let kind = item["type"] as? String ?? "?", tool = item["tool"] as? String ?? ""
            let known = codexItems.contains(kind) && (kind != "mcp_tool_call" || item["server"] as? String == "garden" || codexTools.contains(tool))
                && (kind != "tool_call" || codexTools.contains(tool))
            if !known && r.stopped == nil { stop(r, "Codex used something that no conversation about a project has: \(kind) \(tool)") }
            if kind == "agent_message", let text = item["text"] as? String { r.result = text }
            if kind == "mcp_tool_call" && e["type"] as? String == "item.started" {
                let words = activityWords(tool.hasPrefix("garden_") ? String(tool.dropFirst(7)) : tool, item["arguments"] as? [String: Any] ?? [:])
                agentSay("thread \(r.thread): \(words)")
                if r.stopped == nil { try setActivity(r, words) }
            }
        default: break
        }
    }

    func event(_ r: Run, _ e: [String: Any]) throws {
        if r.provider == PROVIDER_CODEX { return try codexEvent(r, e) }
        switch e["type"] as? String {
        case "system" where r.project && e["subtype"] as? String == "init":
            // What the harness says it gives the agent. A harness that took a
            // setting for more than was asked for serves no project.
            let more = (e["tools"] as? [String] ?? []).filter { !projectTools.map { "mcp__garden__garden_" + $0 }.contains($0) }
            if !more.isEmpty && r.stopped == nil { stop(r, "Claude Code gave it tools that no conversation about a project has: " + more.prefix(4).joined(separator: ", ")) }
        case "assistant":
            let content = ((e["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            for item in content where item["type"] as? String == "tool_use" {
                let words = activityWords(item["name"] as? String ?? "", item["input"] as? [String: Any] ?? [:])
                agentSay("thread \(r.thread): \(words)")
                if r.stopped == nil { try setActivity(r, words) }
            }
        case "result":
            r.result = e["result"] as? String ?? ""
        default: break
        }
    }

    // What the harness wrote, as much as there is: false at the end of its
    // output, which is not its end.
    func readEvents(_ r: Run) throws {
        if !r.eventsOpen { return }
        var chunk = [UInt8](repeating: 0, count: 65536)
        for _ in 0..<64 { // Bound: 4 MiB a turn of the loop; the rest the next
            let got = read(r.events.fileDescriptor, &chunk, chunk.count)
            if got > 0 {
                r.lastEvent = DispatchTime.now().uptimeNanoseconds
                try events(r, Array(chunk[0..<got]))
                continue
            }
            if got == 0 || errno != EAGAIN { r.eventsOpen = false }
            return
        }
    }

    // The run looked at, on every turn of the loop: its process's end is
    // the run's, its output read to where it is. One past a limit is
    // stopped. A stopped one is asked to end once no request of it is on
    // its way, or after 15 seconds, and killed five seconds later.
    func watch(_ r: Run) throws {
        if !r.process.isRunning {
            try readEvents(r)
            r.turn.end()
            if r.turn.drained { try ended(r) }
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        if r.stopped == nil {
            if now - r.lastEvent > runLimits.idle {
                stop(r, "nothing came from it for \(duration(runLimits.idle))")
            } else if now - r.started > runLimits.total {
                stop(r, "it ran for \(duration(runLimits.total))")
            }
        } else if let at = r.killAt {
            if now > at {
                agentSay("thread \(r.thread): the harness did not end at SIGTERM: SIGKILL")
                kill(r.process.processIdentifier, SIGKILL)
                r.killAt = UInt64.max
            }
        } else if r.turn.drained || now - r.stoppedAt > 15_000_000_000 {
            r.process.terminate()
            r.killAt = now + 5_000_000_000
        }
    }

    // The harness ended, and no request of its turn is on its way.
    func ended(_ r: Run) throws {
        let status = r.process.terminationStatus
        r.events.closeFile() // a child of the harness that holds the pipe holds it alone
        runs[r.thread] = nil
        firstSeen[r.thread] = nil
        try r.turn.add("ended \(status)")
        if status == 0, let id = r.newId { try? id.write(toFile: sessionFile(r.thread, r.provider), atomically: true, encoding: .utf8) }
        if status != 0 { agentSay("thread \(r.thread): the harness ended with status \(status) (\(file(r.thread)).err)") }
        _ = try settle(r.turn, r)
    }

    // What became of a turn, said in its conversation when its agent did not
    // say it. Then the turn's file goes. False when that has to wait: the
    // person does not let agents in, or the home took nothing.
    //
    // A turn that changed something and did not end well is not given again.
    // What it did last is not known, and only the person can say go on. One
    // that changed nothing can be.
    //
    // What goes in marks the thread's count as tried, which keeps it from
    // being given again until the person writes again. A message that the
    // person wrote while the turn ran, and that the agent did not read, is
    // such a message.
    func settle(_ turn: Turn, _ r: Run?) throws -> Bool {
        guard let n = turn.field("thread").flatMap({ UInt32($0) }), let first = turn.field("messages").flatMap({ UInt32($0) }) else {
            turn.settle()
            return true
        }
        do { try threadActivity(c, thread: n, text: nil) } catch let e as Failure where !e.lost { }
        let added: [ThreadMessage]
        do { added = try threadRead(c, thread: n, first: first, max: UInt32.max).messages } catch let e as Failure where !e.lost {
            agentSay("thread \(n): the turn is over; the conversation cannot be read now: \(e.message)")
            return false
        }
        let status = turn.field("ended")
        // The person's Stop settles what they wrote before it, and a turn that
        // they stopped answers nothing that they wrote after it.
        let halt = added.last { $0.who == WHO_STOP }?.sequence
        var wrote = added.contains { $0.who == WHO_PERSON && $0.sequence >= halt ?? turn.read }
        if wrote { setUnread(n, true) }
        var next = Int64(first) + Int64(added.count)
        func say(_ text: String, author: String, note: Bool) throws -> Bool {
            guard let at = try sayFor(n, text, author: author, note: note) else { return false }
            if at != next { // the person wrote after the conversation was read above
                wrote = true
                setUnread(n, true)
            }
            next = at + 1
            return true
        }
        var again = false // this turn's own messages get another
        let answered = added.contains { $0.who == WHO_AGENT }
        let text = r?.result.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var note: String? = nil
        if halt != nil || status == "0" && answered && r?.stopped == nil {
            agentSay("thread \(n): done" + (wrote ? "; the person wrote again while it ran, and it is given again" : ""))
        } else if let why = r?.stopped {
            note = "The agent was stopped: \(why)." + (turn.acted ? turnKept : "")
        } else if turn.acted && (r == nil || status != "0") {
            note = "The agent was interrupted before it was done." + (text.isEmpty ? "" : " It said: " + utf8Prefix(text, 400)) + turnKept
        } else if r == nil {
            again = true
            agentSay("thread \(n): an interrupted turn had changed nothing: the thread is given again if it waits")
        } else if r!.resumed && status != "0" {
            // The session may be one the harness can no longer resume.
            again = true
            try? FileManager.default.removeItem(atPath: sessionFile(n, r!.provider))
            agentSay("thread \(n): the run that resumed its session failed and had changed nothing: a new session is given the thread")
        } else if try status == "0" && !text.isEmpty && say(utf8Prefix(text, THREAD_TEXT_MAX), author: r!.name, note: false) {
            agentSay("thread \(n): done; the agent had said nothing in the thread, so the harness's result was said for it")
        } else {
            note = "The agent could not answer" + (text.isEmpty ? " (status \(status ?? "?"))." : ". It said: " + utf8Prefix(text, 400))
        }
        if let note {
            if try !say(note, author: "Garden", note: true) {
                unsaid[n] = UInt32(next)
                return false
            }
            if !wrote { setTried(n, UInt32(next)) }
            agentSay("thread \(n): a note says: \(note)")
        }
        if !wrote && !again { setUnread(n, false) }
        turn.settle()
        return true
    }

    // A message said in the thread for the agent, and its number there. None
    // when the home refused it, which is said on the log; a lost connection thrown.
    func sayFor(_ thread: UInt32, _ text: String, author: String, note: Bool) throws -> Int64? {
        do { return try threadSay(c, thread: thread, text: text, author: author, note: note) } catch let e as Failure where !e.lost {
            agentSay("thread \(thread): what was said for the agent was refused: \(e.message)")
            return nil
        }
    }
}

// Reconnect while the VM is alive. Bound the first attempt by the boot deadline.
func attach(_ instance: Instance, again: Bool) -> Connection? {
    let start = DispatchTime.now().uptimeNanoseconds
    while agentEnding == 0 { // Bound: vzrun's life, or the boot deadline
        // vzrun writes its pid file before it starts the service.
        guard let pid = readPid(instance), alive(pid) else { return nil }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if !again && elapsed > bootReadySeconds * 1_000_000_000 {
            agentSay("\(instance.name) did not answer in \(bootReadySeconds) s")
            exit(1)
        }
        if let fd = try? connectSocket(instance) {
            let c = Connection(instance: instance, fd: fd)
            if let pong = try? ping(c, timeoutMs: 1000), pong > 0 { return c }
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
    // Only one service may answer a thread or update its harness state.
    // Keep the lock for this process's life, including gateway reconnects.
    let lock = open(home + "/" + instance.name + ".agent.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        agentSay("cannot take the agent lock for \(instance.name): \(String(cString: strerror(errno)))")
        exit(1)
    }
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
    let found = findHarness(path, "codex", codexVariable)
    let codex = found.path.map { Codex(path: $0, state: state) }
    agentSay(codex.map { "Codex is \($0.path)" } ?? "no Codex: \(found.why)")
    // A harness that outlived an earlier service does nothing more from here on.
    for name in (try? FileManager.default.contentsOfDirectory(atPath: state)) ?? [] where name.hasSuffix(".turn") {
        Turn.open(state + "/" + name)?.end()
    }
    // The instance's gateway, once it answers: the guest boots meanwhile.
    guard let first = attach(instance, again: false) else {
        if agentEnding != 0 { exit(0) }
        agentSay("\(instance.name) is not running")
        exit(1)
    }
    var c = first
    agentSay("serving \(instance.name)")
    let service = AgentService(instance: instance, connection: c, harness: harness, codex: codex, shellPath: path, state: state)
    var lastPass: UInt64 = 0
    while agentEnding == 0 { // Bound: the instance's life
        do {
            for r in service.runs.values { try service.watch(r) }
            let now = DispatchTime.now().uptimeNanoseconds
            if now - lastPass >= 2_000_000_000 {
                try service.pass()
                lastPass = DispatchTime.now().uptimeNanoseconds
                continue
            }
            var fds = [pollfd(fd: c.fd, events: Int16(POLLIN), revents: 0)]
            let reading = service.runs.values.filter { $0.eventsOpen }
            for r in reading { fds.append(pollfd(fd: r.events.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            // While a harness runs the loop turns at least twice a second, to
            // see its process end and its limits.
            var left = Int32((lastPass + 2_000_000_000 - now) / 1_000_000 + 1)
            if !service.runs.isEmpty { left = min(left, 500) }
            if poll(&fds, nfds_t(fds.count), left) < 0 { continue }
            if fds[0].revents != 0 {
                throw Failure("the connection to \(instance.name) closed or sent an unexpected record", lost: true)
            }
            for (i, r) in reading.enumerated() where fds[i + 1].revents != 0 { try service.readEvents(r) }
        } catch let e as Failure where e.lost {
            // A request with no answer in its time, or the connection's end:
            // a pass that failed. The service connects anew while vzrun runs.
            agentSay(e.message + ": connecting anew")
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
    for r in service.runs.values {
        r.turn.end()
        r.process.terminate()
        agentSay("the harness for thread \(r.thread) was ended")
    }
    agentSay("\(instance.name) ended: the service ends")
    exit(0)
}
