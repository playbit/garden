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
    ("put", "<session> <namespace> [after <name>]"), ("replace-all", "<session> <namespace>"),
    ("delete", "<session> <name>"), ("move", "<session> <name> <name>"), ("place", "<session> <name> [after <name>]"),
    ("commit", "<session> <message> [<author>]"), ("merge", "<ref> <where> [<session>]"), ("conflicts", "<session>"),
    ("show", "<where> <name> [<columns>]"), ("list", "<where> [<namespace>]"), ("find", "<where> <name>"), ("check", "<where>"),
    ("hash", "<where> <name>"), ("log", "<where>"), ("diff", "<where> <where>"),
    ("build", "<program> [<where>]"), ("import", "<directory> [<request-id>]"), ("export", "[<where>] <directory>"), ("apps", "<ref>"),
    ("publish", "<source-hash> [--export-public]"), ("add", "<source-hash>"), ("status", "<source-hash>"),
    ("save", "<session> <request-id> <resource>..."),
    ("save-intent", "<session> <request-id> <resource>..."),
    ("save-file", "<session> <request-id> <resource>..."),
    ("rebind", "<session> <request-id>"), ("abandon", "<session> <request-id>"),
    ("binding", "<session> <resource>"), ("saves", "<session>"), ("users", "<session> file <file-ref> | <session> digest <sha256>"),
    ("drop", "<source-hash>"), ("collect", ""),
]

func sourceForm(_ op: String) -> String {
    let words = sourceForms.first(where: { $0.op == op })?.words ?? ""
    return "garden src \(op)" + (words.isEmpty ? "" : " " + words) + (["put", "replace-all", "save", "save-file", "save-intent"].contains(op) ? " < input" : "")
}

// What put and replace-all do to a namespace's other definitions, which
// garden src's usage and garden_src's description both say.
let sourceWrites = "put adds definitions and changes existing ones in place, deleting nothing: "
    + "it is how to change one definition. replace-all makes the namespace's comment, entries and order "
    + "exactly what it is given and deletes every definition not given, naming them on a line \"deleted: a, b\"."

let sourceUsage = "usage: garden src [-n <name>] <operation> [words], one of:\n"
    + sourceForms.map { "  " + sourceForm($0.op) }.joined(separator: "\n") + "\n" + sourceWrites

struct MirrorSnapshot: Equatable {
    let base: [UInt8]?
    let text: [UInt8]
    let count: Int
    let hasAssets: Bool

    let device: dev_t
    let inode: ino_t

    // The import and its writeback must describe the same directory.
    init(_ dir: String, locked fd: Int32) throws {
        var locked = stat(), named = stat()
        guard fstat(fd, &locked) == 0 else { throw Failure("cannot inspect locked mirror directory") }
        device = locked.st_dev
        inode = locked.st_ino
        func checkDirectory() throws {
            guard stat(dir, &named) == 0, named.st_dev == locked.st_dev, named.st_ino == locked.st_ino else {
                throw Failure("mirror directory changed during import: " + dir)
            }
        }
        try checkDirectory()
        base = try mirrorBase(dir)
        (text, count, hasAssets) = try mirrorFiles(dir, fd)
        try checkDirectory()
    }
}

func lockMirror(_ dir: String, _ lock: Int32) throws -> Int32 {
    let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | lock)
    if fd < 0 { throw Failure("cannot lock \(dir): \(String(cString: strerror(errno)))") }
    return fd
}

enum SourcePlan {
    case request(SourceRequest)
    case save(SourceRequest)
    case mirrorImport(dir: String, snapshot: MirrorSnapshot, requestID: String?)
    case mirrorExport(at: String, dir: String)
}

// The operation's words made a plan, before the instance is asked: nil for
// words that are not the operation's (lang/cmdgraph.c, operation), which
// the caller refuses with its form. text is asked for a put's or a
// replace-all's definitions once the words are right. An import's directory is
// read here, so that what it refuses it refuses without the instance.
func sourcePlan(_ op: String, _ w: [String], text: () -> [UInt8]) throws -> SourcePlan? {
    let after = w.count == 4 && w[2] == "after"
    switch op {
    case "publish", "add", "status", "drop":
        let exportPublic = op == "publish" && w.count == 2 && w[1] == "--export-public"
        guard w.count == 1 || exportPublic else { return nil }
        let hash = try parseHash(w[0])
        let kinds = ["publish": SOURCE_PUBLISH, "add": SOURCE_ADD, "status": SOURCE_STATUS, "drop": SOURCE_DROP]
        return .request(SourceRequest(kind: kinds[op]!, flags: exportPublic ? 0x100 : 0, at: hashHex(hash[...])))
    case "build" where w.count == 1 || w.count == 2:
        return .request(SourceRequest(kind: SOURCE_BUILD, at: w.count == 2 ? w[1] : "main", name: w[0]))
    case "collect" where w.isEmpty: return .request(SourceRequest(kind: SOURCE_COLLECT))
    case "open" where w.count == 2: return .request(SourceRequest(kind: SOURCE_OPEN, session: w[1], at: w[0]))
    case "sessions" where w.isEmpty: return .request(SourceRequest(kind: SOURCE_SESSIONS))
    case "abort" where w.count == 1: return .request(SourceRequest(kind: SOURCE_ABORT, session: w[0]))
    case "put" where w.count == 2 || after:
        return .request(SourceRequest(kind: SOURCE_PUT, flags: after ? SOURCE_AFTER : 0, session: w[0], name: w[1],
                                      other: after ? w[3] : "", text: text()))
    case "replace-all" where w.count == 2:
        return .request(SourceRequest(kind: SOURCE_REPLACE_ALL, session: w[0], name: w[1], text: text()))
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
    case "save", "save-file", "save-intent":
        guard w.count >= 3, w.dropFirst(2).allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else { return nil }
        var bytes = w.dropFirst(2).flatMap { Array($0.utf8) + [UInt8(0)] }
        bytes.append(0)
        bytes += text()
        let q = SourceRequest(kind: op == "save-intent" ? SOURCE_SAVE_INTENT : SOURCE_SAVE_FILE, session: w[0], at: w[1], text: bytes)
        return op == "save" ? .save(q) : .request(q)
    case "rebind", "abandon":
        guard w.count == 2 else { return nil }
        return .request(SourceRequest(kind: op == "rebind" ? SOURCE_REBIND : SOURCE_ABANDON, session: w[0], at: w[1]))
    case "saves" where w.count == 1: return .request(SourceRequest(kind: SOURCE_SAVES, session: w[0]))
    case "binding" where w.count == 2: return .request(SourceRequest(kind: SOURCE_BINDING, session: w[0], name: w[1]))
    case "users" where w.count == 3: return .request(SourceRequest(kind: SOURCE_USERS, session: w[0], at: w[1], name: w[2]))
    case "import" where w.count == 1 || w.count == 2:
        if w.count == 2 && w[1].isEmpty { throw Failure("an explicit import request ID cannot be empty") }
        let fd = try lockMirror(w[0], O_SHLOCK)
        defer { close(fd) }
        let snapshot = try MirrorSnapshot(w[0], locked: fd)
        return .mirrorImport(dir: w[0], snapshot: snapshot, requestID: w.count == 2 ? w[1] : nil)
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
    case .save(let q):
        let status = try sourceRequest(c, q, out: out, err: err)
        guard status == 0 else { return status }
        return try sourceRequest(c, SourceRequest(kind: SOURCE_REBIND, session: q.session, at: q.at), out: out, err: err)
    case .mirrorImport(let dir, let snapshot, let requestID):
        return try mirrorImport(c, dir: dir, snapshot: snapshot, requestID: requestID, out: out, err: err)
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
func mirrorImport(_ c: Connection, dir: String, snapshot: MirrorSnapshot, requestID explicitID: String?,
                  out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    let automatic = explicitID == nil && snapshot.hasAssets
    let requestID = explicitID ?? (automatic ? UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") : "")
    let flags: UInt32 = automatic ? SOURCE_AUTO_ID : 0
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
    var request = SourceRequest(kind: SOURCE_IMPORT, flags: flags | (on != nil ? SOURCE_BASE : 0), base: on ?? [], session: "mirror", name: requestID)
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
    let commit = SourceRequest(kind: SOURCE_COMMIT, flags: flags | SOURCE_IF_ROOT, base: try parseHash(hash),
                               session: "mirror", name: requestID, text: Array("the import of \(dir)".utf8))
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

enum ExportContents { case mirror, buildSource, installedProgram }

// garden src export [<where>] <directory>: the tree at where, a session, a
// ref or a commit, written to the directory once the DONE says 0, as
// lang/mirror.c writes it: the directory made, every file whose bytes are
// not there already written, so that one that did not change keeps its
// time, with the directories above it; then every ".g" file under the
// directory the export did not write removed, and every directory left
// empty, names that begin with "." left alone; then <directory>/.base, the
// commit, 64 hexadecimal digits and a line feed, zeros for a session on
// nothing. An export that fails writes nothing.
func mirrorExport(_ c: Connection, at: String, dir: String, contents: ExportContents = .mirror, expected: MirrorSnapshot? = nil, tree: ([UInt8]) -> Void = { _ in },
                  out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    var files: [(path: String, bytes: [UInt8])] = []
    var seen = Set<Data>()
    var again: String? = nil
    var commit: [UInt8]? = nil
    let pinned = contents == .installedProgram
    let request = SourceRequest(kind: pinned ? SOURCE_PIN_TREE : SOURCE_EXPORT,
                                flags: contents == .buildSource ? SOURCE_EXPORT_TEXT : 0, at: at)
    let status = try sourceRequest(c, request, out: out, err: err,
                                   file: { path, bytes in
                                       if files.last?.path.utf8.elementsEqual(path.utf8) == true { // the next piece of a long file
                                           files[files.count - 1].bytes += bytes
                                           return
                                       }
                                       if !seen.insert(Data(path.utf8)).inserted { again = again ?? path }
                                       files.append((path, Array(bytes)))
                                   },
                                   base: { record in
                                       commit = Array(record.prefix(32))
                                       if contents == .buildSource { tree(Array(record.suffix(32))) }
                                   })
    if status != 0 { return status }
    if let path = again { throw Failure("the export of \(at) sent \(path) twice, apart") }
    if !pinned && commit == nil { throw Failure("the export of \(at) ended without its BASE") }
    if expected == nil && mkdir(dir, 0o777) != 0 && errno != EEXIST {
        throw Failure("cannot make the directory \(dir)")
    }
    let fd = try lockMirror(dir, O_EXLOCK)
    defer { close(fd) }
    if let expected, try MirrorSnapshot(dir, locked: fd) != expected {
        throw Failure("\(dir) changed during import; local files were kept. Retry the import.")
    }
    let r = try mirrorWrite(fd, files, pinned ? nil : commit)
    guard !pinned, let b = commit else { return 0 }
    let hash = hashHex(b[0..<32])
    let revision = b.contains { $0 != 0 } ? "the commit \(hash)" : "a session on nothing"
    let source = at == hash ? revision : "\(at), \(revision)"
    out(Array("garden: \(dir) is the tree of \(source): \(files.count) files, \(r.written) written, \(r.removed) removed\n".utf8))
    return 0
}

// The files and .base into the directory, as mirrorExport says: how many
// files were written and how many removed.
func mirrorWrite(_ root: Int32, _ files: [(path: String, bytes: [UInt8])], _ base: [UInt8]?) throws -> (written: Int, removed: Int) {
    let (targets, caseSensitive) = try resourceMirrorTargets(files.map { $0.path }, in: root)
    let tx = files.contains { !isGSource($0.path) } ? ResourceMirror(root) : nil

    // Plain G mirrors retain their existing link-following write semantics.
    func write(_ path: String, _ bytes: [UInt8]) throws -> Bool {
        if let tx { return try tx.write(path, bytes) }
        if let old = try? mirrorRead(root, path, follow: true), old == bytes { return false }
        for i in path.utf8.indices where path.utf8[i] == 47 {
            let parent = String(decoding: path.utf8[..<i], as: UTF8.self)
            if mkdirat(root, parent, 0o777) != 0 && errno != EEXIST {
                throw Failure("cannot make the directory " + parent)
            }
        }
        let fd = openat(root, path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw Failure("cannot write " + path) }
        let ok = writeAll(fd, bytes, bytes.count)
        guard close(fd) == 0, ok else { throw Failure("cannot write " + path) }
        return true
    }

    var dirs = [""]
    do {
        var kept = [String: String]()
        var written = 0
        for (f, target) in zip(files, targets) {
            kept[mirrorPathKey(f.path, caseSensitive)] = f.path
            kept[mirrorPathKey(target, caseSensitive)] = target
            if try write(target, f.bytes) { written += 1 }
        }
        var removed = 0
        var i = 0
        while i < dirs.count {
            let dir = dirs[i]
            i += 1
            let components = dir.isEmpty ? [] : try mirrorComponents(dir)
            try withMirrorDirectory(root, components[...]) { parent in
                for name in try mirrorNames(parent) {
                    let path = dir.isEmpty ? name : dir + "/" + name
                    var sb = stat()
                    guard fstatat(parent, name, &sb, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                    if sb.st_mode & S_IFMT == S_IFDIR {
                        dirs.append(path)
                    } else if sb.st_mode & S_IFMT == S_IFREG {
                        if let target = kept[mirrorPathKey(path, caseSensitive)] {
                            if let tx, !isGSource(target), !path.utf8.elementsEqual(target.utf8) {
                                try tx.restoreSpelling(path, target)
                            }
                        } else if isGSource(name) {
                            if let tx { try tx.remove(path) }
                            else if unlinkat(parent, name, 0) != 0 { throw Failure("cannot remove " + path) }
                            removed += 1
                        }
                    }
                }
            }
        }
        if let base { _ = try write(".base", Array(hashHex(base[0..<32]).utf8) + [10]) }
        tx?.commit()
        for d in dirs.dropFirst().reversed() { pruneMirrorDirectory(root, d) }
        return (written, removed)
    } catch {
        try tx?.rollback()
        throw error
    }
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
    return !b.isEmpty && b.count <= 64 && b[0] >= 97 && b[0] <= 122 && b.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 95 }
}

private func isGSource(_ path: String) -> Bool {
    path.utf8.suffix(2).elementsEqual(".g".utf8)
}

private func mirrorPathKey(_ path: String, _ caseSensitive: Bool) -> String {
    caseSensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
}

// Garden paths compare bytes. Refuse an export or import that would assign
// two Garden files to one spelling on the selected Mac volume.
private func resourceMirrorTargets(_ paths: [String], in root: Int32) throws -> (paths: [String], caseSensitive: Bool) {
    let hasResources = paths.contains { !isGSource($0) }
    let sensitivity = fpathconf(root, _PC_CASE_SENSITIVE)
    guard sensitivity >= 0 else { throw Failure("cannot determine mirror filename comparison") }
    let sensitive = sensitivity != 0
    func physicalPath(_ fd: Int32) throws -> String {
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &bytes) == 0 else { throw Failure("cannot resolve mirror directory entry") }
        return String(cString: bytes)
    }
    // Namespace directory names and source filenames must round-trip as G.
    // An explicit symlink has its own spelling, independent of its target.
    func checkSpelling(_ path: String) throws {
        guard !sensitive else { return }
        let parts = try mirrorComponents(path)
        let names = isGSource(path) ? parts[...] : parts.dropLast()
        for i in names.indices {
            let prefix = names[...i].joined(separator: "/")
            let fd = openat(root, prefix, O_EVTONLY | O_SYMLINK | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { return }
            guard fd >= 0 else { throw Failure("cannot inspect mirror spelling: " + prefix) }
            defer { close(fd) }
            let actual = try physicalPath(fd).utf8.split(separator: 47).last
            guard actual?.elementsEqual(names[i].utf8) == true else {
                throw Failure("existing mirror entry has a different spelling: " + prefix)
            }
        }
    }
    // Resolve existing G links against the locked directory. New namespace
    // files may have a missing suffix; only the existing prefix needs resolving.
    func sourceTarget(_ path: String) throws -> String {
        let parts = path.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
        for n in (1...parts.count).reversed() {
            let prefix = parts.prefix(n).joined(separator: "/")
            let fd = openat(root, prefix, O_EVTONLY | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { continue }
            guard fd >= 0 else { throw Failure("cannot resolve G source: " + path) }
            defer { close(fd) }
            let base = try physicalPath(root)
            let parent = base == "/" ? base : base + "/"
            let resolved = try physicalPath(fd)
            guard resolved.utf8.starts(with: parent.utf8) else { throw Failure("G source link leaves the resource mirror: " + path) }
            let relative = String(decoding: resolved.utf8.dropFirst(parent.utf8.count), as: UTF8.self)
            return ([relative] + parts.dropFirst(n)).joined(separator: "/")
        }
        return path
    }
    var spellings: [String: Data] = [:]
    let targets = try paths.map { path in
        try checkSpelling(path)
        var target = path
        if hasResources && isGSource(path) {
            // G namespace discovery follows links. Use the same physical file
            // on writeback and keep the link the author placed in the mirror.
            target = try sourceTarget(path)
        }
        let key = mirrorPathKey(target, sensitive)
        guard key != ".base" else { throw Failure("resource mirror source resolves to .base: " + path) }
        let bytes = Data(path.utf8)
        if let prior = spellings.updateValue(bytes, forKey: key), prior != bytes {
            throw Failure("distinct Garden files share a mirror path on this volume: " + path)
        }
        return target
    }
    return (targets, sensitive)
}

// A resolved G symlink can name a hidden file. Each component passed to
// openat must still name just one physical directory entry.
private func mirrorComponents(_ path: String) throws -> [String] {
    let parts = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && $0.count <= 255 && !$0.contains(0)
                             && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }) else {
        throw Failure("invalid mirror path")
    }
    return parts.map { String(decoding: $0, as: UTF8.self) }
}

private func withMirrorDirectory<T>(_ root: Int32, _ parts: ArraySlice<String>, created: ((String) -> Void)? = nil,
                                    body: (Int32) throws -> T) throws -> T {
    var parent = fcntl(root, F_DUPFD_CLOEXEC, 0)
    guard parent >= 0 else { throw Failure("cannot open mirror directory") }
    defer { close(parent) }
    for i in parts.indices {
        let part = parts[i]
        if let created {
            if mkdirat(parent, part, 0o777) == 0 { created(parts[...i].joined(separator: "/")) }
            else if errno != EEXIST { throw Failure("cannot make mirror directory " + part) }
        }
        let child = openat(parent, part, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard child >= 0 else { throw Failure("cannot open asset directory " + part) }
        close(parent)
        parent = child
    }
    return try body(parent)
}

private func withMirrorParent<T>(_ root: Int32, _ path: String, created: ((String) -> Void)? = nil,
                                 body: (Int32, String) throws -> T) throws -> T {
    let parts = try mirrorComponents(path)
    return try withMirrorDirectory(root, parts.dropLast(), created: created) { try body($0, parts.last!) }
}

private func mirrorNames(_ parent: Int32) throws -> [String] {
    // readdir owns its fd and offset. Finish enumeration before renaming entries.
    let fd = openat(parent, ".", O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { throw Failure("cannot open mirror directory") }
    guard let stream = fdopendir(fd) else { close(fd); throw Failure("cannot read mirror directory") }
    defer { closedir(stream) }
    var names = [String]()
    while true {
        errno = 0
        guard let entry = readdir(stream) else {
            guard errno == 0 else { throw Failure("cannot read mirror directory") }
            return names
        }
        let bytes = withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(Int(entry.pointee.d_namlen))) }
        if bytes.first != 46, let name = String(bytes: bytes, encoding: .utf8) { names.append(name) }
    }
}

private func pruneMirrorDirectory(_ root: Int32, _ path: String) {
    _ = try? withMirrorParent(root, path) { parent, name in unlinkat(parent, name, AT_REMOVEDIR) }
}

private func mirrorRead(_ parent: Int32, _ path: String, follow: Bool = false) throws -> [UInt8] {
    let fd = openat(parent, path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (follow ? 0 : O_NOFOLLOW))
    guard fd >= 0 else { throw Failure("cannot open mirror file " + path) }
    defer { close(fd) }
    var sb = stat()
    guard fstat(fd, &sb) == 0, sb.st_mode & S_IFMT == S_IFREG, sb.st_size <= SOURCE_IMPORT_MAX else {
        throw Failure("invalid or oversized mirror file " + path)
    }
    var data = [UInt8](), buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n < 0 && errno == EINTR { continue }
        if n == 0 { return data }
        guard n > 0, data.count <= SOURCE_IMPORT_MAX - n else { throw Failure("cannot read mirror file " + path) }
        data += buf.prefix(n)
    }
}

// A resource export updates source, raw files and .base as one CLI operation.
// Each replacement keeps the original inode beside it until the entire export
// succeeds. This also preserves permissions on rollback and on a stale .g file.
private final class ResourceMirror {
    let root: Int32
    init(_ root: Int32) { self.root = root }

    private enum Change { case added, replaced, removed, renamed }
    private var changes: [(path: String, temp: String, kind: Change)] = []
    private var createdDirs = [String]()

    func write(_ path: String, _ bytes: [UInt8]) throws -> Bool {
        return try withMirrorParent(root, path, created: { self.createdDirs.append($0) }) { parent, name in
            if let old = try? mirrorRead(parent, name), old == bytes { return false }
            var sb = stat()
            let exists = fstatat(parent, name, &sb, AT_SYMLINK_NOFOLLOW) == 0
            if exists {
                guard sb.st_mode & S_IFMT == S_IFREG else { throw Failure("mirror path is not a regular file: " + path) }
            } else if errno != ENOENT { throw Failure("cannot inspect mirror file " + path) }
            let temp = ".garden-" + UUID().uuidString
            let fd = openat(parent, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, exists ? 0o600 : 0o666)
            guard fd >= 0 else { throw Failure("cannot stage mirror file " + path) }
            var installed = false
            defer { if !installed { unlinkat(parent, temp, 0) } }
            var ok = writeAll(fd, bytes, bytes.count)
            if ok && exists {
                let old = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                if old < 0 { ok = false }
                else {
                    var oldStat = stat(), newStat = stat()
                    ok = fstat(old, &oldStat) == 0 && fstat(fd, &newStat) == 0
                         && oldStat.st_ino == sb.st_ino && oldStat.st_dev == sb.st_dev
                    if ok && (newStat.st_uid != sb.st_uid || newStat.st_gid != sb.st_gid) {
                        ok = fchown(fd, sb.st_uid, sb.st_gid) == 0
                    }
                    ok = ok && fcopyfile(old, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0
                            && fchmod(fd, sb.st_mode & 0o777) == 0
                    close(old)
                }
            }
            guard close(fd) == 0, ok else { throw Failure("cannot stage mirror contents or permissions: " + path) }
            let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
            guard renameatx_np(parent, temp, parent, name, flags) == 0 else { throw Failure("cannot install mirror file " + path) }
            installed = true
            changes.append((path, temp, exists ? .replaced : .added))
            return true
        }
    }

    func restoreSpelling(_ path: String, _ target: String) throws {
        try withMirrorParent(root, path) { parent, name in
            // The enumerated entry and the requested raw name must be the same file
            // in this directory before applying a case-only rename.
            let bytes = target.utf8.split(separator: 47).last!
            let leaf = String(decoding: bytes, as: UTF8.self)
            var old = stat(), desired = stat()
            guard fstatat(parent, name, &old, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(parent, leaf, &desired, AT_SYMLINK_NOFOLLOW) == 0,
                  old.st_dev == desired.st_dev, old.st_ino == desired.st_ino,
                  renameat(parent, name, parent, leaf) == 0 else {
                throw Failure("cannot restore the mirror spelling of " + target)
            }
            changes.append((path, leaf, .renamed))
        }
    }

    func remove(_ path: String) throws {
        try withMirrorParent(root, path) { parent, name in
            let temp = ".garden-" + UUID().uuidString
            guard renameatx_np(parent, name, parent, temp, UInt32(RENAME_EXCL)) == 0 else {
                throw Failure("cannot remove obsolete source file " + path)
            }
            changes.append((path, temp, .removed))
        }
    }

    func rollback() throws {
        for c in changes.reversed() {
            try withMirrorParent(root, c.path) { parent, name in
                let result = c.kind == .added ? unlinkat(parent, name, 0)
                           : renameat(parent, c.temp, parent, name)
                guard result == 0 else { throw Failure("cannot restore mirror file " + c.path + " (backup " + c.temp + ")") }
            }
        }
        for d in createdDirs.reversed() { pruneMirrorDirectory(root, d) }
    }

    func commit() {
        for c in changes where c.kind == .replaced || c.kind == .removed {
            let removed = try? withMirrorParent(root, c.path) { parent, _ in unlinkat(parent, c.temp, 0) }
            if removed != 0 {
                FileHandle.standardError.write(Data(("garden: export completed; could not remove backup beside " + c.path + ": " + c.temp + "\n").utf8))
            }
        }
    }
}

// The directory's files as lang/dir.c reads a tree (tree_load and
// tree_entry): breadth first, a directory's entries in the order of their
// bytes; a name that begins with "." skipped, file or directory; links
// followed; more than 4,096 entries in one directory refused; a directory
// a namespace, which lang/tree.c's tree_ns holds to a lower word with no
// capital, at most 64 bytes, at most 8 deep and, in the root, not prelude,
// refused when it is not, files or no files; a name that does not end in
// ".g" skipped, and one that does refused when it is a link to nothing or
// not a regular file. The source cell holds each file's namespace to the same
// as it reads the text.
func mirrorFiles(_ dir: String, _ rootFD: Int32) throws -> (text: [UInt8], count: Int, hasAssets: Bool) {
    var found: [(path: String, size: Int)] = []
    var queue: [(rel: String, depth: Int)] = [("", 0)] // depth: of the namespace the directory is, the root's 0
    var i = 0
    while i < queue.count { // bounded: every directory is at most 8 deep
        let (rel, depth) = queue[i]
        i += 1
        let full = rel.isEmpty ? dir : dir + "/" + rel
        guard let all = try? FileManager.default.contentsOfDirectory(atPath: full) else { throw Failure("cannot open the directory \(full)") }
        let names = all.filter { $0.utf8.first != 46 }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        if names.count > 4096 { throw Failure("\(full): more than 4096 entries") }
        for name in names {
            let path = full + "/" + name
            let relPath = rel.isEmpty ? name : rel + "/" + name
            let named = isGSource(name)
            var sb = stat()
            if stat(path, &sb) != 0 {
                if !named { continue } // a link to nothing that is no namespace's
                throw Failure("cannot stat \(path)")
            }
            if sb.st_mode & S_IFMT == S_IFDIR {
                if !lowerWord(name) { throw Failure("\(path): a namespace is a lower word with no capital, of at most 64 bytes") }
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
    // The language frontend discovers declarations, including contextual
    // identifiers and strings with escapes. Transfer only their asset paths.
    if Data(text).range(of: Data("resource".utf8)) == nil { return (text, found.count, false) }
    let root = URL(fileURLWithPath: dir).standardizedFileURL.path
    let hexPaths = try commandLines(bundle + "/Contents/MacOS/lang", ["assets",root], in:root,said:"lang assets")
    var owned = Set<Data>()
    var resourceNames = [String]()
    for hex in hexPaths {
        let h = Array(hex.utf8)
        var path = [UInt8]()
        guard h.count % 2 == 0 else { throw Failure("invalid asset path from lang") }
        for i in stride(from:0,to:h.count,by:2) {
            guard let b = UInt8(String(decoding:h[i..<i+2],as:UTF8.self),radix:16) else { throw Failure("invalid asset path from lang") }
            path.append(b)
        }
        guard let name = sourceFilePath(path[...],asset:true) else { throw Failure("unsupported mirror asset path") }
        if !owned.insert(Data(path)).inserted { continue }
        resourceNames.append(name)
        let data = try withMirrorParent(rootFD, name) { try mirrorRead($0, $1) }
        guard text.count + entry(path.count,data.count) <= SOURCE_IMPORT_MAX else { throw tooLarge(text.count + entry(path.count,data.count)) }
        text += le32(UInt32(path.count) | 0x8000_0000) + le32(UInt32(data.count)) + path + data
        text += [UInt8](repeating:0,count:(8-(path.count+data.count)%8)%8)
    }
    _ = try resourceMirrorTargets(found.map { $0.path } + resourceNames, in: rootFD)
    return (text, found.count + owned.count, !owned.isEmpty)
}
