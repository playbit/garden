// The compiler port belongs to one verified boot and one guest open at a time.
import CryptoKit
import Foundation
import Security
import Virtualization

private struct BuildFailure: Error {
    let status: UInt32
    let text: String
    init(_ status: UInt32, _ text: String) { self.status = status; self.text = text }
}

private let fm = FileManager.default
private func privateDir(_ parent: URL) throws -> URL {
    let url = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
}

// The runner adds buildport=1 itself. Only these kernel options and bare
// absolute binary arguments can accompany it. Arbitrary Linux command lines
// remain available to test images without the device.
private func buildLine(_ line: String) -> Bool {
    let words = line.components(separatedBy: " ")
    let fixed = ["console=hvc0", "share=garden", "driver_async_probe=virtio-pci", "apsetup=1"]
    let numeric = ["first","gateway","source","compositor","gpu","home","peer","replicator","quic","quic_client","gardenap","clipboard","fs","fsclient","vault","storeowner","llm","cells"]
    var paths = false
    var seen = Set<String>()
    for word in words {
        if paths {
            guard word.hasPrefix("/"), word.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || [45,46,47,95].contains($0) }) else { return false }
        } else if word == "--" { paths = true }
        else if !fixed.contains(word) {
            if let eq = word.firstIndex(of: "="), ["system", "fspayload"].contains(String(word[..<eq])) {
                let hex = word[word.index(after: eq)...]
                guard hex.utf8.count == 64,
                      hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                      seen.insert(String(word[..<eq])).inserted else { return false }
                continue
            }
            if word.hasPrefix("fsids=") {
                let ends = word.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                guard ends.count == 2, ends.allSatisfy({ !$0.isEmpty && $0.count <= 19 && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
                      let first = Int64(ends[0]), let last = Int64(ends[1]), first >= 2,
                      last >= first, last < Int64.max, seen.insert("fsids").inserted else { return false }
                continue
            }
            let pair = word.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, numeric.contains(String(pair[0])), seen.insert(String(pair[0])).inserted,
                  pair[1].count <= 6, pair[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        }
    }
    return !paths || seen.contains("source")
}

private func word(_ n: UInt32) -> Data {
    withUnsafeBytes(of: n.littleEndian) { Data($0) }
}
private func uint(_ bytes: Data, _ at: Int) -> UInt32 {
    bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian }
}
private func digest(_ file: URL) throws -> Data {
    let f = try FileHandle(forReadingFrom: file)
    defer { try? f.close() }
    var hash = SHA256()
    while let d = try f.read(upToCount: 1 << 20), !d.isEmpty { hash.update(data: d) }
    return Data(hash.finalize())
}

// Only a trusted profile disk has a persistent key. A development runner
// may select its own profile explicitly. The guest share must exclude it.
private func buildCacheKey() throws -> Data {
    var random = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
        throw BuildFailure(1, "cannot generate build-cache key")
    }
    guard !incognito, let diskPath else { return Data(random) }
    let profile = URL(fileURLWithPath: profileDirectory()).resolvingSymlinksInPath().standardizedFileURL
    let disk = URL(fileURLWithPath: diskPath).resolvingSymlinksInPath().standardizedFileURL
    guard disk == profile.appendingPathComponent("disk.img") else { return Data(random) }
    if let shareDir {
        let share = URL(fileURLWithPath: shareDir).resolvingSymlinksInPath().standardizedFileURL.path
        guard share != "/", profile.path != share, !profile.path.hasPrefix(share + "/") else { return Data(random) }
    }
    let path = profile.appendingPathComponent("build-cache.key").path
    let flags = O_NOFOLLOW | O_CLOEXEC
    var fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | flags)
    if fd < 0 && errno == ENOENT {
        let temp = profile.appendingPathComponent(".build-cache-" + UUID().uuidString).path
        let writer = Darwin.open(temp, O_WRONLY | O_CREAT | O_EXCL | flags, 0o600)
        guard writer >= 0 else { throw BuildFailure(1, "cannot create temporary build-cache key") }
        defer { unlink(temp) }
        let wrote = PortBridge.writeAll(writer, random, random.count) && fsync(writer) == 0
        let closed = close(writer) == 0
        guard wrote && closed else { throw BuildFailure(1, "cannot persist build-cache key") }
        // Both creators read the winner. A crash before publication leaves
        // only a private temporary file, never a short key at the final path.
        guard link(temp, path) == 0 || errno == EEXIST else {
            throw BuildFailure(1, "cannot publish build-cache key")
        }
        fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | flags)
    }
    guard fd >= 0 else { throw BuildFailure(1, "cannot open build-cache key") }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
          st.st_mode & 0o077 == 0, st.st_size == 32, read(fd, &random, 32) == 32 else {
        throw BuildFailure(1, "invalid build-cache key")
    }
    return Data(random)
}

final class BuildPort {
    let root, kernel, initrd, snapshot, sdk, backend: URL
    let fingerprint: Data
    private let cacheKey: Data
    private let lifecycle = NSLock()
    private let workers = DispatchGroup()
    private var stopped = false
    private var connection: Int32 = -1
    private var session: UInt64 = 0 // VM queue only

    static func prepare(kernel: URL, initrd: URL, line: String) -> BuildPort? {
        guard buildLine(line) else { return nil }
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard size > 0, _NSGetExecutablePath(&path, &size) == 0 else { return nil }
        let executable = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        do { return try BuildPort(contents, kernel, initrd) }
        catch {
            FileHandle.standardError.write(Data("vzrun: build port unavailable: \(error)\n".utf8))
            return nil
        }
    }

    private init(_ contents: URL, _ image: URL, _ ramdisk: URL) throws {
        let res = contents.appendingPathComponent("Resources")
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else {
            throw BuildFailure(1, "cannot resolve the temporary directory")
        }
        defer { free(temp) }
        root = try privateDir(URL(fileURLWithPath: String(cString: temp), isDirectory: true))
        let cleanup = root
        var keep = false
        defer { if !keep { try? fm.removeItem(at: cleanup) } }
        kernel = root.appendingPathComponent("Image")
        initrd = root.appendingPathComponent("initramfs.cpio")
        snapshot = root.appendingPathComponent("SDK")
        let manifest = try Data(contentsOf: res.appendingPathComponent("build-images"))
        // Copy first and boot the files we hash. A caller can rename or edit
        // either original after this point without changing the guest.
        for (i, pair) in [(image,kernel),(ramdisk,initrd)].enumerated() {
            // Materialize a regular private file even when the input is a symlink.
            try Data(contentsOf: pair.0).write(to: pair.1, options: .withoutOverwriting)
            guard manifest.count == 64, try digest(pair.1) == manifest.subdata(in: i*32..<i*32+32)
            else { throw BuildFailure(1, "image differs from runner manifest") }
        }
        let mac = contents.appendingPathComponent("MacOS")
        let installed = fm.fileExists(atPath: res.appendingPathComponent("sdk/app.env").path)
        if installed {
            // Preserve the bundle layout: the pinned record names its helper
            // relative to the SDK and the helper finds its headers there.
            sdk = snapshot.appendingPathComponent("Contents/Resources/sdk")
            let tools = snapshot.appendingPathComponent("Contents/MacOS")
            backend = tools.appendingPathComponent("app-backend")
            try fm.createDirectory(at: tools, withIntermediateDirectories: true)
            try fm.createDirectory(at: sdk.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: res.appendingPathComponent("sdk"), to: sdk)
            try fm.removeItem(at: sdk.appendingPathComponent("build-app.sh"))
            try fm.copyItem(at: mac.appendingPathComponent("garden-llvm"), to: tools.appendingPathComponent("garden-llvm"))
        } else {
            sdk = snapshot
            backend = sdk.appendingPathComponent("bin/app-backend")
            let build = contents.deletingLastPathComponent().deletingLastPathComponent()
            try fm.copyItem(at: build.appendingPathComponent("build-sdk"), to: sdk)
        }
        try fm.copyItem(at: mac.appendingPathComponent("app-backend"), to: backend)
        // Hash the actual private tools (including their dylibs), recipe,
        // headers and objects using SDK-relative, length-delimited names.
        var h = SHA256()
        func field(_ d: Data) { h.update(data: word(UInt32(d.count))); h.update(data: d) }
        field(Data("garden-sdk-v1".utf8))
        field(Data(ProcessInfo.processInfo.operatingSystemVersionString.utf8))
        for path in try fm.subpathsOfDirectory(atPath: snapshot.path).sorted() {
            let file = snapshot.appendingPathComponent(path)
            let attrs = try fm.attributesOfItem(atPath: file.path)
            if attrs[.type] as? FileAttributeType == .typeDirectory { continue }
            guard attrs[.type] as? FileAttributeType == .typeRegular else {
                throw BuildFailure(1, "non-regular SDK input at \(path)")
            }
            field(Data(path.utf8)); field(try digest(file))
        }
        fingerprint = Data(h.finalize())
        cacheKey = try buildCacheKey()
        keep = true
    }

    // Replace both socket ends between guest opens. A worker from the last
    // life can finish only on its own (now closed) stream.
    func freshAttachment() -> VZSerialPortAttachment? {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard !stopped else { return nil }
        session &+= 1
        if connection >= 0 {
            shutdown(connection, SHUT_RDWR)
            close(connection)
            connection = -1
        }
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return nil }
        connection = pair[1]
        let handle = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        return VZFileHandleSerialPortAttachment(fileHandleForReading: handle, fileHandleForWriting: handle)
    }
    func open(_ port: VZVirtioConsolePort) {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard !stopped else { return }
        let fd = dup(connection)
        guard fd >= 0 else { port.attachment = nil; return }
        let life = session
        DispatchQueue.global(qos: .userInitiated).async(group: workers) {
            self.serve(fd)
            vmQueue.async {
                if self.session == life { port.attachment = nil }
            }
        }
    }

    // Closing the stream wakes both idle readers and the compiler's poll.
    // Let the worker kill its group and reap the backend before removing its SDK.
    func stop() {
        lifecycle.withLock {
            stopped = true
            if connection >= 0 {
                shutdown(connection, SHUT_RDWR)
                close(connection)
                connection = -1
            }
        }
        workers.wait()
        try? fm.removeItem(at: root)
    }

    private func serve(_ fd: Int32) {
        defer { shutdown(fd, SHUT_RDWR); close(fd) }
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return }
        func io(_ bytes: UnsafeMutableRawBufferPointer, write: Bool, until: TimeInterval) throws {
            var at = 0
            while at < bytes.count {
                let ms = Int32(max(0, min(60_000, (until - ProcessInfo.processInfo.systemUptime) * 1000)))
                guard ms > 0 else { throw BuildFailure(3, "build deadline expired") }
                var p = pollfd(fd: fd, events: Int16(write ? POLLOUT : POLLIN), revents: 0)
                let ready = poll(&p, 1, ms)
                if ready < 0 && errno == EINTR { continue }
                if ready == 0 { throw BuildFailure(3, "build deadline expired") }
                guard ready > 0 else { throw BuildFailure(2, "port poll failed") }
                let ptr = bytes.baseAddress!.advanced(by: at)
                let n = write ? Darwin.write(fd, ptr, bytes.count-at) : Darwin.read(fd, ptr, bytes.count-at)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw BuildFailure(2, "port disconnected") }
                at += n
            }
        }
        func receive(_ size: Int, _ deadline: TimeInterval) throws -> Data {
            var data = Data(count: size)
            try data.withUnsafeMutableBytes { try io($0, write: false, until: deadline) }
            return data
        }
        func send(_ kind: UInt32, _ id: UInt32, _ body: Data, _ deadline: TimeInterval) throws {
            var data = word(BUILD_MAGIC) + word(kind) + word(id) + word(UInt32(body.count)) + body
            try data.withUnsafeMutableBytes { try io($0, write: true, until: deadline) }
        }
        do {
            let until = ProcessInfo.processInfo.systemUptime + 60
            var grant = Data("GRNG2K1".utf8) + Data([0]) + cacheKey + fingerprint
            try grant.withUnsafeMutableBytes { try io($0, write: true, until: until) }
            guard try receive(1, until) == Data([1]) else { return }
            try send(1, 0, fingerprint, until)
            var id: UInt32 = 1
            while id != 0 {
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&p, 1, -1) < 0 { if errno == EINTR { continue }; return }
                let deadline = ProcessInfo.processInfo.systemUptime + Double(BUILD_SECONDS)
                let head = try receive(16, deadline)
                let size = Int(uint(head,12))
                guard uint(head,0) == BUILD_MAGIC, uint(head,4) == 2, uint(head,8) == id,
                      size > 0, size <= BUILD_C_MAX else { return }
                let reply: (UInt32, Data)
                do {
                    let c = try receive(size, deadline)
                    reply = try compile(c, fd, deadline)
                } catch {
                    FileHandle.standardError.write(Data("vzrun: build job failed: \(error)\n".utf8))
                    let e = (error as? BuildFailure) ?? BuildFailure(2, error.localizedDescription)
                    let diagnostic = Data(e.text.utf8)
                    let body = word(0) + word(e.status) + word(diagnostic.count > BUILD_DIAG_MAX ? 1 : 0) + diagnostic.prefix(Int(BUILD_DIAG_MAX))
                    // A framed job that times out gets one last nonblocking reply.
                    try send(4, id, body, max(deadline, ProcessInfo.processInfo.systemUptime + 0.01))
                    if e.status == 3 || e.status == 2 { return }
                    id &+= 1
                    continue
                }
                // Any short reply followed by a write failure retires the stream.
                try send(reply.0, id, reply.1, deadline)
                id &+= 1
            }
        } catch { return }
    }

    // The backend's process group includes the driver and its tools. Sample
    // their combined resident set while draining stderr, even for a quiet job.
    private func checkMemory(_ group: pid_t) throws {
        var pids = [pid_t](repeating: 0, count: 16)
        let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count >= 0 && count < pids.count else { throw BuildFailure(4, "compiler process limit exceeded") }
        var resident: UInt64 = 0
        for pid in pids.prefix(Int(count)) {
            var task = proc_taskinfo()
            let size = Int32(MemoryLayout.size(ofValue: task))
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) != size {
                if errno == ESRCH { continue }
                throw BuildFailure(1, "cannot measure compiler memory")
            }
            resident += task.pti_resident_size
        }
        if resident > 2 << 30 { throw BuildFailure(4, "compiler exceeded 2 GiB resident memory") }
    }

    private func compile(_ input: Data, _ fd: Int32, _ deadline: TimeInterval) throws -> (UInt32,Data) {
        let request = try privateDir(root)
        defer { try? fm.removeItem(at: request) }
        let job = try privateDir(request)
        let src = request.appendingPathComponent("unit.c")
        try input.write(to: src)
        let child = Process(), diag = Pipe(), status = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        child.currentDirectoryURL = sdk
        child.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": job.path]
        child.arguments = ["-D", "SDK=" + snapshot.path, "-D", "JOB=" + job.path,
                           "-D", "INPUT=" + src.path, "-p", workerPolicy,
                           backend.path,"--worker","app.env",src.path,job.path]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = status
        child.standardError = diag
        do { try child.run() }
        catch { throw BuildFailure(1, error.localizedDescription) }
        let read = diag.fileHandleForReading.fileDescriptor
        var prefix = Data(), truncated = false
        var buffer = [UInt8](repeating: 0, count: 8192)
        var done = false
        defer {
            if !done {
                kill(-child.processIdentifier, SIGKILL)
                kill(child.processIdentifier, SIGKILL)
            }
            child.waitUntilExit()
        }
        var eof = false, nextSample: TimeInterval = 0
        while !eof || child.isRunning {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextSample {
                try checkMemory(child.processIdentifier)
                nextSample = now + 0.05
            }
            guard now < deadline else { throw BuildFailure(3, "build deadline expired") }
            var ports = [pollfd(fd: eof ? -1 : read, events: Int16(POLLIN), revents: 0),
                         pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
            let n = poll(&ports, 2, 50)
            if n < 0 && errno == EINTR { continue }
            guard n >= 0, ports[1].revents == 0 else { throw BuildFailure(2, "port closed or another request in flight") }
            if ports[0].revents != 0 {
                let count = Darwin.read(read, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw BuildFailure(2, "diagnostic pipe failed") }
                if count == 0 { eof = true; continue }
                let take = min(count, Int(BUILD_DIAG_MAX) - prefix.count)
                prefix.append(contentsOf: buffer.prefix(take))
                truncated = truncated || take < count
            }
        }
        child.waitUntilExit()
        done = true
        if child.terminationStatus != 0 {
            let report = status.fileHandleForReading.readDataToEndOfFile()
            let meta = report.count == 12 ? report.prefix(8) : word(0) + word(1)
            return (4, meta + word(truncated ? 1 : 0) + prefix)
        }
        let bin = job.appendingPathComponent("app.bin")
        let output = Darwin.open(bin.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard output >= 0 else { throw BuildFailure(4, "missing flat binary") }
        let file = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        var st = stat()
        guard fstat(output, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size > 0 && st.st_size <= BUILD_BINARY_MAX,
              let bytes = try file.read(upToCount: Int(BUILD_BINARY_MAX) + 1),
              bytes.count == st.st_size else { throw BuildFailure(4, "invalid flat binary size") }
        return (3, Data(SHA256.hash(data: bytes)) + bytes)
    }
}

// No ambient include paths, network, other jobs, checkout or user files.
// The tools can execute only frozen SDK images. System dylibs live in dyld's
// sealed shared cache. Metadata lookups allow dyld and clang to resolve paths.
private let workerPolicy = """
(version 1)
(deny default)
(allow process-fork)
(allow process-exec (subpath (param "SDK")))
(allow file-read-data (literal "/")) ; dyld opens this directory for openat
(allow file-read-metadata (path-ancestors (param "SDK") (param "JOB")))
(allow file-read* file-map-executable (subpath (param "SDK")))
(allow file-read* (literal (param "INPUT")))
(allow file-read* file-write* (subpath (param "JOB")))
(allow file-read* file-write* (literal "/dev/null"))
(allow sysctl-read)
"""
