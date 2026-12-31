import CryptoKit
import Foundation

// A directory of the Mac as the files of a project in Garden, and back.
// The files are exactly what lies in the directory. Git's own data, links and
// anything else that is no plain file stop it before the first byte is sent
// (docs/home.md, "A directory can become a project").

struct Entry { let path: String, bytes: [UInt8] }

// What one save of a project can bring (std.fs.pack), and what a file adds.
let PACK_MAX = 16 << 20, PACK_ROW = 140, PACK_BODIES = 4096, PROJECT_FILES = 16384

func bytewise(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

// Every file under dir, in order. What an export could not write back is
// refused too.
func directoryFiles(_ dir: String) throws -> [Entry] {
    var files: [Entry] = [], entries = 0
    func walk(_ under: String) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: under.isEmpty ? dir : dir + "/" + under)
        if names.isEmpty { throw Failure("\(under.isEmpty ? dir : under): an empty folder. A project keeps only folders with files") }
        if names.count > FILES_ENTRIES { throw Failure("\(under.isEmpty ? dir : oneLine(under)): \(names.count) entries. A folder can bring \(FILES_ENTRIES)") }
        for name in names {
            let path = under.isEmpty ? name : under + "/" + name
            var s = stat()
            guard lstat(dir + "/" + path, &s) == 0 else { throw Failure("\(oneLine(path)): \(String(cString: strerror(errno)))") }
            entries += 1
            if name == ".git" { throw Failure("\(oneLine(path)): Git's own data. Give a directory with only the files of one commit") }
            if path.utf8.count > THREAD_PATH_MAX - 65 || name.utf8.count > 255 || name.utf8.contains(where: { $0 < 32 || $0 == 127 }) {
                throw Failure("\(oneLine(path)): a name that a project cannot keep")
            }
            switch s.st_mode & S_IFMT {
            case S_IFDIR: try walk(path)
            case S_IFREG:
                if s.st_size > THREAD_FILE_MAX { throw Failure("\(oneLine(path)): \(s.st_size) bytes. A file can bring \(THREAD_FILE_MAX)") }
                guard let data = FileManager.default.contents(atPath: dir + "/" + path), data.count == s.st_size else { throw Failure("\(oneLine(path)): could not be read whole") }
                files.append(Entry(path: path, bytes: Array(data)))
            default: throw Failure("\(oneLine(path)): a link or a special file. A project keeps plain files")
            }
        }
    }
    try walk("")
    if entries >= PROJECT_FILES { throw Failure("\(entries) files and folders: a project keeps fewer than \(PROJECT_FILES)") }
    return files.sorted { bytewise($0.path, $1.path) }
}

// The saves that bring the files: each entry at the top is one, so its place
// is there whole or not at all.
struct Pack { let place: String, bytes: [UInt8] }

func packs(_ files: [Entry]) throws -> [Pack] {
    var out: [Pack] = [], at = 0
    while at < files.count {
        let top = String(files[at].path.split(separator: "/", maxSplits: 1)[0])
        var bytes: [UInt8] = [], packed = 0, folders = Set<String>(), count = 0
        while at < files.count, files[at].path == top || files[at].path.hasPrefix(top + "/") {
            let path = Array(files[at].path.utf8.dropFirst(top.utf8.count + 1)), body = files[at].bytes
            bytes += le32(UInt32(path.count)) + le32(UInt32(body.count)) + path + body
            bytes += [UInt8](repeating: 0, count: (8 - bytes.count % 8) % 8)
            var folder = files[at].path[...]
            while let slash = folder.lastIndex(of: "/") {
                folder = folder[..<slash]
                if folders.insert(String(folder)).inserted { packed += PACK_ROW + 255 }
            }
            packed += PACK_ROW + 255 + body.count
            count += 1
            at += 1
        }
        if packed > PACK_MAX || bytes.count > PACK_MAX || count > PACK_BODIES {
            throw Failure("\(oneLine(top)): \(count) files of \(bytes.count) bytes. One folder at the top can bring \(PACK_BODIES) files and \(PACK_MAX >> 20) MiB")
        }
        out.append(Pack(place: top, bytes: bytes))
    }
    return out
}

// One request about a project that has no conversation yet. It gives nil when
// the project is busy, as when its cell is still starting.
func projectRequest(_ c: Connection, _ op: UInt32, path: String, offset: Int = 0, size: Int = 0, begun: [UInt8] = [UInt8](repeating: 0, count: 24),
                    digest: [UInt8] = [UInt8](repeating: 0, count: 32), piece: ArraySlice<UInt8> = []) throws -> [[UInt8]]? {
    let r = try threadFilesResult(c, 0, op, path: path, offset: offset, size: size, revision: begun, digest: digest, piece: piece)
    if r.result == -310 { return nil }
    if r.result >= 0 { return r.files }
    let why = r.result == -305 ? "it has files already. A directory becomes a project of its own"
        : r.result == -304 ? "another import into this project began, or something was saved in it. Nothing of this one is shown"
        : r.result == -309 && op == FILES_BEGIN ? "Home cannot make a project with that name, or holds as many as it can"
        : filesRefusals[r.result] ?? "refused (\(r.result))"
    throw Failure("\(oneLine(path)): \(why)")
}

// A busy project is asked again, from the start of what is being sent.
func untilTaken<T>(_ name: String, _ ask: () throws -> T?) throws -> T {
    let until = Date().addingTimeInterval(30)
    while true {
        if let r = try ask() { return r }
        if Date() >= until { throw Failure("\(oneLine(name)): \(filesRefusals[-310]!)") }
        usleep(100_000)
    }
}

func projectImport(_ c: Connection, name: String, dir: String) throws -> (files: Int, bytes: Int, revision: String) {
    let files = try directoryFiles(dir)
    let all = try packs(files)
    guard let first = try untilTaken(name, { try projectRequest(c, FILES_BEGIN, path: name) }).first, first.count >= 24 else {
        throw Failure("\(oneLine(name)): Home did not begin the import")
    }
    let begun = Array(first[..<24])
    for p in all {
        let digest = Array(SHA256.hash(data: p.bytes)), path = name + "/" + p.place
        try untilTaken(path) { () -> Void? in
            for offset in stride(from: 0, to: p.bytes.count, by: THREAD_PIECE_MAX) {
                let piece = p.bytes[offset..<min(offset + THREAD_PIECE_MAX, p.bytes.count)]
                if try projectRequest(c, FILES_PACK, path: path, offset: offset, size: p.bytes.count, begun: begun, digest: digest, piece: piece) == nil { return nil }
            }
            return ()
        }
    }
    let said = try untilTaken(name) { try projectRequest(c, FILES_PUBLISH, path: name, begun: begun) }
    guard let revision = said.first, revision.count == 72 else { throw Failure("\(oneLine(name)): Home did not say the revision") }
    return (files.count, files.reduce(0) { $0 + $1.bytes.count }, hashBase58(Array(revision[40...])))
}

// Every file of the branch at one revision, or at what it shows now. The
// directory appears whole or not at all.
func threadExport(_ c: Connection, thread: UInt32, dir: String, revision: String?) throws -> (files: Int, revision: String) {
    func branch(_ op: UInt32, _ path: String, _ digest: [UInt8]) throws -> [[UInt8]] {
        let r = try threadFilesResult(c, thread, op, path: path, digest: digest)
        if r.result >= 0 { return r.files }
        let why = r.result == -306 ? "devices saved this branch while they were apart, and no revision holds it all yet. It has one after the next save" : filesRefusals[r.result] ?? "refused (\(r.result))"
        throw Failure(path.isEmpty ? "thread \(thread): \(why)" : "\(oneLine(path)): \(why)")
    }
    let at: [UInt8]
    if let revision {
        guard let digest = bootSourceHash(revision).flatMap({ try? parseHash($0) }) else { throw Failure("\(oneLine(revision)): not a revision's hash") }
        at = digest
    } else {
        guard let said = try branch(FILES_REVISION, "", [UInt8](repeating: 0, count: 32)).first, said.count == 72 else { throw Failure("Home did not say the revision") }
        at = Array(said[40...])
    }
    if FileManager.default.fileExists(atPath: dir) { throw Failure("\(dir) exists") }
    let stage = dir + ".partial-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: false)
    var done = false, count = 0
    defer { if !done { try? FileManager.default.removeItem(atPath: stage) } }
    func folder(_ under: String) throws {
        for f in try branch(FILES_LIST, under, at) {
            let name = String(decoding: f[40...], as: UTF8.self), path = under.isEmpty ? name : under + "/" + name
            if name.isEmpty || name == "." || name == ".." || name.contains("/") || Array(name.utf8) != Array(f[40...]) { throw Failure("\(oneLine(path)): a name that a directory cannot have") }
            if u32(f[32..<36]) == 2 { throw Failure("\(oneLine(path)): a file with files under it, which a directory cannot have") }
            if u32(f[32..<36]) == 1 {
                try FileManager.default.createDirectory(atPath: stage + "/" + path, withIntermediateDirectories: false)
                try folder(path)
                rmdir(stage + "/" + path) // Only an empty one goes.
                continue
            }
            let (files, size) = try threadFilesRequest(c, thread, FILES_READ, path: path, digest: at)
            let bytes = files.flatMap { $0[40...] }
            guard Int64(bytes.count) == size else { throw Failure("\(oneLine(path)): the file did not arrive whole") }
            let fd = open(stage + "/" + path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw Failure("\(oneLine(path)): \(String(cString: strerror(errno)))") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: Data(bytes))
            try file.close()
            count += 1
        }
    }
    try folder("")
    guard renamex_np(stage, dir, UInt32(RENAME_EXCL)) == 0 else { throw Failure("\(dir): \(String(cString: strerror(errno)))") }
    done = true
    return (count, hashBase58(at))
}

let projectUsage = "usage: garden project [-n <name>] [--] import <project> <directory>"

func projectCommand(_ instance: Instance) throws {
    guard rest.count == 3, rest[0] == "import" else { throw Failure(projectUsage) }
    try withConnection(instance) { c in
        let r = try projectImport(c, name: rest[1], dir: rest[2])
        say("garden: project \(oneLine(rest[1])): \(r.files) files, \(r.bytes) bytes, revision \(r.revision)")
    }
}
