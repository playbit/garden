// host/macos/cli/fs.swift: a file of the Mac's put into an instance's
// filesystem, sys.fs, as a sealed blob (cell/agent.h, AGENT_FS_OPEN;
// docs/m6.md 3, "Files"): garden fs put and garden_fs_put. The gateway
// writes it through a session of its own and seals it with zero content
// times, so that its Blob ID depends on its bytes alone and every instance
// that puts the same file has it under the same ID. The file is read and
// hashed here as it goes, and the put is refused unless what the instance
// sealed is that hash and that length.
import CryptoKit
import Foundation

let AGENT_FS_OPEN: UInt32 = 35, AGENT_FS_WRITE: UInt32 = 36, AGENT_FS_CLOSE: UInt32 = 37
let AGENT_FS_SEALED: UInt32 = 127
let FS_PATH_MAX = 2048 // AGENT_FS_PATH_MAX
// std.fs.Status (src/std/fs.g), a DONE's result above 0.
let fsStatusNames = ["Ok", "Missing", "Invalid", "Conflict", "Full", "Stale", "Denied", "Damaged", "Offline", "Occupied",
                     "Unavailable", "Busy", "End", "Cycle", "CrossFilesystem", "AliasLoop", "DanglingAlias"]
// WRITEs sent before the first one's DONE: the reading and hashing here go
// on while the guest takes them, inside vzrun's queue of 16 a client.
let fsWritesAhead = 4
// What a CLOSE may take: sys.fs hashes the whole file before it seals it,
// and vzrun gives the turn as long (host/macos/agentport.swift).
let fsSealSeconds = 3600

struct FsPutResult {
    let path: String
    let bytes: UInt64
    let file: Int64 // its File ID
    let blob: String // the Blob ID, 64 hexadecimal digits
    let sha256: String // the payload's, the file's
    let writeUs: UInt64 // the OPEN to the last WRITE's DONE
    let sealUs: UInt64 // the CLOSE to its DONE
    var lines: [String] {
        let mb = { (us: UInt64) in us == 0 ? "-" : String(bytes / max(us, 1)) }
        return ["put \(bytes) bytes as \(path) in \(writeUs / 1000) ms, \(mb(writeUs)) MB/s; sealed in \(sealUs / 1000) ms, \(mb(sealUs)) MB/s",
                "blob \(blob) (file \(file), zero times)",
                "sha256 \(sha256), the file's"]
    }
}

func fsRefusal(_ c: Connection, _ what: String, _ result: Int64) -> Failure {
    if result > 0 && result < fsStatusNames.count {
        let why = result == 9 ? ": a file is there already" : result == 4 ? ": the store or the filesystem is full, or the boot gave no fsids= for a new file" : ""
        return Failure("\(what) was refused by the filesystem of \(c.instance.name): \(fsStatusNames[Int(result)])\(why)")
    }
    if result == SYS_E_INVALID { return Failure("\(what) was refused (-1): \(c.instance.name) has no fs= on its line, or no put was open") }
    if result == -8 { return Failure("\(what) failed: sys.fs of \(c.instance.name) ended (-8)") }
    return Failure("\(what) was refused: \(result)")
}

// The file at path, read in records of AGENT_RECORD_MAX bytes, a few ahead
// of their DONEs; progress, when given, hears the bytes done, the total and
// the microseconds since the OPEN after each GiB.
func fsPut(_ c: Connection, file: String, path: String, progress: ((UInt64, UInt64, UInt64) -> Void)? = nil) throws -> FsPutResult {
    let target = Array(path.utf8)
    if target.isEmpty || target.count > FS_PATH_MAX || target.contains(0) {
        throw Failure("\(path): a path in the filesystem is 1 to \(FS_PATH_MAX) bytes, components between slashes")
    }
    let fd = open(file, O_RDONLY)
    if fd < 0 { throw Failure("\(file): \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    var st = stat()
    if fstat(fd, &st) != 0 || st.st_mode & S_IFMT != S_IFREG { throw Failure("\(file): not a file") }
    let total = UInt64(st.st_size)
    let start = DispatchTime.now().uptimeNanoseconds
    let opened = try fsDone(c, AGENT_FS_OPEN, target, timeoutMs: 10_000)
    if opened != 0 { throw fsRefusal(c, "the put of \(path)", opened) }
    var hasher = SHA256()
    var sent: UInt64 = 0
    var answered: UInt64 = 0
    var ahead = 0
    var refusal: Int64 = 0
    var buffer = [UInt8](repeating: 0, count: AGENT_RECORD_MAX)
    var nextReport: UInt64 = 1 << 30
    while sent < total || ahead > 0 {
        if sent < total && ahead < fsWritesAhead && refusal == 0 {
            let want = Int(min(UInt64(AGENT_RECORD_MAX), total - sent))
            var got = 0
            while got < want {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, want - got) }
                if n <= 0 { throw Failure("\(file): read \(n < 0 ? String(cString: strerror(errno)) : "ended") at \(sent + UInt64(got)) of \(total) bytes") }
                got += n
            }
            let chunk = Array(buffer[0..<got])
            chunk.withUnsafeBytes { hasher.update(bufferPointer: $0) }
            try sendRecord(c, AGENT_FS_WRITE, chunk)
            sent += UInt64(got)
            ahead += 1
            continue
        }
        if refusal != 0 && ahead == 0 { break }
        let r = try fsDone(c, AGENT_FS_WRITE, nil, timeoutMs: 30_000)
        ahead -= 1
        if r != 0 && refusal == 0 { refusal = r } // the put ended; the WRITEs after it are refused too
        if refusal == 0 {
            answered += UInt64(min(AGENT_RECORD_MAX, Int(total - answered)))
            if let progress, answered >= nextReport {
                progress(answered, total, (DispatchTime.now().uptimeNanoseconds - start) / 1000)
                nextReport += 1 << 30
            }
        }
    }
    if refusal != 0 { throw fsRefusal(c, "a write of \(path) at \(answered) bytes", refusal) }
    let written = DispatchTime.now().uptimeNanoseconds
    let digest = Array(hasher.finalize())
    try sendRecord(c, AGENT_FS_CLOSE, [])
    var sealed: [UInt8]? = nil
    let deadline = portNow() + UInt64(fsSealSeconds * 1000 + othersMs) * 1_000_000
    var closed: Int64? = nil
    while closed == nil {
        let now = portNow()
        guard now < deadline, let r = try recvRecord(c, timeoutMs: Int((deadline - now) / 1_000_000) + 1) else {
            throw Failure("no DONE for the CLOSE of \(path) within \(fsSealSeconds) s", lost: true)
        }
        switch r.type {
        case AGENT_EXITED: exitedHandler(c.instance, try c.receivedExit(r.payload))
        case AGENT_FS_SEALED where r.payload.count == 104: sealed = r.payload
        case AGENT_DONE where r.payload.count == 16 && u32(r.payload[0..<4]) == AGENT_FS_CLOSE:
            closed = Int64(bitPattern: u64(r.payload[8..<16]))
        case AGENT_ERROR: throw refused(c, r.payload)
        default: throw Failure("a reply to the CLOSE that is not FS_SEALED or its DONE: type \(r.type)", lost: true)
        }
    }
    if closed! != 0 { throw fsRefusal(c, "the seal of \(path)", closed!) }
    guard let s = sealed else { throw Failure("the CLOSE of \(path) was done with no FS_SEALED", lost: true) }
    let end = DispatchTime.now().uptimeNanoseconds
    // The descriptor (docs/store.md, "descriptor v1"): the file's length and
    // hash, both times zero, and the Blob ID its SHA-256.
    let descriptor = Array(s[40..<104])
    let expected = Array("GRDNBLB1".utf8) + le64(total) + le64(0) + le64(0) + digest
    if descriptor != expected || Array(s[8..<40]) != Array(SHA256.hash(data: Data(expected))) {
        throw Failure("\(c.instance.name) sealed \(path) as \(hashHex(s[8..<40])), descriptor \(hashHex(s[40..<104])), which is not the file's: \(total) bytes, SHA-256 \(hashHex(digest[...])), zero times")
    }
    return FsPutResult(path: path, bytes: total, file: Int64(bitPattern: u64(s[0..<8])), blob: hashHex(s[8..<40]), sha256: hashHex(digest[...]),
                       writeUs: (written - start) / 1000, sealUs: (end - written) / 1000)
}

// A request's DONE, the request sent first when payload is given.
func fsDone(_ c: Connection, _ type: UInt32, _ payload: [UInt8]?, timeoutMs: Int) throws -> Int64 {
    if let payload { try sendRecord(c, type, payload) }
    guard let r = try recvDone(c, for: type, timeoutMs: timeoutMs) else {
        throw Failure("no DONE from \(c.instance.name) for a file record within \(timeoutMs / 1000) s", lost: true)
    }
    return r
}
