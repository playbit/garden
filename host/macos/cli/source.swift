// host/macos/cli/source.swift: garden src and garden_src, the source graph of
// an instance from the Mac (docs/source.md 6 and 7). An operation's words
// are lang graph <store>'s (lang/cmdgraph.c), made a request that
// port.swift's sourceRequest sends and the gateway forwards to the source
// cell. The mirror's two, import and export of a directory, are loops over
// the operations, the directory read and written here by the rules that
// lang/dir.c and lang/mirror.c follow for lang graph, so that a tree
// imports and exports alike through either.
import CryptoKit
import Foundation

// Each operation and its words after it, in lang graph's order: the usage,
// garden_src's enum and what sourcePlan takes.
let sourceForms: [(op: String, words: String)] = [
    ("open", "<ref> <session>"), ("sessions", ""), ("abort", "<session>"),
    ("put", "<session> <namespace> [after <name>]"), ("replace", "<session> <namespace>"),
    ("delete", "<session> <name>"), ("move", "<session> <name> <name>"), ("place", "<session> <name> [after <name>]"),
    ("commit", "<session> <message> [<author>]"), ("merge", "<ref> <where> [<session>]"), ("conflicts", "<session>"),
    ("show", "<where> <name> [<columns>]"), ("list", "<where> [<namespace>]"), ("find", "<where> <name>"), ("check", "<where>"),
    ("hash", "<where> <name>"), ("log", "<where>"), ("diff", "<where> <where>"),
    ("build", "<program> [<where>]"), ("import", "<directory>"), ("export", "[<where>] <directory>"), ("apps", "<ref>"),
    ("publish", "<source-hash>"), ("add", "<source-hash>"), ("status", "<source-hash>"),
    ("drop", "<source-hash>"), ("collect", ""),
]

func sourceForm(_ op: String) -> String {
    let words = sourceForms.first(where: { $0.op == op })?.words ?? ""
    return "garden src \(op)" + (words.isEmpty ? "" : " " + words) + (op == "put" || op == "replace" ? " < text" : "")
}

let sourceUsage = "usage: garden src [-n <name>] <operation> [words], one of:\n"
    + sourceForms.map { "  " + sourceForm($0.op) }.joined(separator: "\n")

struct MirrorSnapshot: Equatable {
    let base: [UInt8]?
    let text: [UInt8]
    let count: Int

    // Read the files and their .base under the caller's directory lock.
    init(_ dir: String) throws {
        base = try mirrorBase(dir)
        (text, count) = try mirrorFiles(dir)
    }
}

func lockMirror(_ dir: String, _ lock: Int32) throws -> Int32 {
    let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | lock)
    if fd < 0 { throw Failure("cannot lock \(dir): \(String(cString: strerror(errno)))") }
    return fd
}

enum SourcePlan {
    case request(SourceRequest)
    case mirrorImport(dir: String, snapshot: MirrorSnapshot)
    case mirrorExport(at: String, dir: String)
}

// The operation's words made a plan, before the instance is asked: nil for
// words that are not the operation's (lang/cmdgraph.c, operation), which
// the caller refuses with its form. text is asked for a put's or a
// replace's definitions once the words are right. An import's directory is
// read here, so that what it refuses it refuses without the instance.
func sourcePlan(_ op: String, _ w: [String], text: () -> [UInt8]) throws -> SourcePlan? {
    let after = w.count == 4 && w[2] == "after"
    switch op {
    case "publish", "add", "status", "drop":
        guard w.count == 1 else { return nil }
        let hash = try parseHash(w[0])
        let kinds = ["publish": SOURCE_PUBLISH, "add": SOURCE_ADD, "status": SOURCE_STATUS, "drop": SOURCE_DROP]
        return .request(SourceRequest(kind: kinds[op]!, at: hashHex(hash[...])))
    case "build" where w.count == 1 || w.count == 2:
        return .request(SourceRequest(kind: SOURCE_BUILD, at: w.count == 2 ? w[1] : "main", name: w[0]))
    case "collect" where w.isEmpty: return .request(SourceRequest(kind: SOURCE_COLLECT))
    case "open" where w.count == 2: return .request(SourceRequest(kind: SOURCE_OPEN, session: w[1], at: w[0]))
    case "sessions" where w.isEmpty: return .request(SourceRequest(kind: SOURCE_SESSIONS))
    case "abort" where w.count == 1: return .request(SourceRequest(kind: SOURCE_ABORT, session: w[0]))
    case "put" where w.count == 2 || after:
        return .request(SourceRequest(kind: SOURCE_PUT, flags: after ? SOURCE_AFTER : 0, session: w[0], name: w[1],
                                      other: after ? w[3] : "", text: text()))
    case "replace" where w.count == 2: return .request(SourceRequest(kind: SOURCE_REPLACE, session: w[0], name: w[1], text: text()))
    case "delete" where w.count == 2: return .request(SourceRequest(kind: SOURCE_DELETE, session: w[0], name: w[1]))
    case "move" where w.count == 3: return .request(SourceRequest(kind: SOURCE_MOVE, session: w[0], name: w[1], other: w[2]))
    case "place" where w.count == 2 || after:
        return .request(SourceRequest(kind: SOURCE_PLACE, flags: after ? SOURCE_AFTER : 0, session: w[0], name: w[1], other: after ? w[3] : ""))
    case "commit" where w.count == 2 || w.count == 3:
        return .request(SourceRequest(kind: SOURCE_COMMIT, session: w[0], other: w.count == 3 ? w[2] : "", text: Array(w[1].utf8)))
    case "merge" where w.count == 2 || w.count == 3:
        return .request(SourceRequest(kind: SOURCE_MERGE, flags: w.count == 3 ? SOURCE_SESSION : 0, session: w.count == 3 ? w[2] : "",
                                      at: w[0], other: w[1]))
    case "conflicts" where w.count == 1: return .request(SourceRequest(kind: SOURCE_CONFLICTS, session: w[0]))
    case "show" where w.count == 2 || w.count == 3:
        return .request(SourceRequest(kind: SOURCE_SHOW, at: w[0], name: w[1], columns: w.count == 3 ? try sourceColumns(w[2]) : 0))
    case "list" where w.count == 1 || w.count == 2: return .request(SourceRequest(kind: SOURCE_LIST, at: w[0], name: w.count == 2 ? w[1] : ""))
    case "find" where w.count == 2: return .request(SourceRequest(kind: SOURCE_FIND, at: w[0], name: w[1]))
    case "check" where w.count == 1: return .request(SourceRequest(kind: SOURCE_CHECK, at: w[0]))
    case "hash" where w.count == 2: return .request(SourceRequest(kind: SOURCE_HASH, at: w[0], name: w[1]))
    case "log" where w.count == 1: return .request(SourceRequest(kind: SOURCE_LOG, at: w[0]))
    case "diff" where w.count == 2: return .request(SourceRequest(kind: SOURCE_DIFF, at: w[0], other: w[1]))
    case "import" where w.count == 1:
        let fd = try lockMirror(w[0], O_SHLOCK)
        defer { close(fd) }
        return .mirrorImport(dir: w[0], snapshot: try MirrorSnapshot(w[0]))
    case "export" where w.count == 1 || w.count == 2: return .mirrorExport(at: w.count == 2 ? w[0] : "main", dir: w[w.count - 1])
    case "apps" where w.count == 1: return .request(SourceRequest(kind: SOURCE_APPS, at: w[0]))
    default: return nil
    }
}

// show's width (cell/source.h, SOURCE_COLUMNS_MIN and _MAX): the columns
// its text is laid out at, digits alone, refused here as lang refuses it.
let SOURCE_COLUMNS_MIN: UInt32 = 20, SOURCE_COLUMNS_MAX: UInt32 = 400

func sourceColumns(_ word: String) throws -> UInt32 {
    guard word.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = UInt32(word), n >= SOURCE_COLUMNS_MIN, n <= SOURCE_COLUMNS_MAX else {
        throw Failure("a width is \(SOURCE_COLUMNS_MIN) to \(SOURCE_COLUMNS_MAX) columns, not \(word)")
    }
    return n
}

// The plan carried out: the operation, or the mirror's loop: the status of
// the last operation run, the first that did not end in 0 or the import's
// own. out and err are given the operations' bytes as they come, and out
// the loop's own lines, each "garden: " and a line feed.
func sourceRun(_ c: Connection, _ plan: SourcePlan, out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    switch plan {
    case .request(let q) where q.kind == SOURCE_BUILD:
        var bytes = Data()
        var overflow = false
        let status = try sourceRequest(c, q, out: { part in
            if part.count > BINARY_MAX - bytes.count { overflow = true }
            else { bytes.append(contentsOf: part) }
        }, err: err)
        if status == SYS_E_BUSY { throw Failure("a source build is already in progress") }
        guard status == 0 else { return status }
        guard !overflow && !bytes.isEmpty else { throw Failure("invalid source build size") }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let dir = URL(fileURLWithPath: home).appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(hash + ".bin")
        try bytes.write(to: file, options: .atomic)
        out(Array((file.path + "\n").utf8))
        return 0
    case .request(let q): return try sourceRequest(c, q, out: out, err: err)
    case .mirrorImport(let dir, let snapshot):
        return try mirrorImport(c, dir: dir, snapshot: snapshot, out: out, err: err)
    case .mirrorExport(let at, let dir): return try mirrorExport(c, at: at, dir: dir, out: out, err: err)
    }
}

// ---- The mirror (docs/source.md 7) -----------------------------------------------

// What lang/graph.c's commit says when it refuses a session whose root is
// its base's: there was nothing to commit.
let nothingToCommit = "nothing to commit: the session's root is its base's"

// garden src import <directory>: the session mirror opened on main unless
// one is open, the directory's files imported into it, on .base's commit
// when .base names one. Commit that root and export the resulting commit
// back into the directory, so .base and the files describe one revision. The ref is the open session's own, main unless mirror was
// opened on another. A commit with nothing to commit leaves the directory
// as it is, and so does a merge session made by a commit whose ref moved
// on (status 3), which a person resolves with conflicts and the writes.
func mirrorImport(_ c: Connection, dir: String, snapshot: MirrorSnapshot,
                  out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    func note(_ s: String) { out(Array(("garden: " + s + "\n").utf8)) }
    // the sessions, a line each: "<name> <ref> <base>[ <other>]" (lang/graph.c, session_print)
    var listing: [UInt8] = []
    var status = try sourceRequest(c, SourceRequest(kind: SOURCE_SESSIONS), out: { listing += $0 }, err: err)
    if status != 0 { return status }
    let sessions = String(decoding: listing, as: UTF8.self).split(separator: "\n")
    if !sessions.contains(where: { $0.split(separator: " ").first == "mirror" }) {
        status = try sourceRequest(c, SourceRequest(kind: SOURCE_OPEN, session: "mirror", at: "main"), out: out, err: err)
        if status != 0 { return status }
    }
    // a .base of zeros is an export of a session on nothing (lang/mirror.c, mirror_import)
    let text = snapshot.text
    let on = snapshot.base.flatMap { b in b.contains { $0 != 0 } ? b : nil }
    var root: [UInt8] = []
    var request = SourceRequest(kind: SOURCE_IMPORT, flags: on != nil ? SOURCE_BASE : 0, base: on ?? [], session: "mirror")
    func imported(_ bytes: [UInt8]) { root += bytes; out(bytes) }
    if text.count <= SOURCE_TEXT_MAX {
        request.text = text
        status = try sourceRequest(c, request, out: imported, err: err)
    } else {
        request.flags |= SOURCE_CHUNK
        let digest = Array(SHA256.hash(data: Data(text)))
        let headerSize = 8 + digest.count
        var offset = 0
        while offset < text.count {
            let end = min(text.count, offset + SOURCE_TEXT_MAX - headerSize)
            request.text = le32(UInt32(offset)) + le32(UInt32(text.count)) + digest + text[offset..<end]
            status = try sourceRequest(c, request, out: imported, err: err)
            if end < text.count && status != SOURCE_CONTINUE {
                if status == 0 { throw Failure("the source cell finished an incomplete import") }
                return status
            }
            offset = end
        }
    }
    if status != 0 { return status }
    let hash = String(decoding: root, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let commit = SourceRequest(kind: SOURCE_COMMIT, flags: SOURCE_IF_ROOT, base: try parseHash(hash),
                               session: "mirror", text: Array("the import of \(dir)".utf8))
    var said: [UInt8] = []
    var committed: [UInt8] = []
    status = try sourceRequest(c, commit, out: { committed += $0; out($0) }, err: { said += $0; err($0) })
    switch status {
    case 0:
        let revision = String(decoding: committed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try parseHash(revision)
        do {
            let status = try mirrorExport(c, at: revision, dir: dir, expected: snapshot, out: out, err: err)
            if status != 0 { err(Array("garden: import committed \(revision), export ended with status \(status)\n".utf8)) }
            return status
        } catch {
            let failure = error as? Failure
            throw Failure("import committed \(revision), export failed: \(failure?.message ?? String(describing: error))",
                          lost: failure?.lost ?? false)
        }
    case 2 where String(decoding: said, as: UTF8.self).contains(nothingToCommit):
        note("nothing changed: the \(snapshot.count) files of \(dir) are the root \(hash), the session mirror's base's; \(dir) is left as it is")
        return 0
    case 3:
        note("the merge session mirror holds conflicts (garden src conflicts mirror); \(dir) is left as it is")
        return 3
    default:
        return status
    }
}

// garden src export [<where>] <directory>: the tree at where, a session, a
// ref or a commit, written to the directory once the DONE says 0, as
// lang/mirror.c writes it: the directory made, every file whose bytes are
// not there already written, so that one that did not change keeps its
// time, with the directories above it; then every ".g" file under the
// directory the export did not write removed, and every directory left
// empty, names that begin with "." left alone; then <directory>/.base, the
// commit, 64 hexadecimal digits and a line feed, zeros for a session on
// nothing. An export that fails writes nothing.
func mirrorExport(_ c: Connection, at: String, dir: String, pinned: Bool = false, expected: MirrorSnapshot? = nil,
                  out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    var files: [(path: String, bytes: [UInt8])] = []
    var seen = Set<String>()
    var again: String? = nil
    var commit: [UInt8]? = nil
    let status = try sourceRequest(c, SourceRequest(kind: pinned ? SOURCE_PIN_TREE : SOURCE_EXPORT, at: at), out: out, err: err,
                                   file: { path, bytes in
                                       if files.last?.path == path { // the next piece of a long file
                                           files[files.count - 1].bytes += bytes
                                           return
                                       }
                                       if !seen.insert(path).inserted { again = again ?? path }
                                       files.append((path, Array(bytes)))
                                   },
                                   base: { commit = $0 })
    if status != 0 { return status }
    if let path = again { throw Failure("the export of \(at) sent \(path) twice, apart") }
    if !pinned && commit == nil { throw Failure("the export of \(at) ended without its BASE") }
    if expected == nil && mkdir(dir, 0o777) != 0 && errno != EEXIST {
        throw Failure("cannot make the directory \(dir)")
    }
    let fd = try lockMirror(dir, O_EXLOCK)
    defer { close(fd) }
    if let expected, try MirrorSnapshot(dir) != expected {
        throw Failure("\(dir) changed during import; local files were kept. Retry the import.")
    }
    let r = try mirrorWrite(dir, files, pinned ? nil : commit)
    guard !pinned, let b = commit else { return 0 }
    let hash = hashHex(b[0..<32])
    let revision = b.contains { $0 != 0 } ? "the commit \(hash)" : "a session on nothing"
    let source = at == hash ? revision : "\(at), \(revision)"
    out(Array("garden: \(dir) is the tree of \(source): \(files.count) files, \(r.written) written, \(r.removed) removed\n".utf8))
    return 0
}

// The files and .base into the directory, as mirrorExport says: how many
// files were written and how many removed.
func mirrorWrite(_ dir: String, _ files: [(path: String, bytes: [UInt8])], _ base: [UInt8]?) throws -> (written: Int, removed: Int) {
    func same(_ path: String, _ bytes: [UInt8]) -> Bool {
        guard let data = FileManager.default.contents(atPath: path) else { return false }
        return data.count == bytes.count && [UInt8](data) == bytes
    }
    func write(_ path: String, _ bytes: [UInt8]) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o666)
        if fd < 0 { throw Failure("cannot write \(path)") }
        let ok = writeAll(fd, bytes, bytes.count)
        if close(fd) != 0 || !ok { throw Failure("cannot write \(path)") }
    }
    var kept = Set<String>()
    var written = 0
    for f in files {
        let full = dir + "/" + f.path
        kept.insert(full)
        if same(full, f.bytes) { continue }
        // the directories above it, each path up to a "/" after the first byte (lang/mirror.c, parents)
        let bytes = Array(full.utf8)
        for (k, b) in bytes.enumerated() where k > 0 && b == 47 {
            if mkdir(String(decoding: bytes[0..<k], as: UTF8.self), 0o777) != 0 && errno != EEXIST {
                throw Failure("cannot make the directory of \(full)")
            }
        }
        try write(full, f.bytes)
        written += 1
    }
    // the sweep (lang/mirror.c, sweep): every directory under dir, breadth
    // first, links not followed; a ".g" file not written removed
    var dirs = [dir]
    var removed = 0
    var i = 0
    while i < dirs.count {
        let d = dirs[i]
        i += 1
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: d) else { throw Failure("cannot open the directory \(d)") }
        for name in names where !name.hasPrefix(".") {
            let path = d + "/" + name
            var sb = stat()
            if lstat(path, &sb) != 0 { continue }
            if sb.st_mode & S_IFMT == S_IFDIR {
                dirs.append(path)
            } else if sb.st_mode & S_IFMT == S_IFREG && name.utf8.count > 2 && name.utf8.suffix(2).elementsEqual(".g".utf8) && !kept.contains(path) {
                if unlink(path) != 0 { throw Failure("cannot remove \(path)") }
                removed += 1
            }
        }
    }
    // a directory that is empty now, the deepest first: rmdir refuses one that is not
    for d in dirs.dropFirst().reversed() { rmdir(d) }
    if let base {
        let line = Array(hashHex(base[0..<32]).utf8) + [10]
        if !same(dir + "/.base", line) { try write(dir + "/.base", line) }
    }
    return (written, removed)
}

// <directory>/.base, as lang/mirror.c's read_base reads it: nil when there
// is none, else the commit, which is 64 lowercase hexadecimal digits and a
// line feed or is refused.
func mirrorBase(_ dir: String) throws -> [UInt8]? {
    let path = dir + "/.base"
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    let b = [UInt8](data)
    func digit(_ c: UInt8) -> UInt8? { c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : nil } // 0-9, a-f
    var out: [UInt8] = []
    if b.count == 65 && b[64] == 10 {
        for i in stride(from: 0, to: 64, by: 2) {
            guard let hi = digit(b[i]), let lo = digit(b[i + 1]) else { break }
            out.append(hi << 4 | lo)
        }
    }
    if out.count != 32 { throw Failure("\(path) is not a commit's 64 digits and a line feed") }
    return out
}

func lowerWord(_ s: String) -> Bool {
    let b = Array(s.utf8)
    return !b.isEmpty && b.count <= 64 && b[0] >= 97 && b[0] <= 122 && b.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) }
}

// The directory's files as lang/dir.c reads a tree (tree_load and
// tree_entry): breadth first, a directory's entries in the order of their
// bytes; a name that begins with "." skipped, file or directory; links
// followed; more than 4,096 entries in one directory refused; a directory
// a namespace, which lang/tree.c's tree_ns holds to a lower word of at
// most 64 bytes, at most 8 deep and, in the root, not prelude, refused
// when it is not, files or no files; a name that does not end in ".g"
// skipped, and one that does refused when it is a link to nothing or not
// a regular file. The source cell holds each file's namespace to the same
// as it reads the text.
func mirrorFiles(_ dir: String) throws -> (text: [UInt8], count: Int) {
    var found: [(path: String, size: Int)] = []
    var queue: [(rel: String, depth: Int)] = [("", 0)] // depth: of the namespace the directory is, the root's 0
    var i = 0
    while i < queue.count { // bounded: every directory is at most 8 deep
        let (rel, depth) = queue[i]
        i += 1
        let full = rel.isEmpty ? dir : dir + "/" + rel
        guard let all = try? FileManager.default.contentsOfDirectory(atPath: full) else { throw Failure("cannot open the directory \(full)") }
        let names = all.filter { !$0.hasPrefix(".") }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        if names.count > 4096 { throw Failure("\(full): more than 4096 entries") }
        for name in names {
            let path = full + "/" + name
            let relPath = rel.isEmpty ? name : rel + "/" + name
            let named = name.utf8.count >= 3 && name.utf8.suffix(2).elementsEqual(".g".utf8)
            var sb = stat()
            if stat(path, &sb) != 0 {
                if !named { continue } // a link to nothing that is no namespace's
                throw Failure("cannot stat \(path)")
            }
            if sb.st_mode & S_IFMT == S_IFDIR {
                if !lowerWord(name) { throw Failure("\(path): a namespace is a lower word of at most 64 bytes") }
                if depth == 0 && name == "prelude" {
                    throw Failure("\(path): prelude.g is the root namespace's file, so no namespace of the root is named prelude")
                }
                if depth == 8 { throw Failure("\(path): namespaces nest deeper than 8") }
                queue.append((relPath, depth + 1))
                continue
            }
            if !named { continue }
            if sb.st_mode & S_IFMT != S_IFREG { throw Failure("\(path): not a file") } // a pipe could wait for ever
            if relPath.utf8.count > SOURCE_PATH_MAX { throw Failure("\(path): a path under \(dir) longer than \(SOURCE_PATH_MAX) bytes") }
            found.append((relPath, Int(sb.st_size)))
        }
    }
    found.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    func entry(_ pathLen: Int, _ len: Int) -> Int { 8 + (pathLen + len + 7) / 8 * 8 }
    let size = found.reduce(0) { $0 + entry($1.path.utf8.count, $1.size) }
    func tooLarge(_ n: Int) -> Failure {
        Failure("the import of \(dir) is \(n) bytes of files, more than the \(SOURCE_IMPORT_MAX)-byte import limit")
    }
    if size > SOURCE_IMPORT_MAX { throw tooLarge(size) }
    var text: [UInt8] = []
    for f in found {
        guard let data = FileManager.default.contents(atPath: dir + "/" + f.path) else { throw Failure("cannot read \(dir)/\(f.path)") }
        let p = Array(f.path.utf8)
        text += le32(UInt32(p.count)) + le32(UInt32(data.count)) + p + [UInt8](data)
        text += [UInt8](repeating: 0, count: (8 - (p.count + data.count) % 8) % 8)
        if text.count > SOURCE_IMPORT_MAX { throw tooLarge(text.count) } // a file that grew since its stat
    }
    return (text, found.count)
}
