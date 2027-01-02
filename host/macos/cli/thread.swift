// host/macos/cli/thread.swift: garden thread and the garden_thread tools,
// Home's threads from the Mac (docs/home.md 3): the conversations a person
// has in Garden Home with an agent, which Home keeps. The five requests of
// cell/agent.h go to the gateway, which sends each on to the root's home
// and relays the home's answer (src/sys/gateway/home.g); with no
// home on the line it refuses them with AGENT_E_NOHOME.
import CryptoKit
import Foundation

let AGENT_THREADS: UInt32 = 23, AGENT_THREAD_READ: UInt32 = 24, AGENT_THREAD_SAY: UInt32 = 25, AGENT_THREAD_SET: UInt32 = 26
let AGENT_THREAD_FILES: UInt32 = 40, AGENT_THREAD_TESTS: UInt32 = 41
let AGENT_THREAD: UInt32 = 119, AGENT_THREAD_MESSAGE: UInt32 = 120, AGENT_THREAD_FILE: UInt32 = 130, AGENT_THREAD_TEST: UInt32 = 131
let AGENT_E_NOHOME: UInt32 = 4
let THREAD_TEXT_MAX = 3944 // AGENT_THREAD_TEXT_MAX: what one message of the home's Channel holds beside a THREAD_MESSAGE's fields
let THREAD_AUTHOR_MAX = 31 // the author's field of 32 bytes, NUL-terminated
let THREAD_NAME: UInt32 = 1, THREAD_SUMMARY: UInt32 = 2, THREAD_AGENT: UInt32 = 3, THREAD_ACTIVITY: UInt32 = 4, THREAD_PROVIDER: UInt32 = 5
let THREAD_AGENT_MAX = 31 // the agent's name, as Home holds it
let THREAD_ACTIVITY_MAX = 127 // a thread's activity, a line, as Home holds it
let WHO_PERSON: UInt32 = 1, WHO_AGENT: UInt32 = 2, WHO_NOTE: UInt32 = 3, WHO_STOP: UInt32 = 5
let threadStates = ["?", "branch", "open", "landed", "discarded"] // AGENT_THREAD_*
let threadAuthors = ["?", "person", "agent", "note", "card", "stop"] // AGENT_WHO_*

let PROVIDER_CLAUDE: UInt32 = 0, PROVIDER_CODEX: UInt32 = 1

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
    let provider: UInt32 // AGENT_PROVIDER_*: who the person chose to answer
    var stateName: String { Int(state) < threadStates.count ? threadStates[Int(state)] : "state \(state)" }
    var line: String {
        "thread \(number): \(stateName), \(messages) messages, \(waiting) waiting, ref \(oneLine(ref))"
            + (session.isEmpty ? "" : ", session \(oneLine(session))")
            + (origin.isEmpty || origin == "main" ? "" : ", from \(oneLine(origin))") + ": \(oneLine(name))"
            + (summary.isEmpty ? "" : " -- " + oneLine(summary))
    }
    var json: [String: Any] {
        ["number": Int(number), "state": stateName, "messages": Int(messages), "waiting": Int(waiting), "name": name,
         "summary": summary, "ref": ref, "session": session, "origin": origin, "provider": provider == PROVIDER_CODEX ? "Codex" : "Claude"]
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
        throw Failure("the home of \(c.instance.name) refused the request (\(r.result)): \(which)a conversation whose person does not let agents in or stopped the agent, a field it does not take, or a full store of threads")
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
    return records.filter { $0.type == AGENT_THREAD && $0.payload.count == 532 }.map { r in
        let p = r.payload
        return ThreadInfo(number: u32(p[0..<4]), state: u32(p[4..<8]), messages: u32(p[8..<12]), waiting: u32(p[12..<16]),
                          name: cstring(p[16..<80]), summary: cstring(p[80..<336]), ref: cstring(p[336..<400]),
                          session: cstring(p[400..<464]), origin: cstring(p[464..<528]), provider: u32(p[528..<532]))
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

// Why a provider cannot answer, or nil when it can.
func threadProvider(_ c: Connection, _ provider: UInt32, why: String?) throws {
    try threadTell(c, which: THREAD_PROVIDER, thread: provider, text: why ?? "", what: "why it cannot answer", max: THREAD_ACTIVITY_MAX)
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

// The files of the branch that a project's conversation belongs to
// (struct agent_thread_files). Home finds the branch from the thread and
// asks at each request whether the person lets agents edit it.
let THREAD_FILE_MAX = 0x400000, THREAD_PATH_MAX = 512, THREAD_PIECE_MAX = 3072, FILES_ENTRIES = 1024
let FILES_LIST: UInt32 = 1, FILES_READ: UInt32 = 2, FILES_SAVE: UInt32 = 3, FILES_REVISION: UInt32 = 4
let FILES_BEGIN: UInt32 = 5, FILES_PACK: UInt32 = 6, FILES_PUBLISH: UInt32 = 7, FILES_STANDARD: UInt32 = 8
let FILES_WORKING: Int64 = -313, FILES_UNREADABLE: Int64 = -314

// AGENT_FILES_*, in words that say what an agent can do about it.
let filesRefusals: [Int64: String] = [
    -1: "not a project's conversation, or not a path inside its branch",
    -301: "the person does not let agents edit this branch, or stopped it. They can allow it with Let Agents Edit on the branch's page. Say so in the conversation and stop",
    -302: "the branch is closed, here or on another device. Nothing can be saved there",
    -303: "there is no such file or folder, or no such revision in this branch's history",
    -304: "conflict: somebody saved the file in the meantime, and nothing of yours was saved. An edit can be made again as it is. For a save, read the file again and use its new revision",
    -305: "a file with this name exists, and nothing was saved. Read it, then save with its revision",
    -306: "people saved this file while they were apart, so it has several versions. A person has to settle it first: the file's page in Home shows every version, to keep one or edit one. Say so in the conversation, and read the file again after that",
    -307: "that is a folder where a file is needed, or a file where a folder is",
    -308: "longer than \(THREAD_FILE_MAX) bytes, or a folder with more than \(FILES_ENTRIES) entries",
    -309: "the project has no room for it, and nothing was saved",
    -310: "the project is busy with another request. Try again",
    -311: "the project did not answer. A save may have been made all the same, so read the file before you save again",
    -315: "the person stopped this turn, and nothing was done. Stop here and say nothing more. Their next message starts another turn",
    -312: "Garden cannot build a project with a .g file of that name, and nothing was saved. Under src, or anywhere in a project whose bindings are not in src, a .g file and the folders it is in have names of at most 64 lowercase letters, digits and _ that start with a letter, in a path of at most 8 parts. prelude is taken at the top",
]

func threadFilesRequest(_ c: Connection, _ thread: UInt32, _ op: UInt32, path: String, offset: Int = 0, size: Int = 0,
                        revision: [UInt8] = [UInt8](repeating: 0, count: 24), digest: [UInt8] = [UInt8](repeating: 0, count: 32),
                        piece: ArraySlice<UInt8> = []) throws -> (files: [[UInt8]], result: Int64) {
    let r = try threadFilesResult(c, thread, op, path: path, offset: offset, size: size, revision: revision, digest: digest, piece: piece)
    if r.result < 0 { throw Failure("thread \(thread)\(path.isEmpty ? "" : ", \(oneLine(path))"): " + (filesRefusals[r.result] ?? "refused (\(r.result))")) }
    return r
}

func threadFilesResult(_ c: Connection, _ thread: UInt32, _ op: UInt32, path: String, offset: Int = 0, size: Int = 0,
                       revision: [UInt8] = [UInt8](repeating: 0, count: 24), digest: [UInt8] = [UInt8](repeating: 0, count: 32),
                       piece: ArraySlice<UInt8> = []) throws -> (files: [[UInt8]], result: Int64) {
    let p = Array(path.utf8)
    if p.count > THREAD_PATH_MAX { throw Failure("the path is \(p.count) bytes: at most \(THREAD_PATH_MAX)") }
    let fields = le32(thread) + le32(op) + le64(UInt64(offset)) + le64(UInt64(size)) + revision + digest + le32(UInt32(p.count)) + le32(0)
    let r = try request(c, AGENT_THREAD_FILES, fields + p + piece, wholeMs: 10000)
    return (r.records.filter { $0.type == AGENT_THREAD_FILE && $0.payload.count >= 40 }.map { $0.payload }, r.result)
}

// A folder's entries, the branch's own with an empty path.
func threadFiles(_ c: Connection, thread: UInt32, folder: String) throws -> [(name: String, size: Int, folder: Bool)] {
    try threadFilesRequest(c, thread, FILES_LIST, path: folder).files.map {
        (String(decoding: $0[40...], as: UTF8.self), Int(u64($0[24..<32])), u32($0[32..<36]) == 1)
    }
}

// A file's bytes and its revision, as text for the save that replaces it.
func threadFile(_ c: Connection, thread: UInt32, path: String) throws -> (bytes: [UInt8], revision: String) {
    let (files, size) = try threadFilesRequest(c, thread, FILES_READ, path: path)
    let bytes = files.flatMap { $0[40...] }
    guard let first = files.first, Int64(bytes.count) == size else { throw Failure("\(oneLine(path)): the file did not arrive whole. Read it again") }
    return (bytes, revisionText(first))
}

func revisionText(_ file: [UInt8]) -> String { file[0..<24].map { String(format: "%02x", $0) }.joined() }

// Where each line of a text begins. A last line needs no line feed.
func fileLines(_ bytes: [UInt8]) -> [Int] {
    var starts = bytes.isEmpty ? [] : [0]
    for (i, b) in bytes.enumerated() where b == 10 && i + 1 < bytes.count { starts.append(i + 1) }
    return starts
}

// Some whole lines of a text, from line on, and how many the text has.
func filePart(_ bytes: [UInt8], line: Int, count: Int?) throws -> (text: String, lines: Int) {
    let starts = fileLines(bytes)
    guard line >= 1, line <= starts.count else { throw Failure("line \(line): the file has \(starts.count) lines") }
    if let count, count < 1 { throw Failure("count: at least one line") }
    let last = min(count ?? starts.count, starts.count - line + 1) + line - 1
    let end = last < starts.count ? starts[last] : bytes.count
    return (String(decoding: bytes[starts[line - 1]..<end], as: UTF8.self), starts.count)
}

// Save the file with new in place of old, which it has once: the Blob ID
// of what was saved. The save is over the revision that old was found in.
// The new revision is not given: an agent that read only a part could save
// that over the whole file with it.
func threadEdit(_ c: Connection, thread: UInt32, path: String, old: String, new: String) throws -> String {
    if old.isEmpty { throw Failure("old is empty: give the text to replace") }
    if Array(old.utf8) == Array(new.utf8) { throw Failure("old and new are the same: nothing was saved") }
    let read = try threadFile(c, thread: thread, path: path)
    var bytes = Data(read.bytes)
    let piece = Data(old.utf8)
    guard let at = bytes.range(of: piece) else {
        throw Failure("\(oneLine(path)): old is not in the file as it is now, and nothing was saved. Read that part again")
    }
    if bytes.range(of: piece, in: at.lowerBound + 1..<bytes.count) != nil {
        throw Failure("\(oneLine(path)): old is in the file more than once, and nothing was saved. Give more of the text around it")
    }
    bytes.replaceSubrange(at, with: Data(new.utf8))
    _ = try threadSave(c, thread: thread, path: path, bytes: Array(bytes), revision: read.revision)
    return blobID(length: bytes.count, sha256: Array(SHA256.hash(data: bytes)))
}

// The whole file saved over revision, or a new file with none: its new
// revision. The last request saves. One that ends sooner changes nothing.
func threadSave(_ c: Connection, thread: UInt32, path: String, bytes: [UInt8], revision: String?) throws -> String {
    if bytes.count > THREAD_FILE_MAX { throw Failure("the text is \(bytes.count) bytes: at most \(THREAD_FILE_MAX)") }
    var base = [UInt8](repeating: 0, count: 24)
    if let revision {
        let digits = Array(revision.utf8)
        let b = digits.count == 48 ? stride(from: 0, to: 48, by: 2).compactMap { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16) } : []
        guard b.count == 24, b.contains(where: { $0 != 0 }) else { throw Failure("\(oneLine(revision)): not a revision that a read gave") }
        base = b
    }
    let digest = Array(SHA256.hash(data: bytes))
    // A project holds one arriving file. Two agents on its branches would
    // each replace the other's between two pieces, so one save goes at a time.
    let turn = open(home + "/" + c.instance.name + ".save.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard turn >= 0 else { throw Failure("cannot open the save lock: \(String(cString: strerror(errno)))") }
    defer { close(turn) }
    while flock(turn, LOCK_EX) != 0 {
        guard errno == EINTR else { throw Failure("cannot take the save lock: \(String(cString: strerror(errno)))") }
    }
    var offset = 0
    while true { // Bound: the pieces of THREAD_FILE_MAX
        let end = min(offset + THREAD_PIECE_MAX, bytes.count)
        let r = try threadFilesRequest(c, thread, FILES_SAVE, path: path, offset: offset, size: bytes.count, revision: base, digest: digest,
                                       piece: bytes[offset..<end])
        if end == bytes.count {
            guard let saved = r.files.first else { throw Failure("\(oneLine(path)): saved, but Home did not say its revision. Read it before you save again") }
            return revisionText(saved)
        }
        offset = end
    }
}

// Tests of that branch (struct agent_thread_tests). Home runs one program
// at one revision, and answers a request at once, so a run is asked for
// until it has ended.
let TESTS_RESULTS: UInt32 = 1, TESTS_RUN: UInt32 = 2, TESTS_STOP: UInt32 = 3, TESTS_REVIEW: UInt32 = 4
let TEST_NAME_MAX = 128, TEST_MESSAGE_MAX = 1024, TEST_MESSAGE_LINES = 12, TEST_SECONDS = 60, TEST_MIB = 256
let TEST_PIECES = 32, TEST_PIECE = 256 // what Bedrock's log keeps of a cell: SYS_LOG_CHUNKS and sys_log_chunk
let testStates = ["?", "building", "running", "exited", "faulted", "stopped", "rejected", "unknown", "refused", "review"] // AGENT_TEST_*

// AGENT_TESTS_*, and what an AGENT_FILES_* means here.
let testsRefusals: [Int64: String] = [
    -1: "not a project's conversation, or not a program's full name, a revision or a message as this tool takes them",
    -303: "there is no such run on this branch, or it has ended",
    -306: "people saved here while they were apart, so the branch has no one revision. The next save on it joins them",
    -309: "Home holds as many requests for a review as it can. A person has to review or close another branch first",
    -321: "the person does not let agents run tests on this branch, or stopped it. Letting agents edit is not enough. They can allow it with Let Agents Run Tests on the branch's page. Say so in the conversation, and do not ask again and again",
    -322: "the branch is not at that revision any more, and nothing was run. garden_thread_tests says what it is at now",
    -323: "no runs are left. The person can allow more on the branch's page. Say so in the conversation and stop",
    -324: "another test is running, of this branch or of another. Try again when it has ended",
    -325: "no test of that revision ended on this branch, or not the run you named, so nobody was asked. garden_thread_tests has the runs. Test the revision first if it has none",
    -326: "Main has that revision already, so there is nothing to review and nobody was asked",
]

struct TestRecord { // struct agent_thread_test and its texts
    let run: Int
    let state: String
    let code: Int64
    let revision, input, base: String // base58, as Home writes them; empty for none
    let flags: UInt32
    let program, text: String
    let unformatted: Int // G files that `lang fmt` would change, and the paths that fit
    let paths: [String]
    init?(_ p: [UInt8]) {
        guard p.count >= 128 else { return nil }
        let name = Int(u32(p[116..<120])), listed = Int(u32(p[124..<128]))
        guard name + listed <= p.count - 128 else { return nil }
        func id(_ at: Int) -> String { p[at..<at + 32].contains { $0 != 0 } ? hashBase58(Array(p[at..<at + 32])) : "" }
        run = Int(u32(p[0..<4]))
        let s = Int(u32(p[4..<8]))
        state = s < testStates.count ? testStates[s] : "state \(s)"
        code = Int64(bitPattern: u64(p[8..<16]))
        revision = id(16)
        input = id(48)
        base = id(80)
        flags = u32(p[112..<116])
        program = String(decoding: p[128..<128 + name], as: UTF8.self)
        unformatted = Int(u32(p[120..<124]))
        paths = String(decoding: p[(128 + name)..<(128 + name + listed)], as: UTF8.self).split(separator: "\n").map(String.init)
        text = String(decoding: p[(128 + name + listed)...], as: UTF8.self)
    }
    var ended: Bool { state != "building" && state != "running" }
    var passed: Bool { flags & 1 != 0 }
    var verdict: String {
        switch state {
        case "exited": return "ended with code \(code): " + (passed ? (flags & 8 != 0 ? "passed, it printed what its source says" : "its source does not say what it should print") : code != 0 ? "failed" : flags & 8 != 0 ? "failed, its source says that it prints something else" : "not a pass, what it printed could not be checked. Home can check at most \(TEST_PIECES) pieces of at most \(TEST_PIECE) bytes")
        case "faulted": return "crashed"
        case "stopped": return flags & 4 != 0 ? "stopped after \(TEST_SECONDS) seconds" : "stopped before it ended"
        case "rejected": return "did not build"
        case "unknown": return "result lost: neither a pass nor a failure"
        case "refused": return "not started"
        default: return state
        }
    }
    var lines: [String] {
        ["run \(run): \(oneLine(program)) at revision \(revision): \(verdict)"]
            + (text.isEmpty ? [] : [text]) + (flags & 2 != 0 ? [state == "rejected" || state == "refused" ? "there is more than is shown" : "more was printed than is shown"] : [])
            + (unformatted > 0 ? ["not in G's standard layout, which does not change the result: "
                + (paths.map(oneLine) + (unformatted > paths.count ? ["\(unformatted - paths.count) more"] : [])).joined(separator: ", ")] : [])
    }
    var json: [String: Any] {
        ["run": run, "program": program, "state": state, "verdict": verdict, "passed": passed, "checked": flags & 8 != 0, "cut": flags & 2 != 0, "late": flags & 4 != 0,
         "revision": revision, "input": input, "base": base, "text": text]
            .merging(state == "exited" ? ["code": Int(code)] : [:]) { a, _ in a }
            .merging(unformatted > 0 ? ["unformatted": ["count": unformatted, "paths": paths] as [String: Any]] : [:]) { a, _ in a }
    }
}

func branchRevision(_ revision: String) throws -> [UInt8] {
    guard let hex = bootSourceHash(revision) else { throw Failure("\(oneLine(revision)): not a revision that garden_thread_tests gave") }
    return try parseHash(hex)
}

func threadTestsRequest(_ c: Connection, _ thread: UInt32, _ op: UInt32, run: Int = 0, revision: String? = nil, program: String = "",
                        message: String = "") throws -> (records: [TestRecord], result: Int64) {
    let name = Array(program.utf8), text = Array(message.utf8)
    if name.count > TEST_NAME_MAX { throw Failure("the program's name is \(name.count) bytes: at most \(TEST_NAME_MAX)") }
    if text.count > TEST_MESSAGE_MAX { throw Failure("the message is \(text.count) bytes: at most \(TEST_MESSAGE_MAX)") }
    if text.filter({ $0 == 10 }).count >= TEST_MESSAGE_LINES { throw Failure("the message has more than \(TEST_MESSAGE_LINES) lines") }
    guard run >= 0, let number = UInt32(exactly: run) else { throw Failure("run: a run's number") }
    let id = try revision.map(branchRevision) ?? [UInt8](repeating: 0, count: 32)
    let r = try request(c, AGENT_THREAD_TESTS, le32(thread) + le32(op) + le32(number) + le32(UInt32(name.count)) + id + name + text, wholeMs: 10000)
    if r.result < 0 { throw Failure("thread \(thread): " + (testsRefusals[r.result] ?? filesRefusals[r.result] ?? "refused (\(r.result))")) }
    return (r.records.filter { $0.type == AGENT_THREAD_TEST }.compactMap { TestRecord($0.payload) }, r.result)
}

// Follow one run to its end. Home stops a program after TEST_SECONDS, and a
// build has no more than the rest.
func threadTestEnded(_ c: Connection, thread: UInt32, run: Int) throws -> TestRecord {
    for _ in 0..<600 {
        guard let r = try threadTestsRequest(c, thread, TESTS_RESULTS, run: run).records.first else { break }
        if r.ended { return r }
        try turnSleep(500_000)
    }
    throw Failure("run \(run) has not ended. garden_thread_tests says how it goes on. Do not start it again before it has a result")
}

// A G file of that branch as it is at a revision and in the standard layout,
// which is what `lang fmt` writes. Home begins to work it out at the first
// request and has it at a later one. Nothing is saved.
func threadLayout(_ c: Connection, thread: UInt32, path: String, revision: String) throws -> (now: [UInt8], base: String, standard: [UInt8]) {
    let id = try branchRevision(revision)
    for _ in 0..<600 {
        let r = try threadFilesResult(c, thread, FILES_STANDARD, path: path, digest: id)
        let bytes = r.files.flatMap { $0[40...] }
        if r.result >= 0 {
            guard Int64(bytes.count) == r.result else { throw Failure("\(oneLine(path)): the standard layout did not arrive whole. Ask again") }
            let (files, size) = try threadFilesRequest(c, thread, FILES_READ, path: path, digest: id)
            let now = files.flatMap { $0[40...] }
            guard let first = files.first, Int64(now.count) == size else { throw Failure("\(oneLine(path)): the file did not arrive whole. Ask again") }
            return (now, revisionText(first), bytes)
        }
        if r.result == FILES_UNREADABLE { throw Failure("\(oneLine(path)): no standard layout, and nothing was saved. " + String(decoding: bytes, as: UTF8.self)) }
        if r.result != FILES_WORKING {
            // Saves made apart leave the branch without one revision, whatever this file has.
            let why = r.result == -306 ? testsRefusals[-306] : filesRefusals[r.result] ?? testsRefusals[r.result]
            throw Failure("thread \(thread), \(oneLine(path)): " + (why ?? "refused (\(r.result))"))
        }
        try turnSleep(200_000)
    }
    throw Failure("\(oneLine(path)): the standard layout is not there after two minutes. Ask again")
}

// The edits that make want out of now, one after the other, where each old is
// in the file once when its turn comes, as threadEdit has it. nil when saving
// want whole is no more work.
let EDIT_COST = 300 // Bytes that a call of its own is worth
func layoutEdits(_ now: [UInt8], _ want: [UInt8]) -> [(old: [UInt8], new: [UInt8])]? {
    func lines(_ b: [UInt8]) -> [ArraySlice<UInt8>] {
        let starts = fileLines(b)
        return starts.indices.map { b[starts[$0]..<($0 + 1 < starts.count ? starts[$0 + 1] : b.count)] }
    }
    let a = lines(now), b = lines(want)
    // The search takes time by the square of the lines that differ.
    var count: [ArraySlice<UInt8>: Int] = [:]
    for line in a { count[line, default: 0] += 1 }
    for line in b { count[line, default: 0] -= 1 }
    if count.values.reduce(0, { $0 + abs($1) }) > 2000 { return nil }
    var gone = Set<Int>(), come = Set<Int>()
    for change in b.difference(from: a) {
        switch change {
        case .remove(let at, _, _): gone.insert(at)
        case .insert(let at, _, _): come.insert(at)
        }
    }
    var edits: [(old: [UInt8], new: [UInt8])] = []
    var i = 0, j = 0, size = 0
    while i < a.count || j < b.count {
        if !gone.contains(i) && !come.contains(j) { i += 1; j += 1; continue }
        let i0 = i, j0 = j
        while gone.contains(i) { i += 1 }
        while come.contains(j) { j += 1 }
        // The file has want's lines before this place and now's after it.
        let file = Data(b[..<j0].joined()) + Data(a[i0...].joined())
        var before = 0, after = 0
        while true { // Bound: the whole file is there once
            let head = b[(j0 - before)..<j0].joined(), tail = a[i..<(i + after)].joined()
            let old = Data(head) + Data(a[i0..<i].joined()) + Data(tail)
            if let at = file.range(of: old), file.range(of: old, in: at.lowerBound + 1..<file.count) == nil {
                edits.append((Array(old), Array(head) + Array(b[j0..<j].joined()) + Array(tail)))
                size += EDIT_COST + old.count + edits.last!.new.count
                break
            }
            if before == j0 && i + after == a.count { return nil } // An empty file
            before = min(before + 1, j0)
            after = min(after + 1, a.count - i)
        }
        if size >= want.count { return nil }
    }
    return edits
}

let threadUsage = "usage: garden thread [-n <name>] [--] list | read <thread> [<from>] | say [-a <author>] <thread> <text> | "
    + "note [-a <author>] <thread> <text> | name <thread> <text> | summary <thread> <text> | agent [<name>] | activity <thread> [<text>] | "
    + "export <thread> <directory> [<revision>]"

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
    case "export" where w.count == 2 || w.count == 3:
        let thread = try number(w[0])
        try withConnection(instance) { c in
            let r = try threadExport(c, thread: thread, dir: w[1], revision: w.count == 3 ? w[2] : nil)
            say("garden: thread \(thread): \(r.files) files, revision \(r.revision)")
        }
    default:
        throw Failure(threadUsage)
    }
}
