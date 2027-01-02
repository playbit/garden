// Provision a cache key only to a verified Garden boot.
import CryptoKit
import Foundation
import Security
import Virtualization

private struct CompilerBootError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let fm = FileManager.default
private func privateDir(_ parent: URL) throws -> URL {
    // The process id says whose it is. A leftover of an earlier process with
    // the same id has another UUID.
    let url = parent.appendingPathComponent("vzrun-\(getpid())-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
}

// The runner adds cachekey=saved itself. Only these kernel options and bare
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
            if let eq = word.firstIndex(of: "="), ["system", "fspayload", "desktop"].contains(String(word[..<eq])) {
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

private func digest(_ file: URL) throws -> Data {
    let f = try FileHandle(forReadingFrom: file)
    defer { try? f.close() }
    var hash = SHA256()
    while let d = try f.read(upToCount: 1 << 20), !d.isEmpty { hash.update(data: d) }
    return Data(hash.finalize())
}

// Only a trusted profile disk has a persistent key. A development runner
// may select its own profile explicitly. The guest share must exclude it.
private func buildCacheKey() throws -> (key: Data, lasting: Bool) {
    var random = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
        throw CompilerBootError("cannot generate build-cache key")
    }
    guard !incognito, let diskPath else { return (Data(random), false) }
    let profile = URL(fileURLWithPath: profileDirectory()).resolvingSymlinksInPath().standardizedFileURL
    let disk = URL(fileURLWithPath: diskPath).resolvingSymlinksInPath().standardizedFileURL
    guard disk == profile.appendingPathComponent("disk.img") else { return (Data(random), false) }
    if let shareDir {
        let share = URL(fileURLWithPath: shareDir).resolvingSymlinksInPath().standardizedFileURL.path
        guard share != "/", profile.path != share, !profile.path.hasPrefix(share + "/") else { return (Data(random), false) }
    }
    let path = profile.appendingPathComponent("build-cache.key").path
    let flags = O_NOFOLLOW | O_CLOEXEC
    var fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | flags)
    if fd < 0 && errno == ENOENT {
        let temp = profile.appendingPathComponent(".build-cache-" + UUID().uuidString).path
        let writer = Darwin.open(temp, O_WRONLY | O_CREAT | O_EXCL | flags, 0o600)
        guard writer >= 0 else { throw CompilerBootError("cannot create temporary build-cache key") }
        defer { unlink(temp) }
        let wrote = PortBridge.writeAll(writer, random, random.count) && fsync(writer) == 0
        let closed = close(writer) == 0
        guard wrote && closed else { throw CompilerBootError("cannot persist build-cache key") }
        // Both creators read the winner. A crash before publication leaves
        // only a private temporary file, never a short key at the final path.
        guard link(temp, path) == 0 || errno == EEXIST else {
            throw CompilerBootError("cannot publish build-cache key")
        }
        fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | flags)
    }
    guard fd >= 0 else { throw CompilerBootError("cannot open build-cache key") }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
          st.st_mode & 0o077 == 0, st.st_size == 32, read(fd, &random, 32) == 32 else {
        throw CompilerBootError("invalid build-cache key")
    }
    return (Data(random), true)
}

// Port 8 gives Bedrock the installation key on each guest open. Nothing else
// crosses this device. The compiler and its digest belong to the image.
final class CompilerBoot {
    let root, kernel, initrd: URL
    let lasting: Bool // the key is the profile's own, not one for this boot
    private let cacheKey: Data
    private let pipe = Pipe()
    private let stopLock = NSLock() // stop() is called on the VM queue and, by an exit, on others

    var attachment: VZSerialPortAttachment {
        VZFileHandleSerialPortAttachment(fileHandleForReading: pipe.fileHandleForReading,
                                         fileHandleForWriting: FileHandle(forWritingAtPath: "/dev/null"))
    }
    func provision() { pipe.fileHandleForWriting.write(cacheKey) }
    // Removes the private copies: once the VM has started, whose helper process
    // then holds both files open, or at an exit before that.
    func stop() { stopLock.withLock { try? fm.removeItem(at: root) } }

    static func prepare(kernel: URL, initrd: URL, line: String) -> CompilerBoot? {
        guard buildLine(line) else { return nil }
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard size > 0, _NSGetExecutablePath(&path, &size) == 0 else { return nil }
        let executable = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        do { return try CompilerBoot(contents, kernel, initrd) }
        catch {
            FileHandle.standardError.write(Data("vzrun: not booted as a verified installation: \(error)\n".utf8))
            return nil
        }
    }

    private init(_ contents: URL, _ image: URL, _ ramdisk: URL) throws {
        let res = contents.appendingPathComponent("Resources")
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else {
            throw CompilerBootError("cannot resolve the temporary directory")
        }
        defer { free(temp) }
        root = try privateDir(URL(fileURLWithPath: String(cString: temp), isDirectory: true))
        let cleanup = root
        var keep = false
        defer { if !keep { try? fm.removeItem(at: cleanup) } }
        kernel = root.appendingPathComponent("Image")
        initrd = root.appendingPathComponent("initramfs.cpio")
        let manifest = try Data(contentsOf: res.appendingPathComponent("build-images"))
        // Copy first and boot the files we hash. A caller can rename or edit
        // either original after this point without changing the guest.
        for (i, pair) in [(image,kernel),(ramdisk,initrd)].enumerated() {
            // Materialize a regular private file even when the input is a symlink.
            try Data(contentsOf: pair.0).write(to: pair.1, options: .withoutOverwriting)
            guard manifest.count == 64, try digest(pair.1) == manifest.subdata(in: i*32..<i*32+32)
            else { throw CompilerBootError("image differs from runner manifest") }
        }
        (cacheKey, lasting) = try buildCacheKey()
        keep = true
    }
}
