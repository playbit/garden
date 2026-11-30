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

    try fm.createDirectory(at: named.appendingPathComponent(".base"), withIntermediateDirectories: true)
    try Data("original".utf8).write(to: named.appendingPathComponent("main.g"))
    try Data("stale".utf8).write(to: named.appendingPathComponent("obsolete.g"))
    let original = try contents(named)
    let fd = try lockMirror(named.path, O_EXLOCK)
    defer { close(fd) }
    try fm.moveItem(at: named, to: held)
    try fm.createDirectory(at: named, withIntermediateDirectories: false)
    let replacement = ["main.g": "keep source", "obsolete.g": "keep stale", ".base": "keep base"]
    for (path, text) in replacement {
        try Data(text.utf8).write(to: named.appendingPathComponent(path))
    }

    let files = [("main.g", Array("revised".utf8)), ("shaders/day.wgsl", Array("shader".utf8))]
    let base = [UInt8](repeating: 0xab, count: 32)
    do {
        _ = try mirrorWrite(fd, files, base)
        throw Failure("mirror accepted a directory as .base")
    } catch let e as Failure where e.message == "mirror path is not a regular file: .base" {}
    guard try contents(held) == original, try contents(named) == replacement else {
        throw Failure("rollback changed the locked tree or its replacement")
    }

    try fm.removeItem(at: held.appendingPathComponent(".base"))
    let result = try mirrorWrite(fd, files, base)
    let expected = ["main.g": "revised", "shaders/": "", "shaders/day.wgsl": "shader",
                    ".base": String(repeating: "ab", count: 32) + "\n"]
    guard result == (2, 1), try contents(held) == expected, try contents(named) == replacement else {
        throw Failure("export did not update only the locked tree")
    }
    print("mirror root: renamed directory, rollback and retry passed")
}
