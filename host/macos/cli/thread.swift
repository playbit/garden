// host/macos/cli/thread.swift: garden thread and the garden_thread tools,
// Home's threads from the Mac (docs/home.md 3): the conversations a person
// has in Garden Home with an agent, which Home keeps. The four requests of
// cell/agent.h go to the gateway, which sends each on to the root's home
// and relays the home's answer (apps/gateway.c, "The threads"); with no
// home on the line it refuses them with AGENT_E_NOHOME.
import Foundation

let AGENT_THREADS: UInt32 = 23, AGENT_THREAD_READ: UInt32 = 24, AGENT_THREAD_SAY: UInt32 = 25, AGENT_THREAD_SET: UInt32 = 26
let AGENT_THREAD: UInt32 = 119, AGENT_THREAD_MESSAGE: UInt32 = 120
let AGENT_E_NOHOME: UInt32 = 4
let THREAD_TEXT_MAX = 3944 // AGENT_THREAD_TEXT_MAX: what one message of the home's Channel holds beside a THREAD_MESSAGE's fields
let THREAD_AUTHOR_MAX = 31 // the author's field of 32 bytes, NUL-terminated
let THREAD_NAME: UInt32 = 1, THREAD_SUMMARY: UInt32 = 2, THREAD_AGENT: UInt32 = 3, THREAD_ACTIVITY: UInt32 = 4
let THREAD_AGENT_MAX = 31 // the agent's name, as Home holds it
let THREAD_ACTIVITY_MAX = 127 // a thread's activity, a line, as Home holds it
let WHO_AGENT: UInt32 = 2, WHO_NOTE: UInt32 = 3
let threadStates = ["?", "branch", "open", "landed", "discarded"] // AGENT_THREAD_*
let threadAuthors = ["?", "person", "agent", "note", "card"] // AGENT_WHO_*

struct ThreadInfo { // struct agent_thread
    let number: UInt32
    let state: UInt32
    let messages: UInt32
    let waiting: UInt32
    let name: String
    let summary: String
    let ref: String
    let session: String // where its work goes before a commit; empty for main and stable
    let origin: String // the ref it was started from, its ref's base; empty for main and stable
    var stateName: String { Int(state) < threadStates.count ? threadStates[Int(state)] : "state \(state)" }
    var line: String {
        "thread \(number): \(stateName), \(messages) messages, \(waiting) waiting, ref \(oneLine(ref))"
            + (session.isEmpty ? "" : ", session \(oneLine(session))")
            + (origin.isEmpty || origin == "main" ? "" : ", from \(oneLine(origin))") + ": \(oneLine(name))"
            + (summary.isEmpty ? "" : " -- " + oneLine(summary))
    }
    var json: [String: Any] {
        ["number": Int(number), "state": stateName, "messages": Int(messages), "waiting": Int(waiting), "name": name,
         "summary": summary, "ref": ref, "session": session, "origin": origin]
    }
}

struct ThreadMessage { // struct agent_thread_message and its text
    let thread: UInt32
    let sequence: UInt32
    let who: UInt32
    let author: String
    let text: String
    var whoName: String { Int(who) < threadAuthors.count ? threadAuthors[Int(who)] : "who \(who)" }
    var line: String { "\(sequence) \(whoName) \(oneLine(author)): \(oneLine(text))" }
    var json: [String: Any] { ["sequence": Int(sequence), "who": whoName, "author": author, "text": text] }
}

// A text of the home's as garden prints it, in a line of its own: a line
// is a thread or a message, whatever the text holds, so a newline in it is
// written "\n", a tab "\t" and any other control character "?". A program
// that wants the text as it is asks garden mcp, whose answers are JSON.
func oneLine(_ s: String) -> String {
    var out = ""
    for u in s.unicodeScalars {
        switch u {
        case "\n": out += "\\n"
        case "\t": out += "\\t"
        default: out.unicodeScalars.append(u.value < 32 || u.value == 127 || u.value == 0x2028 || u.value == 0x2029 ? "?" : u)
        }
    }
    return out
}

// A thread request: its records and DONE's result, a result below 0 being
// the home's refusal, said with what it most likely was. The home writes
// the answer, so the whole of it is waited for 10 s and no longer.
func threadRequest(_ c: Connection, _ type: UInt32, _ payload: [UInt8], thread: UInt32?) throws -> (records: [(type: UInt32, payload: [UInt8])], result: Int64) {
    let r = try request(c, type, payload, wholeMs: 10000)
    if r.result < 0 {
        let which = thread.map { "no thread \($0) in Home's table, " } ?? ""
        throw Failure("the home of \(c.instance.name) refused the request (\(r.result)): \(which)a field it does not take, or its store of threads is full")
    }
    return r
}

// A text of a thread, checked before it goes: 1 to THREAD_TEXT_MAX bytes,
// what the gateway takes.
func threadText(_ text: String, what: String = "the text", max: Int = THREAD_TEXT_MAX) throws -> [UInt8] {
    let b = Array(text.utf8)
    if b.isEmpty { throw Failure("\(what) is empty") }
    if b.count > max { throw Failure("\(what) is \(b.count) bytes: at most \(max) go in one record") }
    return b
}

func threads(_ c: Connection) throws -> [ThreadInfo] {
    let (records, _) = try threadRequest(c, AGENT_THREADS, [], thread: nil)
    return records.filter { $0.type == AGENT_THREAD && $0.payload.count == 528 }.map { r in
        let p = r.payload
        return ThreadInfo(number: u32(p[0..<4]), state: u32(p[4..<8]), messages: u32(p[8..<12]), waiting: u32(p[12..<16]),
                          name: cstring(p[16..<80]), summary: cstring(p[80..<336]), ref: cstring(p[336..<400]),
                          session: cstring(p[400..<464]), origin: cstring(p[464..<528]))
    }
}

// The thread's messages from the sequence number first, max at most, and
// the sequence number after the last one sent, where a next read starts.
func threadRead(_ c: Connection, thread: UInt32, first: UInt32, max: UInt32) throws -> (messages: [ThreadMessage], next: Int64) {
    let (records, next) = try threadRequest(c, AGENT_THREAD_READ, le32(thread) + le32(first) + le32(max) + le32(0), thread: thread)
    let messages = records.filter { $0.type == AGENT_THREAD_MESSAGE && $0.payload.count > 48 }.map { r in
        let p = r.payload
        return ThreadMessage(thread: u32(p[0..<4]), sequence: u32(p[4..<8]), who: u32(p[8..<12]), author: cstring(p[16..<48]),
                             text: String(decoding: p[48...], as: UTF8.self))
    }
    return (messages, next)
}

// A message added to the thread, an agent's or, with note, a note: its
// sequence number.
func threadSay(_ c: Connection, thread: UInt32, text: String, author: String, note: Bool) throws -> Int64 {
    let t = try threadText(text)
    let a = try threadText(author, what: "the author's name", max: THREAD_AUTHOR_MAX)
    let payload = le32(thread) + le32(note ? WHO_NOTE : WHO_AGENT) + a + [UInt8](repeating: 0, count: 32 - a.count) + t
    return try threadRequest(c, AGENT_THREAD_SAY, payload, thread: thread).result
}

// The thread's name, below 64 bytes, or its summary, below 256.
func threadSet(_ c: Connection, thread: UInt32, which: UInt32, text: String) throws {
    let t = which == THREAD_NAME ? try threadText(text, what: "a thread's name", max: 63)
        : try threadText(text, what: "a thread's summary", max: 255)
    _ = try threadRequest(c, AGENT_THREAD_SET, le32(thread) + le32(which) + t, thread: thread)
}

// The agents' state, which Home shows and does not keep (docs/home.md 3):
// the agent that answers the instance's threads, or with nil none; what
// the agent does in an open thread now, or with nil nothing. One line
// each: a control character in it is refused.
func threadAgent(_ c: Connection, name: String?) throws {
    try threadTell(c, which: THREAD_AGENT, thread: 0, text: name ?? "", what: "the agent's name", max: THREAD_AGENT_MAX)
}

func threadActivity(_ c: Connection, thread: UInt32, text: String?) throws {
    try threadTell(c, which: THREAD_ACTIVITY, thread: thread, text: text ?? "", what: "an activity", max: THREAD_ACTIVITY_MAX)
}

func threadTell(_ c: Connection, which: UInt32, thread: UInt32, text: String, what: String, max: Int) throws {
    let t = Array(text.utf8)
    if t.count > max { throw Failure("\(what) is \(t.count) bytes: at most \(max)") }
    if t.contains(where: { $0 < 32 || $0 == 127 }) { throw Failure("\(what) is one line: no control character") }
    _ = try threadRequest(c, AGENT_THREAD_SET, le32(thread) + le32(which) + t, thread: which == THREAD_ACTIVITY ? thread : nil)
}

let threadUsage = "usage: garden thread [-n <name>] [--] list | read <thread> [<from>] | say [-a <author>] <thread> <text> | "
    + "note [-a <author>] <thread> <text> | name <thread> <text> | summary <thread> <text> | agent [<name>] | activity <thread> [<text>]"

// garden thread <operation>: a line a thread or a message, or what was done.
func threadCommand(_ instance: Instance, author: String?) throws {
    guard let op = rest.first else { throw Failure(threadUsage) }
    let w = Array(rest.dropFirst())
    func number(_ s: String) throws -> UInt32 {
        guard let n = UInt32(s) else { throw Failure("\(s): not a thread's number") }
        return n
    }
    if author != nil && op != "say" && op != "note" { throw Failure("-a names the author of a say or a note") }
    switch op {
    case "list" where w.isEmpty:
        try withConnection(instance) { c in for t in try threads(c) { say(t.line) } }
    case "read" where w.count == 1 || w.count == 2:
        let thread = try number(w[0])
        let first = w.count == 2 ? try number(w[1]) : 0
        try withConnection(instance) { c in
            let r = try threadRead(c, thread: thread, first: first, max: UInt32.max)
            for m in r.messages { say(m.line) }
            say("garden: thread \(thread): \(r.messages.count) messages from \(first); the next is \(r.next)")
        }
    case "say" where w.count == 2, "note" where w.count == 2:
        let thread = try number(w[0])
        try withConnection(instance) { c in
            let n = try threadSay(c, thread: thread, text: w[1], author: author ?? "agent", note: op == "note")
            say("garden: thread \(thread): message \(n)")
        }
    case "name" where w.count == 2, "summary" where w.count == 2:
        let thread = try number(w[0])
        try withConnection(instance) { c in try threadSet(c, thread: thread, which: op == "name" ? THREAD_NAME : THREAD_SUMMARY, text: w[1]) }
        say("garden: thread \(thread): \(op) set")
    case "agent" where w.count <= 1:
        try withConnection(instance) { c in try threadAgent(c, name: w.first) }
        say(w.isEmpty ? "garden: no agent answers the threads" : "garden: \(w[0]) answers the threads")
    case "activity" where w.count == 1 || w.count == 2:
        let thread = try number(w[0])
        try withConnection(instance) { c in try threadActivity(c, thread: thread, text: w.count == 2 ? w[1] : nil) }
        say("garden: thread \(thread): " + (w.count == 2 ? "the activity set" : "no activity"))
    default:
        throw Failure(threadUsage)
    }
}
