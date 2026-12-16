import Foundation

// Exercise the same locked descriptor that mirrorExport passes to mirrorWrite.
func testMirrorRoot() throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("garden-mirror-" + UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    let named = temp.appendingPathComponent("mirror")
    let held = temp.appendingPathComponent("held")

    // Compare every entry, including backups and empty directories.
    func contents(_ dir: URL) throws -> [String: String] {
        var files = [String: String]()
        for path in try fm.subpathsOfDirectory(atPath: dir.path) {
            let file = dir.appendingPathComponent(path)
            if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                files[path + "/"] = ""
            } else {
                files[path] = try String(contentsOf: file, encoding: .utf8)
            }
        }
        return files
    }

    func refuses(_ operation: () throws -> Void) -> Bool {
        do { try operation(); return false }
        catch { return true }
    }

    func command(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\(executable) failed: " + String(decoding: data, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self)
    }

    func acl(_ file: URL) throws -> String {
        let lines = try command("/bin/ls", ["-lde", file.path]).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.dropFirst().joined(separator: "\n")
    }

    func descriptorURL(_ fd: Int32) throws -> URL {
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &bytes) == 0 else { throw Failure("cannot resolve test descriptor") }
        return URL(fileURLWithPath: String(cString: bytes))
    }

    func setAttribute(_ file: URL, _ name: String, _ value: [UInt8]) throws {
        let result = value.withUnsafeBytes { setxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard result == 0 else { throw Failure("cannot set source extended attribute") }
    }

    func attribute(_ file: URL, _ name: String) throws -> [UInt8] {
        let size = getxattr(file.path, name, nil, 0, 0, 0)
        guard size >= 0 else { throw Failure("cannot size source extended attribute") }
        var value = [UInt8](repeating: 0, count: size)
        let read = value.withUnsafeMutableBytes { getxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard read == size else { throw Failure("cannot read source extended attribute") }
        return value
    }

    func withUmask<T>(_ mask: mode_t, _ body: () throws -> T) rethrows -> T {
        let old = umask(mask)
        defer { umask(old) }
        return try body()
    }

    // /private/tmp passes wheel to new files even for a non-member.
    let scratch = URL(fileURLWithPath: "/private/tmp/garden-mirror-" + UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }
    let scratchFD = try lockMirror(scratch.path, O_EXLOCK)
    defer { close(scratchFD) }
    for byte: UInt8 in [1, 2] {
        let revision = [UInt8](repeating: byte, count: 32)
        _ = try mirrorWrite(scratchFD, [("a.g", [byte])], revision)
        var parent = stat(), file = stat()
        guard try mirrorBase(scratchFD, scratch.path) == revision, fstat(scratchFD, &parent) == 0,
              fstatat(scratchFD, ".base", &file, AT_SYMLINK_NOFOLLOW) == 0,
              file.st_gid == parent.st_gid else { throw Failure("lost the mirror directory's group") }
    }

    try fm.createDirectory(at: named.appendingPathComponent(".base"), withIntermediateDirectories: true)
    let main = named.appendingPathComponent("main.g")
    let same = named.appendingPathComponent("same.g")
    try Data("original".utf8).write(to: main)
    try Data("same".utf8).write(to: same)
    guard chmod(main.path, 0o600) == 0 else { throw Failure("cannot set source mode") }
    _ = try command("/bin/chmod", ["+a", "everyone allow read", main.path])
    let attributeName = "com.playbit.garden.mirror-test"
    let attributeValue = Array("kept metadata".utf8)
    try setAttribute(main, attributeName, attributeValue)
    _ = try command("/bin/chmod", ["+a", "everyone deny writeextattr", main.path])
    let mainACL = try acl(main)
    do {
        let file = try FileHandle(forReadingFrom: main)
        defer { file.closeFile() }
        guard try mirrorACLEntryCount(file.fileDescriptor) == mainACL.split(separator: "\n").count else {
            throw Failure("source ACL entry count disagrees with ls -lde")
        }
    }
    var sameBefore = stat()
    guard stat(same.path, &sameBefore) == 0 else { throw Failure("cannot inspect unchanged source") }
    try Data("stale".utf8).write(to: named.appendingPathComponent("obsolete.g"))
    let fd = try lockMirror(named.path, O_EXLOCK)
    defer { close(fd) }
    try fm.moveItem(at: named, to: held)
    _ = try command("/bin/chmod", ["+a", "everyone allow list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit",
                                    held.path])
    try fm.createDirectory(at: named, withIntermediateDirectories: false)
    let replacement = ["main.g": "keep source", "obsolete.g": "keep stale", ".base": "keep base"]
    for (path, text) in replacement {
        try Data(text.utf8).write(to: named.appendingPathComponent(path))
    }

    let files = [("main.g", Array("revised".utf8)), ("same.g", Array("same".utf8)),
                 ("kit/day.g", Array("day".utf8))]
    let base = [UInt8](repeating: 0xab, count: 32)
    try fm.removeItem(at: held.appendingPathComponent(".base"))
    let result = try withUmask(0o027) { try mirrorWrite(fd, files, base) }
    let day = held.appendingPathComponent("kit/day.g")
    let inheritanceControl = held.appendingPathComponent("kit/.inheritance-control")
    let inheritanceFD = withUmask(0o027) {
        open(inheritanceControl.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
    }
    guard inheritanceFD >= 0, close(inheritanceFD) == 0 else { throw Failure("cannot create inheritance control") }
    let inheritedACL = try acl(inheritanceControl)
    try fm.removeItem(at: inheritanceControl)
    let expected = ["main.g": "revised", "same.g": "same", "kit/": "", "kit/day.g": "day",
                    ".base": String(repeating: "ab", count: 32) + "\n"]
    var mainInfo = stat(), sameAfter = stat(), dayInfo = stat()
    guard result == (2, 1), try contents(held) == expected, try contents(named) == replacement,
          stat(held.appendingPathComponent("main.g").path, &mainInfo) == 0, mainInfo.st_mode & 0o777 == 0o600,
          try acl(held.appendingPathComponent("main.g")) == mainACL,
          try attribute(held.appendingPathComponent("main.g"), attributeName) == attributeValue,
          stat(held.appendingPathComponent("same.g").path, &sameAfter) == 0, sameAfter.st_ino == sameBefore.st_ino,
          stat(day.path, &dayInfo) == 0, dayInfo.st_mode & 0o777 == 0o640,
          !inheritedACL.isEmpty, try acl(day) == inheritedACL else {
        throw Failure("export did not update only the locked tree")
    }

    try withMirrorStagedFile(fd, "permission check") { stage, staged in
        var rootInfo = stat(), stageInfo = stat(), stagedInfo = stat()
        guard fstat(fd, &rootInfo) == 0,
              fstat(stage, &stageInfo) == 0, stageInfo.st_dev == rootInfo.st_dev,
              stageInfo.st_mode & 0o777 == 0o700,
              try mirrorACLEntryCount(stage) == 0,
              try acl(descriptorURL(stage)).isEmpty,
              fstat(staged, &stagedInfo) == 0, stagedInfo.st_mode & 0o777 == 0o600,
              try mirrorACLEntryCount(staged) == 0,
              try acl(descriptorURL(staged)).isEmpty else {
            throw Failure("replacement staging was not private")
        }
    }
    guard try contents(held) == expected else { throw Failure("replacement staging was not removed") }

    let snapshot = try MirrorSnapshot(held.path, locked: fd)
    guard snapshot.count == 3, snapshot.base == base, !snapshot.text.isEmpty else {
        throw Failure("ordinary files did not make an import snapshot")
    }

    let outside = temp.appendingPathComponent("outside")
    try fm.createDirectory(at: outside, withIntermediateDirectories: false)
    let sentinel = outside.appendingPathComponent("sentinel.g")
    try Data("sentinel".utf8).write(to: sentinel)

    let finalLink = temp.appendingPathComponent("final-link")
    try fm.createDirectory(at: finalLink, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: finalLink.appendingPathComponent("main.g"), withDestinationURL: sentinel)
    let finalFd = try lockMirror(finalLink.path, O_EXLOCK)
    defer { close(finalFd) }
    guard refuses({ _ = try mirrorWrite(finalFd, [("main.g", Array("outside".utf8))], nil) }),
          refuses({ _ = try MirrorSnapshot(finalLink.path, locked: finalFd) }),
          try Data(contentsOf: sentinel) == Data("sentinel".utf8) else {
        throw Failure("a final source link was followed")
    }

    let baseSentinel = outside.appendingPathComponent("base")
    let baseContents = Data((String(repeating: "a", count: 64) + "\n").utf8)
    try baseContents.write(to: baseSentinel)
    let baseLink = temp.appendingPathComponent("base-link")
    try fm.createDirectory(at: baseLink, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: baseLink.appendingPathComponent(".base"), withDestinationURL: baseSentinel)
    let baseFd = try lockMirror(baseLink.path, O_EXLOCK)
    defer { close(baseFd) }
    guard refuses({ _ = try mirrorWrite(baseFd, [], [UInt8](repeating: 0xbb, count: 32)) }),
          refuses({ _ = try MirrorSnapshot(baseLink.path, locked: baseFd) }),
          try Data(contentsOf: baseSentinel) == baseContents else {
        throw Failure("a base link was followed")
    }

    let invalidBase = temp.appendingPathComponent("invalid-base")
    try fm.createDirectory(at: invalidBase.appendingPathComponent(".base"), withIntermediateDirectories: true)
    try Data("original".utf8).write(to: invalidBase.appendingPathComponent("main.g"))
    try Data("stale".utf8).write(to: invalidBase.appendingPathComponent("obsolete.g"))
    let invalidContents = try contents(invalidBase)
    let invalidFd = try lockMirror(invalidBase.path, O_EXLOCK)
    defer { close(invalidFd) }
    guard refuses({ _ = try mirrorWrite(invalidFd, [("main.g", Array("revised".utf8)),
                                                     ("kit/day.g", Array("day".utf8))], base) }),
          try contents(invalidBase) == invalidContents else {
        throw Failure("an invalid base changed the mirror before export failed")
    }

    let conflictCommit = [UInt8](repeating: 0xcd, count: 32)
    let conflictBytes = Data((String(repeating: "cd", count: 32) + "\n").utf8)
    let identityConflict = temp.appendingPathComponent("base-identity-conflict")
    try fm.createDirectory(at: identityConflict, withIntermediateDirectories: false)
    let identityBase = identityConflict.appendingPathComponent(".base")
    try conflictBytes.write(to: identityBase)
    guard chmod(identityBase.path, 0o644) == 0 else { throw Failure("cannot set base mode") }
    var identityBefore = stat()
    guard stat(identityBase.path, &identityBefore) == 0 else {
        throw Failure("cannot inspect base identity")
    }
    let identityFd = try lockMirror(identityConflict.path, O_EXLOCK)
    defer { close(identityFd) }
    guard refuses({
        _ = try mirrorWrite(identityFd, [], conflictCommit, beforeBaseFinalize: {
            let replacement = identityConflict.appendingPathComponent(".replacement")
            try conflictBytes.write(to: replacement)
            guard chmod(replacement.path, 0o600) == 0,
                  renameat(identityFd, ".replacement", identityFd, ".base") == 0 else {
                throw Failure("cannot replace base during export")
            }
        })
    }) else {
        throw Failure("a replaced base was accepted after preflight")
    }
    var identityAfter = stat()
    guard stat(identityBase.path, &identityAfter) == 0,
          identityAfter.st_ino != identityBefore.st_ino, identityAfter.st_mode & 0o777 == 0o600,
          try Data(contentsOf: identityBase) == conflictBytes else {
        throw Failure("a conflicting base replacement was overwritten")
    }

    let metadataConflict = temp.appendingPathComponent("base-metadata-conflict")
    try fm.createDirectory(at: metadataConflict, withIntermediateDirectories: false)
    let metadataBase = metadataConflict.appendingPathComponent(".base")
    try conflictBytes.write(to: metadataBase)
    guard chmod(metadataBase.path, 0o644) == 0 else { throw Failure("cannot set base mode") }
    let metadataFd = try lockMirror(metadataConflict.path, O_EXLOCK)
    defer { close(metadataFd) }
    guard refuses({
        _ = try mirrorWrite(metadataFd, [], conflictCommit, beforeBaseFinalize: {
            guard chmod(metadataBase.path, 0o600) == 0 else { throw Failure("cannot change base metadata") }
        })
    }) else {
        throw Failure("changed base metadata was accepted after preflight")
    }
    var metadataAfter = stat()
    guard stat(metadataBase.path, &metadataAfter) == 0, metadataAfter.st_mode & 0o777 == 0o600,
          try Data(contentsOf: metadataBase) == conflictBytes else {
        throw Failure("a conflicting base metadata update was overwritten")
    }

    let directoryLink = temp.appendingPathComponent("directory-link")
    try fm.createDirectory(at: directoryLink, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: directoryLink.appendingPathComponent("kit"), withDestinationURL: outside)
    let directoryFd = try lockMirror(directoryLink.path, O_EXLOCK)
    defer { close(directoryFd) }
    guard refuses({ _ = try mirrorWrite(directoryFd, [("kit/sentinel.g", Array("outside".utf8))], nil) }),
          refuses({ _ = try MirrorSnapshot(directoryLink.path, locked: directoryFd) }),
          try Data(contentsOf: sentinel) == Data("sentinel".utf8) else {
        throw Failure("a namespace directory link was followed")
    }

    print("mirror root: import and export stay under the locked directory and refuse links")
}
