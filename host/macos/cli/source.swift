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

// Operations shared with garden_src. Only the CLI may select arbitrary
// local files as inputs to derive.
let sourceForms: [(op: String, words: String)] = [
    ("open", "<ref> <session>"), ("sessions", ""), ("abort", "<session>"),
    ("put", "<session> <namespace> [after <name>]"), ("replace-all", "<session> <namespace>"),
    ("delete", "<session> <name>"), ("move", "<session> <name> <name>"), ("place", "<session> <name> [after <name>]"),
    ("commit", "<session> <message> [<author>]"), ("merge", "<ref> <where> [<session>]"), ("conflicts", "<session>"),
    ("show", "<where> <name> [<columns>]"), ("list", "<where> [<namespace>] | --pin <hash> <namespace>"), ("find", "<where> <name> [--refs]"), ("check", "<where>"),
    ("hash", "<where> [<name>]"), ("log", "<where>"), ("diff", "<where> <where>"),
    ("build", "<program> [<where>]"), ("runtime", "[<where>]"), ("import", "[<session>] <directory>"), ("export", "[<where>] <directory>"),
    ("publish", "<source-hash> [--export-public]"), ("add", "<source-hash>"), ("status", "<source-hash>"),
    ("drop", "<source-hash>"), ("collect", ""),
]

let cliSourceForms = sourceForms + [(op: "derive", words: "<name> <directory> [--revision <hash>] <file>...")]

func sourceForm(_ op: String) -> String {
    let words = cliSourceForms.first(where: { $0.op == op })?.words ?? ""
    return "garden src \(op)" + (words.isEmpty ? "" : " " + words) + (op == "put" || op == "replace-all" ? " < input" : "")
}

// What put and replace-all do to a namespace's other definitions, which
// garden src's usage and garden_src's description both say.
let sourceWrites = "put adds definitions and changes existing ones in place, deleting nothing: "
    + "it is how to change one definition. replace-all makes the namespace's comment, entries and order "
    + "exactly what it is given and deletes every definition not given, naming them on a line \"deleted: a, b\"."

let sourceUsage = "usage: garden src [-n <name>] <operation> [words], one of:\n"
    + cliSourceForms.map { "  " + sourceForm($0.op) }.joined(separator: "\n") + "\n" + sourceWrites

struct MirrorSnapshot: Equatable {
    let base: [UInt8]?
    let text: [UInt8]
    let count: Int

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
        base = try mirrorBase(fd, dir)
        (text, count) = try mirrorFiles(fd, dir)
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
    case derive(request: SourceRequest, files: [UInt8])
    case sessionImport(session: String, files: [UInt8])
    case mirrorImport(dir: String, snapshot: MirrorSnapshot)
    case mirrorExport(at: String, dir: String)

    // Send BUILD first so the port can answer BUSY without queuing a PING.
    var isBuild: Bool {
        if case .request(let q) = self { return q.kind == SOURCE_BUILD }
        return false
    }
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
    case "runtime" where w.count <= 1:
        return .request(SourceRequest(kind: SOURCE_BUILD, flags: SOURCE_RUNTIME, at: w.first ?? "main"))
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
    case "list" where w.count == 3 && w[0] == "--pin":
        return .request(SourceRequest(kind: SOURCE_LIST, flags: SOURCE_BASE, base: try parseHash(w[1]), name: w[2]))
    case "list" where w.count == 1 || w.count == 2: return .request(SourceRequest(kind: SOURCE_LIST, at: w[0], name: w.count == 2 ? w[1] : ""))
    case "find" where w.count == 2 || (w.count == 3 && w[2] == "--refs"):
        return .request(SourceRequest(kind: SOURCE_FIND, flags: w.count == 3 ? SOURCE_REFS : 0, at: w[0], name: w[1]))
    case "check" where w.count == 1: return .request(SourceRequest(kind: SOURCE_CHECK, at: w[0]))
    case "hash" where w.count == 1 || w.count == 2: return .request(SourceRequest(kind: SOURCE_HASH, at: w[0], name: w.count == 2 ? w[1] : ""))
    case "log" where w.count == 1: return .request(SourceRequest(kind: SOURCE_LOG, at: w[0]))
    case "diff" where w.count == 2: return .request(SourceRequest(kind: SOURCE_DIFF, at: w[0], other: w[1]))
    case "derive" where w.count >= 3:
        let pinned = w[2] == "--revision"
        guard !pinned || w.count >= 5 else { throw Failure("expected revision hash and files") }
        let files = try directoryInputs(w[1], w.dropFirst(pinned ? 4 : 2))
        let revision = Array(SHA256.hash(data: files))
        if pinned, try parseHash(w[3]) != revision { throw Failure("directory revision mismatch") }
        return .derive(request: SourceRequest(kind: SOURCE_DERIVE, base: revision, name: w[0]), files: files)
    case "import" where w.count == 2:
        guard !w[0].isEmpty && w[0] != "mirror" else { throw Failure("choose a session other than mirror") }
        let fd = try lockMirror(w[1], O_SHLOCK)
        defer { close(fd) }
        let files = try mirrorFiles(fd, w[1])
        guard files.count > 0 else { throw Failure("no .g files in " + w[1]) }
        return .sessionImport(session: w[0], files: files.text)
    case "import" where w.count == 1:
        let fd = try lockMirror(w[0], O_SHLOCK)
        defer { close(fd) }
        let snapshot = try MirrorSnapshot(w[0], locked: fd)
        return .mirrorImport(dir: w[0], snapshot: snapshot)
    case "export" where w.count == 1 || w.count == 2: return .mirrorExport(at: w.count == 2 ? w[0] : "main", dir: w[w.count - 1])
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
        if q.flags & SOURCE_RUNTIME != 0 {
            let status = try sourceRequest(c, q, out: out, err: err)
            if status == SYS_E_BUSY { throw Failure("a source build is already in progress") }
            return status
        }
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
    case .derive(let q, let files):
        return try sourceRequestText(c, q, files, out: out, err: err)
    case .sessionImport(let session, let files):
        return try sessionImport(c, session: session, files: files, out: out, err: err)
    case .mirrorImport(let dir, let snapshot):
        return try mirrorImport(c, dir: dir, snapshot: snapshot, out: out, err: err)
    case .mirrorExport(let at, let dir): return try mirrorExport(c, at: at, dir: dir, out: out, err: err)
    }
}

// A request whose text may be more than one record holds after it, an
// import's files: the text whole when it fits, else in pieces with
// SOURCE_CHUNK, each a struct source_import_chunk (offset, total, the
// SHA-256 of all the bytes) and its bytes, every piece but the last
// answered SOURCE_CONTINUE. The status of the last piece sent.
func sourceRequestText(_ c: Connection, _ q: SourceRequest, _ text: [UInt8],
                       out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    var request = q
    if text.count <= SOURCE_TEXT_MAX {
        request.text = text
        return try sourceRequest(c, request, out: out, err: err)
    }
    if text.count > Int(UInt32.max) { throw Failure("\(text.count) bytes, more than a piece's 32-bit total counts") }
    request.flags |= SOURCE_CHUNK
    let digest = Array(SHA256.hash(data: Data(text)))
    let headerSize = 8 + digest.count
    var offset = 0
    var status: Int64 = 0
    while offset < text.count {
        let end = min(text.count, offset + SOURCE_TEXT_MAX - headerSize)
        request.text = le32(UInt32(offset)) + le32(UInt32(text.count)) + digest + text[offset..<end]
        status = try sourceRequest(c, request, out: out, err: err)
        if end < text.count && status != SOURCE_CONTINUE {
            if status == 0 { throw Failure("the source cell finished an incomplete transfer") }
            return status
        }
        offset = end
    }
    return status
}

// ---- Blobs (docs/lang.md, "Blobs") -------------------------------------------

// The Blob ID of bytes with this length and SHA-256, base58: the SHA-256 of
// the 64-byte descriptor of a public blob, both its times zero (docs/file_system.md).
func blobID(length: Int, sha256: [UInt8]) -> String {
    hashBase58(Array(SHA256.hash(data: Data(Array("GRDNBLB1".utf8) + le64(UInt64(length)) + le64(0) + le64(0) + sha256))))
}

// garden blob put: total bytes, which read hands over in order (at most as
// many as it is asked for, none only at their end), kept in the instance as
// a public blob, and their Blob ID in base58, which a blob constant names.
// The bytes go a piece a request (struct source_blob_part: offset, total and
// a number picked here for this put, then the bytes), hashed as they go, so
// a file is read once and never held whole; the id the instance answers is
// checked against that hash.
func blobPut(_ c: Connection, total: Int, read: (Int) throws -> Data) throws -> String {
    var hash = SHA256()
    var out: [UInt8] = [], err: [UInt8] = []
    var offset = 0
    var status: Int64 = 0
    let put = UInt64.random(in: 1...UInt64.max)
    repeat { // a blob of no bytes is one piece with none
        var piece = Data()
        let want = min(total - offset, SOURCE_TEXT_MAX - 24)
        while piece.count < want {
            let more = try read(want - piece.count)
            if more.isEmpty { throw Failure("the file ended at byte \(offset + piece.count) of the \(total) it had: it changed under the put") }
            piece.append(more)
        }
        hash.update(data: piece)
        var q = SourceRequest(kind: SOURCE_BLOB_PUT)
        q.text = le64(UInt64(offset)) + le64(UInt64(total)) + le64(put) + piece
        status = try sourceRequest(c, q, out: { out += $0 }, err: { err += $0 })
        offset += piece.count
        if offset < total && status == 0 { throw Failure("the source cell finished an incomplete put") }
    } while offset < total && status == SOURCE_CONTINUE
    try blobStatus(c, "put", status, err)
    let id = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let sent = blobID(length: total, sha256: Array(hash.finalize()))
    if id != sent { throw Failure("the instance kept a blob \(id.isEmpty ? "with no id" : id), and the bytes sent make \(sent)") }
    return id
}

// A file's bytes put (blobPut). Standard input, named -, and what is not a
// regular file, a pipe, are read whole first for their length. The id and
// the count of bytes.
func blobPutFile(_ c: Connection, _ path: String) throws -> (id: String, bytes: Int) {
    func failed(_ error: Error) -> Failure { Failure("\(path): cannot read the file: \(error.localizedDescription)") }
    let file: FileHandle
    if path == "-" { file = FileHandle.standardInput }
    else if let opened = FileHandle(forReadingAtPath: path) { file = opened }
    else { throw Failure("\(path): cannot read the file") }
    defer { if path != "-" { try? file.close() } }
    var info = stat()
    if path != "-", fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
        let total = Int(info.st_size)
        return (try blobPut(c, total: total) { n in
            do { return try file.read(upToCount: n) ?? Data() } catch { throw failed(error) }
        }, total)
    }
    let data: Data
    do { data = try file.readToEnd() ?? Data() } catch { throw failed(error) }
    var at = 0
    let id = try blobPut(c, total: data.count) { n in
        defer { at += n }
        return data.subdata(in: at..<min(data.count, at + n))
    }
    return (id, data.count)
}

// garden blob read: the bytes of the public blob id names, base58, handed
// to write in order. How many there were. Each request asks for the bytes
// from an offset and is answered with at most SOURCE_BLOB_RANGE of them,
// fewer only at the blob's end, so write sets the pace and nothing is held
// whole. The bytes are hashed as they pass, and bytes that do not make the
// id are an error, after the last.
@discardableResult
func blobRead(_ c: Connection, _ id: String, write: ([UInt8]) throws -> Void) throws -> Int {
    var hash = SHA256()
    var count = 0
    var got = 0
    var q = SourceRequest(kind: SOURCE_BLOB_READ, at: id)
    do {
        repeat {
            var err: [UInt8] = [], parts: [[UInt8]] = []
            q.text = le64(UInt64(count))
            let status = try sourceRequest(c, q, out: { parts.append($0) }, err: { err += $0 })
            try blobStatus(c, "read", status, err)
            got = 0
            for part in parts {
                hash.update(data: part)
                got += part.count
                try write(part)
            }
            count += got
        } while got == SOURCE_BLOB_RANGE
    } catch let failure as Failure where failure.lost {
        throw failure // the caller closes the socket, releasing its grant
    } catch {
        // MCP keeps this socket between calls. End an abandoned read even
        // if the broker timed out after Source had already acquired its grant.
        q.text = le64(UInt64.max)
        if (try? sourceRequest(c, q, out: { _ in }, err: { _ in })) != 0 {
            let message = (error as? Failure)?.message ?? error.localizedDescription
            throw Failure(message, lost: true)
        }
        throw error
    }
    let made = blobID(length: count, sha256: Array(hash.finalize()))
    if made != id { throw Failure("the \(count) bytes read make blob \(made), not \(id)") }
    return count
}

// A blob operation's status other than 0 thrown, with the cell's diagnostics.
func blobStatus(_ c: Connection, _ op: String, _ status: Int64, _ err: [UInt8]) throws {
    if status == 0 { return }
    if status < 0 && err.isEmpty { throw Failure(sourceRefusal(c, status)) }
    let said = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    throw Failure("the blob \(op) ended with status \(status)" + (said.isEmpty ? "" : ": " + said))
}

// ---- The mirror (docs/source.md 7) -----------------------------------------------

// What lang/graph.c's commit says when it refuses a session whose root is
// its base's: there was nothing to commit.
let nothingToCommit = "nothing to commit: the session's root is its base's"

// Read a whole tree on the draft's own base. Guard the write with the
// committed tree, so even an edit during a transfer stops the import.
func sessionImport(_ c: Connection, session: String, files: [UInt8],
                   out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    var snapshot: [UInt8] = []
    let query = SourceRequest(kind: SOURCE_SESSIONS, session: session)
    var status = try sourceRequest(c, query, out: { snapshot += $0 }, err: err)
    if status != 0 { return status == SOURCE_CHANGED ? 2 : status }
    let fields = String(decoding: snapshot, as: UTF8.self).split(whereSeparator: { $0.isWhitespace })
    guard fields.count == 4 else { throw Failure("invalid source session snapshot") }
    let ref = String(fields[0]), base = String(fields[1])
    let commit = try parseHash(base)
    guard commit.contains(where: { $0 != 0 }) else { throw Failure("\(session) needs a committed base before import") }
    var tree: [UInt8] = []
    status = try sourceRequest(c, SourceRequest(kind: SOURCE_HASH, at: base), out: { tree += $0 }, err: err)
    if status != 0 { return status }
    let root = String(decoding: tree, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard fields[2] == root && fields[3].allSatisfy({ $0 == "0" }) else {
        throw Failure("\(session) has edits or a pending merge. Open a clean session for import.")
    }
    let revision = Array(SHA256.hash(data: Data(commit + (try parseHash(root)))))
    let request = SourceRequest(kind: SOURCE_IMPORT, flags: SOURCE_IF_SESSION, base: revision, session: session, at: ref)
    var imported: [UInt8] = []
    status = try sourceRequestText(c, request, files, out: { imported += $0 }, err: err)
    if status == 0 && imported == tree { out(Array("unchanged \(base)\n".utf8)) }
    else { out(imported) }
    return status == SOURCE_CHANGED ? 2 : status
}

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
    let request = SourceRequest(kind: SOURCE_IMPORT, flags: on != nil ? SOURCE_BASE : 0, base: on ?? [], session: "mirror")
    status = try sourceRequestText(c, request, text, out: { root += $0; out($0) }, err: err)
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
func mirrorExport(_ c: Connection, at: String, dir: String, contents: ExportContents = .mirror, root: [UInt8] = [], expected: MirrorSnapshot? = nil,
                  out: ([UInt8]) -> Void, err: ([UInt8]) -> Void) throws -> Int64 {
    var files: [(path: String, bytes: [UInt8])] = []
    var seen = Set<Data>()
    var again: String? = nil
    var commit: [UInt8]? = nil
    let pinned = contents == .installedProgram
    let request = SourceRequest(kind: pinned ? SOURCE_PIN_TREE : SOURCE_EXPORT,
                                flags: (contents == .buildSource ? SOURCE_EXPORT_TEXT : 0) | (root.isEmpty ? 0 : SOURCE_IF_ROOT), base: root, at: at)
    let status = try sourceRequest(c, request, out: out, err: err,
                                   file: { path, bytes in
                                       if files.last?.path.utf8.elementsEqual(path.utf8) == true { // the next piece of a long file
                                           files[files.count - 1].bytes += bytes
                                           return
                                       }
                                       if !seen.insert(Data(path.utf8)).inserted { again = again ?? path }
                                       files.append((path, Array(bytes)))
                                   },
                                   base: { record in commit = record })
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
// files were written and how many removed. Every path stays under root;
// a link at a file's or directory's place is refused.
func mirrorWrite(_ root: Int32, _ files: [(path: String, bytes: [UInt8])], _ base: [UInt8]?,
                 beforeBaseFinalize: (() throws -> Void)? = nil) throws -> (written: Int, removed: Int) {
    // Refuse an unsafe .base before creating a namespace or changing a file.
    let baseFile: MirrorFile?
    if base != nil {
        baseFile = try mirrorOpenFile(root, ".base", ".base", missing: true)
    } else {
        baseFile = nil
    }
    defer { if let baseFile { close(baseFile.fd) } }
    let caseSensitive = try mirrorSpellings(files.map { $0.path }, in: root)
    func replace(_ parent: Int32, _ name: String, _ path: String, _ bytes: [UInt8], _ old: MirrorFile?) throws -> Bool {
        let current = try mirrorCurrentFile(parent, name, path, expected: old)
        defer { if let current { close(current.fd) } }
        let contents = try current.map { try mirrorRead($0, path) }
        if let contents, contents == bytes { return false }
        try mirrorReplace(parent, name, path, bytes, current, contents)
        return true
    }
    func write(_ path: String, _ bytes: [UInt8]) throws -> Bool {
        return try withMirrorParent(root, path, create: true) { parent, name in
            let old = try mirrorOpenFile(parent, name, path, missing: true)
            defer { if let old { close(old.fd) } }
            return try replace(parent, name, path, bytes, old)
        }
    }

    var kept = Set<String>()
    var written = 0
    for f in files {
        kept.insert(mirrorPathKey(f.path, caseSensitive))
        if try write(f.path, f.bytes) { written += 1 }
    }
    var dirs = [""]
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
                } else if sb.st_mode & S_IFMT == S_IFREG && isGSource(name) && !kept.contains(mirrorPathKey(path, caseSensitive)) {
                    if unlinkat(parent, name, 0) != 0 { throw Failure("cannot remove " + path) }
                    removed += 1
                }
            }
        }
    }
    if let base {
        try beforeBaseFinalize?()
        _ = try replace(root, ".base", ".base", Array(hashHex(base[0..<32]).utf8) + [10], baseFile)
    }
    for d in dirs.dropFirst().reversed() { pruneMirrorDirectory(root, d) }
    return (written, removed)
}

// <directory>/.base, as lang/mirror.c's read_base reads it: nil when there
// is none, else the commit, which is 64 lowercase hexadecimal digits and a
// line feed or is refused.
func mirrorBase(_ root: Int32, _ dir: String) throws -> [UInt8]? {
    guard let file = try mirrorOpenFile(root, ".base", dir + "/.base", missing: true) else { return nil }
    defer { close(file.fd) }
    let b = try mirrorRead(file, dir + "/.base")
    func digit(_ c: UInt8) -> UInt8? { c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : nil } // 0-9, a-f
    var out: [UInt8] = []
    if b.count == 65 && b[64] == 10 {
        for i in stride(from: 0, to: 64, by: 2) {
            guard let hi = digit(b[i]), let lo = digit(b[i + 1]) else { break }
            out.append(hi << 4 | lo)
        }
    }
    if out.count != 32 { throw Failure("\(dir)/.base is not a commit's 64 digits and a line feed") }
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

private func mirrorPhysicalPath(_ fd: Int32) throws -> String {
    var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &bytes) == 0 else { throw Failure("cannot resolve mirror directory entry") }
    return String(cString: bytes)
}

// Garden paths compare bytes. Refuse an export that would assign two
// Garden files to one spelling on the selected Mac volume, or one whose
// directories or file exist there spelled otherwise: whether the volume
// compares names case-sensitively.
private func mirrorSpellings(_ paths: [String], in root: Int32) throws -> Bool {
    let sensitivity = fpathconf(root, _PC_CASE_SENSITIVE)
    guard sensitivity >= 0 else { throw Failure("cannot determine mirror filename comparison") }
    let sensitive = sensitivity != 0
    // Namespace directory names and source filenames must round-trip as G.
    func checkSpelling(_ path: String) throws {
        let names = try mirrorComponents(path)
        var parent = fcntl(root, F_DUPFD_CLOEXEC, 0)
        guard parent >= 0 else { throw Failure("cannot open mirror directory") }
        defer { close(parent) }
        for i in names.indices {
            let prefix = names[...i].joined(separator: "/")
            let fd = openat(parent, names[i], O_EVTONLY | O_SYMLINK | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { return }
            guard fd >= 0 else { throw Failure("cannot inspect mirror spelling: " + prefix) }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else {
                throw Failure("existing mirror entry is a symbolic link: " + prefix)
            }
            let actual = try mirrorPhysicalPath(fd).utf8.split(separator: 47).last
            guard actual?.elementsEqual(names[i].utf8) == true else {
                throw Failure("existing mirror entry has a different spelling: " + prefix)
            }
            if i != names.index(before: names.endIndex) {
                let child = openat(parent, names[i], O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
                guard child >= 0 else { throw Failure("cannot open mirror directory " + names[i]) }
                close(parent)
                parent = child
            }
        }
    }
    var spellings: [String: Data] = [:]
    for path in paths {
        if !sensitive { try checkSpelling(path) }
        let bytes = Data(path.utf8)
        if let prior = spellings.updateValue(bytes, forKey: mirrorPathKey(path, sensitive)), prior != bytes {
            throw Failure("distinct Garden files share a mirror path on this volume: " + path)
        }
    }
    return sensitive
}

// Each component passed to openat must name just one physical directory entry.
private func mirrorComponents(_ path: String) throws -> [String] {
    let parts = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && $0.count <= 255 && !$0.contains(0)
                             && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }) else {
        throw Failure("invalid mirror path")
    }
    return parts.map { String(decoding: $0, as: UTF8.self) }
}

private func withMirrorDirectory<T>(_ root: Int32, _ parts: ArraySlice<String>, create: Bool = false,
                                    body: (Int32) throws -> T) throws -> T {
    var parent = fcntl(root, F_DUPFD_CLOEXEC, 0)
    guard parent >= 0 else { throw Failure("cannot open mirror directory") }
    defer { close(parent) }
    for i in parts.indices {
        if create && mkdirat(parent, parts[i], 0o777) != 0 && errno != EEXIST {
            throw Failure("cannot make the directory " + parts[i])
        }
        let child = openat(parent, parts[i], O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard child >= 0 else { throw Failure("cannot open mirror directory " + parts[i]) }
        close(parent)
        parent = child
    }
    return try body(parent)
}

private func withMirrorParent<T>(_ root: Int32, _ path: String, create: Bool = false,
                                 body: (Int32, String) throws -> T) throws -> T {
    let parts = try mirrorComponents(path)
    return try withMirrorDirectory(root, parts.dropLast(), create: create) { try body($0, parts.last!) }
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

private struct MirrorFile {
    let fd: Int32
    let info: stat
}

private func mirrorSameFileVersion(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode
        && a.st_nlink == b.st_nlink && a.st_uid == b.st_uid && a.st_gid == b.st_gid
        && a.st_size == b.st_size && a.st_flags == b.st_flags
        && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
        && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
}

private func mirrorOpenFile(_ parent: Int32, _ name: String, _ path: String, missing: Bool = false) throws -> MirrorFile? {
    let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 && missing && errno == ENOENT { return nil }
    guard fd >= 0 else { throw Failure("cannot open mirror file " + path) }
    var sb = stat()
    guard fstat(fd, &sb) == 0, sb.st_mode & S_IFMT == S_IFREG else {
        close(fd)
        throw Failure("invalid mirror file " + path)
    }
    return MirrorFile(fd: fd, info: sb)
}

// Reopen the name without following it and require the same presence,
// identity, contents version and access metadata observed earlier.
private func mirrorCurrentFile(_ parent: Int32, _ name: String, _ path: String,
                               expected: MirrorFile?) throws -> MirrorFile? {
    let current = try mirrorOpenFile(parent, name, path, missing: true)
    switch (expected, current) {
    case (nil, nil): return nil
    case let (expected?, current?) where mirrorSameFileVersion(expected.info, current.info): return current
    default:
        if let current { close(current.fd) }
        throw Failure("mirror file changed during export: " + path)
    }
}

private func mirrorRead(_ file: MirrorFile, _ path: String) throws -> [UInt8] {
    guard file.info.st_size >= 0, file.info.st_size <= SOURCE_IMPORT_MAX else {
        throw Failure("invalid or oversized mirror file " + path)
    }
    guard lseek(file.fd, 0, SEEK_SET) == 0 else { throw Failure("cannot read mirror file " + path) }
    var data = [UInt8](), buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(file.fd, &buf, buf.count)
        if n < 0 && errno == EINTR { continue }
        if n == 0 { break }
        guard n > 0, data.count <= SOURCE_IMPORT_MAX - n else { throw Failure("cannot read mirror file " + path) }
        data += buf.prefix(n)
    }
    var after = stat()
    guard fstat(file.fd, &after) == 0, mirrorSameFileVersion(file.info, after) else {
        throw Failure("mirror file changed while reading: " + path)
    }
    return data
}

private func mirrorRead(_ root: Int32, _ path: String) throws -> [UInt8] {
    try withMirrorParent(root, path) { parent, name in
        guard let file = try mirrorOpenFile(parent, name, path) else { throw Failure("cannot open mirror file " + path) }
        defer { close(file.fd) }
        return try mirrorRead(file, path)
    }
}

// Capture a value from an immutable directory supplied by the caller.
// Recheck the selected bytes to catch concurrent writes on a live volume.
private func directoryInputs(_ dir: String, _ selected: ArraySlice<String>) throws -> [UInt8] {
    let paths = (["bindings"] + selected).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    for (i, path) in paths.enumerated() {
        guard path.utf8.count <= SOURCE_PATH_MAX,
              i == 0 || paths[i - 1] != path,
              try mirrorComponents(path).allSatisfy({ !$0.hasPrefix(".") }) else {
            throw Failure("invalid or repeated directory input: " + path)
        }
    }
    let root = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else { throw Failure("cannot open directory " + dir) }
    defer { close(root) }
    func capture() throws -> [UInt8] {
        _ = try mirrorSpellings(paths, in: root)
        var text = [UInt8]()
        for path in paths {
            try withMirrorParent(root, path) { parent, name in
                guard let file = try mirrorOpenFile(parent, name, path) else { throw Failure("cannot open " + path) }
                defer { close(file.fd) }
                guard file.info.st_nlink == 1 else { throw Failure("linked directory input: " + path) }
                let bytes = try mirrorRead(file, path)
                let n = path.utf8.count + bytes.count
                let padding = (8 - n % 8) % 8
                guard text.count + 8 + n + padding <= SOURCE_IMPORT_MAX else {
                    throw Failure("directory inputs exceed \(SOURCE_IMPORT_MAX) bytes")
                }
                text += le32(UInt32(path.utf8.count)) + le32(UInt32(bytes.count))
                text += path.utf8
                text += bytes
                text += [UInt8](repeating: 0, count: padding)
            }
        }
        return text
    }
    let files = try capture()
    guard try capture() == files else { throw Failure("directory inputs changed during capture") }
    return files
}

func mirrorACLEntryCount(_ fd: Int32) throws -> Int {
    errno = 0
    guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
        if errno == ENOENT { return 0 }
        throw Failure("cannot inspect replacement staging ACL")
    }
    defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
    var entry: acl_entry_t?
    var which = ACL_FIRST_ENTRY
    var count = 0
    while true {
        // Darwin returns zero for an entry and EINVAL past the last one.
        if acl_get_entry(acl, which.rawValue, &entry) != 0 {
            if errno == EINVAL { return count }
            throw Failure("cannot inspect replacement staging ACL")
        }
        count += 1
        which = ACL_NEXT_ENTRY
    }
}

func withMirrorStagedFile<T>(_ parent: Int32, _ path: String, body: (Int32, Int32) throws -> T) throws -> T {
    // Inherit the directory's group. Under /private/tmp that can be wheel,
    // which the owner may inherit but cannot assign with fchown. Where an
    // ACL could grant access before we check permissions, stage privately
    // in the system's replacement directory on this volume instead.
    let stageName: String
    let stageParent: Int32
    if try mirrorACLEntryCount(parent) == 0 {
        stageParent = parent
        stageName = ".garden-stage-" + UUID().uuidString
        guard mkdirat(parent, stageName, 0o700) == 0 else { throw Failure("cannot stage " + path) }
    } else {
        let destination = URL(fileURLWithPath: try mirrorPhysicalPath(parent), isDirectory: true)
        let stageURL: URL
        do {
            stageURL = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                   appropriateFor: destination, create: true)
        } catch {
            throw Failure("cannot stage " + path)
        }
        stageName = stageURL.lastPathComponent
        stageParent = open(stageURL.deletingLastPathComponent().path, O_SEARCH | O_CLOEXEC)
        guard stageParent >= 0, !stageName.isEmpty else { throw Failure("cannot stage " + path) }
    }
    defer { if stageParent != parent { close(stageParent) } }
    let stage = openat(stageParent, stageName, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard stage >= 0 else { throw Failure("cannot stage " + path) }
    defer {
        var held = stat(), named = stat()
        if fstat(stage, &held) == 0,
           fstatat(stageParent, stageName, &named, AT_SYMLINK_NOFOLLOW) == 0,
           held.st_dev == named.st_dev, held.st_ino == named.st_ino {
            _ = unlinkat(stageParent, stageName, AT_REMOVEDIR)
        }
        close(stage)
    }
    var destinationInfo = stat(), held = stat(), named = stat()
    guard fstat(parent, &destinationInfo) == 0, fstat(stage, &held) == 0,
          fstatat(stageParent, stageName, &named, AT_SYMLINK_NOFOLLOW) == 0,
          held.st_mode & S_IFMT == S_IFDIR, held.st_uid == geteuid(), held.st_mode & 0o777 == 0o700,
          held.st_dev == destinationInfo.st_dev, held.st_dev == named.st_dev, held.st_ino == named.st_ino,
          try mirrorACLEntryCount(stage) == 0 else {
        throw Failure("cannot protect replacement staging for " + path)
    }
    let fd = openat(stage, "file", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Failure("cannot stage " + path) }
    defer {
        _ = unlinkat(stage, "file", 0)
        close(fd)
    }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600,
          try mirrorACLEntryCount(fd) == 0 else {
        throw Failure("cannot protect staged file for " + path)
    }
    return try body(stage, fd)
}

// An empty probe created under parent receives exactly the owner, group, mode
// and inherited ACL a new mirror file would receive. It never holds source
// bytes and its random dot name is ignored by mirror traversal.
private func withMirrorNewFileMetadata<T>(_ parent: Int32, _ path: String,
                                          body: (MirrorFile) throws -> T) throws -> T {
    for _ in 0..<16 {
        let name = ".garden-metadata-" + UUID().uuidString
        let fd = openat(parent, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        if fd < 0 && errno == EEXIST { continue }
        guard fd >= 0 else { throw Failure("cannot prepare metadata for " + path) }
        var held = stat(), named = stat()
        guard fstat(fd, &held) == 0, held.st_mode & S_IFMT == S_IFREG,
              fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
            close(fd)
            throw Failure("cannot prepare metadata for " + path)
        }
        let file = MirrorFile(fd: fd, info: held)
        defer {
            var current = stat()
            if fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
               current.st_dev == held.st_dev, current.st_ino == held.st_ino {
                _ = unlinkat(parent, name, 0)
            }
            close(fd)
        }
        return try body(file)
    }
    throw Failure("cannot prepare metadata for " + path)
}

private func mirrorCopyMetadata(_ source: MirrorFile, _ destination: Int32, _ path: String,
                                extendedAttributes: Bool) throws {
    var before = stat(), sourceAfter = stat(), result = stat()
    guard fstat(source.fd, &before) == 0, mirrorSameFileVersion(source.info, before),
          !extendedAttributes || fcopyfile(source.fd, destination, nil, copyfile_flags_t(COPYFILE_XATTR)) == 0,
          fchown(destination, before.st_uid, before.st_gid) == 0,
          fchmod(destination, before.st_mode & 0o7777) == 0 else {
        throw Failure("cannot preserve metadata for " + path)
    }
    // fcopyfile omits inherited entries. Install the ACL last because it can
    // deny metadata writes on the staged file.
    if let acl = acl_get_fd_np(source.fd, ACL_TYPE_EXTENDED) {
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_set_fd_np(destination, acl, ACL_TYPE_EXTENDED) == 0 else {
            throw Failure("cannot preserve metadata for " + path)
        }
    } else if errno != ENOENT {
        throw Failure("cannot inspect metadata for " + path)
    }
    guard fstat(source.fd, &sourceAfter) == 0, mirrorSameFileVersion(before, sourceAfter),
          fstat(destination, &result) == 0,
          result.st_uid == before.st_uid, result.st_gid == before.st_gid,
          (result.st_mode & 0o7777) == (before.st_mode & 0o7777) else {
        throw Failure("cannot preserve metadata for " + path)
    }
}

// A complete regular file takes name's place without opening or truncating
// name. Existing metadata comes from the no-follow descriptor after its name,
// version and contents are revalidated. New files receive ordinary 0666
// creation metadata, and RENAME_EXCL makes an absent-name conflict atomic.
private func mirrorReplace(_ parent: Int32, _ name: String, _ path: String, _ bytes: [UInt8],
                           _ old: MirrorFile?, _ oldContents: [UInt8]?) throws {
    try withMirrorStagedFile(parent, path) { stage, fd in
        guard writeAll(fd, bytes, bytes.count) else { throw Failure("cannot write " + path) }
        if let old {
            try mirrorCopyMetadata(old, fd, path, extendedAttributes: true)
        } else {
            try withMirrorNewFileMetadata(parent, path) {
                try mirrorCopyMetadata($0, fd, path, extendedAttributes: false)
            }
        }
        if let old {
            guard let oldContents else { throw Failure("cannot write " + path) }
            guard let current = try mirrorCurrentFile(parent, name, path, expected: old) else {
                throw Failure("mirror file changed during export: " + path)
            }
            defer { close(current.fd) }
            guard try mirrorRead(current, path) == oldContents else {
                throw Failure("mirror file changed during export: " + path)
            }
            guard renameat(stage, "file", parent, name) == 0 else { throw Failure("cannot write " + path) }
        } else {
            guard oldContents == nil else { throw Failure("cannot write " + path) }
            if renameatx_np(stage, "file", parent, name, UInt32(RENAME_EXCL)) != 0 {
                if errno == EEXIST { throw Failure("mirror file changed during export: " + path) }
                throw Failure("cannot write " + path)
            }
        }
    }
}

// The directory's files as lang/dir.c reads a tree (tree_load and
// tree_entry): breadth first, a directory's entries in the order of their
// bytes; a name that begins with "." skipped, file or directory; links
// refused; more than 4,096 entries in one directory refused; a directory
// a namespace, which lang/tree.c's tree_ns holds to a lower word with no
// capital, at most 64 bytes, at most 8 deep and, in the root, not prelude,
// refused when it is not, files or no files; a name that does not end in
// ".g" skipped, and one that does refused when it is not a regular file.
// The source cell holds each file's namespace to the same
// as it reads the text.
func mirrorFiles(_ root: Int32, _ dir: String) throws -> (text: [UInt8], count: Int) {
    var found: [(path: String, size: Int)] = []
    var queue: [(rel: String, depth: Int)] = [("", 0)] // depth: of the namespace the directory is, the root's 0
    var i = 0
    while i < queue.count { // bounded: every directory is at most 8 deep
        let (rel, depth) = queue[i]
        i += 1
        let full = rel.isEmpty ? dir : dir + "/" + rel
        let components = rel.isEmpty ? [] : try mirrorComponents(rel)
        try withMirrorDirectory(root, components[...]) { parent in
            let names = try mirrorNames(parent).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            if names.count > 4096 { throw Failure("\(full): more than 4096 entries") }
            for name in names {
                let path = full + "/" + name
                let relPath = rel.isEmpty ? name : rel + "/" + name
                let named = isGSource(name)
                var sb = stat()
                guard fstatat(parent, name, &sb, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if !named && errno == ENOENT { continue }
                    throw Failure("cannot stat \(path)")
                }
                if sb.st_mode & S_IFMT == S_IFLNK { throw Failure("\(path): a symbolic link is not a mirror entry") }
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
                if sb.st_size < 0 || sb.st_size > SOURCE_IMPORT_MAX { throw Failure("invalid or oversized mirror file " + path) }
                if relPath.utf8.count > SOURCE_PATH_MAX { throw Failure("\(path): a path under \(dir) longer than \(SOURCE_PATH_MAX) bytes") }
                found.append((relPath, Int(sb.st_size)))
            }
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
        let data = try mirrorRead(root, f.path)
        let p = Array(f.path.utf8)
        text += le32(UInt32(p.count)) + le32(UInt32(data.count)) + p + data
        text += [UInt8](repeating: 0, count: (8 - (p.count + data.count) % 8) % 8)
        if text.count > SOURCE_IMPORT_MAX { throw tooLarge(text.count) } // a file that grew since its stat
    }
    return (text, found.count)
}
