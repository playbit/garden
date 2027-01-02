// garden try-update: this Garden.app's root, staged and tried on the disk of a
// profile that an update made for it (host/macos/update.swift). Exit 0 says that
// the disk boots this root, that its Home draws, and that Home and Source read
// what the disk holds.
import Foundation

// The words of garden stage for the root this app ships, which package.sh
// staged the first disk's with.
private func shippedRoot() throws -> RootParts {
    let bootstrap = bundle + "/Contents/Resources/bootstrap/"
    guard let text = try? String(contentsOfFile: bootstrap + "root", encoding: .utf8) else {
        throw Failure("\(bootstrap)root is missing: this Garden.app is not whole")
    }
    return try rootParts(text.split(separator: "\n").map { $0.replacingOccurrences(of: "=", with: "=" + bootstrap) })
}

// One VM on the disk, from its gateway's first answer to its halt. A person
// reads the message in an alert: the console behind it stays in its file.
private func during(_ instance: Instance, _ arguments: [String], _ what: String, _ body: (Connection) throws -> Void) throws {
    do {
        let run = try launchPreparation(instance, arguments)
        defer {
            if let p = run.process, p.isRunning { p.terminate(); p.waitUntilExit() }
        }
        try body(run.connection)
        try halt(run.connection)
    } catch let e as Failure {
        throw Failure("\(what): " + (ended() ?? e.message).prefix { $0 != "\n" }.replacingOccurrences(of: "; the console:", with: ""))
    }
}

// Why there is nothing more to wait for, from the console: a program said what
// it cannot read of what is stored and faulted (docs/lang.md 3, "A type that
// changed"), or Home or init ended. Either starts again, perhaps as the other
// version, and what Home shows then says nothing of this one. A persist line with
// no fault after it is a conversion that worked.
private func ended() -> String? {
    guard let console = try? String(decoding: Data(contentsOf: URL(fileURLWithPath: home + "/garden.console")), as: UTF8.self) else { return nil }
    let lines = console.split(whereSeparator: \.isNewline)
    if let (line, _) = zip(lines, lines.dropFirst()).first(where: { $0.hasPrefix("persist ") && $1.contains(": fault: ") }) {
        return "it cannot read what another version stored (\(line.dropFirst(8)))"
    }
    let since = lines.drop { !($0.hasPrefix("init: cell ") && $0.contains(" is Home: ")) }
    let cell = since.first.map { "bedrock: cell \($0.split(separator: " ")[2]): " } ?? ""
    return since.contains { $0.hasPrefix(cell + "exit ") || $0.hasPrefix(cell + "fault: ") }
        || lines.contains("init: recovering the desktop after compositor failure")
        || lines.contains { $0.hasPrefix("bedrock: ") && ($0.hasSuffix(" ended: restarting") || $0.hasSuffix(" ended: the run ends")) }
        ? "Home or another part of the system ended" : nil
}

// Asked until it holds, since a system that has just started builds programs
// and answers that it is busy.
private func until(_ seconds: Int, _ problem: String, _ holds: () throws -> Bool) throws {
    let end = portNow() + UInt64(seconds) * 1_000_000_000
    var last = ""
    while portNow() < end {
        if getppid() == 1 { throw Failure("the update that asked for this is gone") }
        if let why = ended() { throw Failure(why) }
        do {
            if try holds() { return }
            last = ""
        }
        catch let e as Failure where !e.lost { last = ": " + e.message }
        usleep(100_000)
    }
    throw Failure(problem + last)
}

// What Home says on its File Systems page, which mounts every project. Another
// page may have New Project... too, so it counts right after this page's heading.
// The press is repeated, since one that comes before Home listens is lost.
private func opensWork(_ c: Connection) throws {
    var pressed: UInt64 = 0
    var late: [String] = []
    try until(120, "Home did not show this disk's file systems") {
        let said = try tree(c).nodes.filter { !$0.text.isEmpty && $0.visW > 0 && $0.visH > 0 }
        late = said.map(\.text).filter { $0.hasSuffix(" has not answered yet. Home keeps asking.") }
        if late.isEmpty && zip(said, said.dropFirst()).contains(where: { $0.text == "File Systems" && $1.text == "New Project..." }) { return true }
        if let first = late.first { throw Failure(first) }
        if portNow() - pressed > 5_000_000_000, let link = said.first(where: { $0.text == "File Systems" }) {
            let x = Int(link.visX + link.visW / 2), y = Int(link.visY + link.visH / 2)
            _ = try input(c, events: ["move \(x) \(y)", "down left", "up left"])
            pressed = portNow()
        }
        return false
    }
}

private func readsSource(_ c: Connection) throws {
    try until(120, "Source could not read this disk's programs") {
        var said: [UInt8] = []
        let status = try sourceRequest(c, SourceRequest(kind: SOURCE_LIST, at: "main"), out: { _ in }, err: { said += $0 })
        if status != 0 { throw Failure(sourceReason(c, status, said)) }
        return true
    }
}

// Home names the programs it starts by the hash of their code, and Source
// builds one from a revision that has it. The source this app was made of
// is that revision. It goes on the ref upstream, which starts where main did, so
// that main and the person's drafts stay as they are (docs/source.md,
// "Updating Garden"). The session stays open: Source looks in sessions before it
// goes through the history, for which it has half a minute.
private func bringsSource(_ c: Connection) throws {
    let directory = home + "/source"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.arguments = ["-xJf", bundle + "/Contents/Resources/bootstrap/source.tar.xz", "-C", directory]
    try tar.run()
    tar.waitUntilExit()
    guard tar.terminationStatus == 0 else { throw Failure("bootstrap/source.tar.xz does not unpack: this Garden.app is not whole") }

    func src(_ op: String, _ words: String..., optional: Bool = false) throws -> String? {
        var out: [UInt8] = [], err: [UInt8] = []
        let status = try sourceRun(c, sourcePlan(op, words, text: { [] })!, out: { out += $0 }, err: { err += $0 })
        if status != 0 && !optional { throw Failure("its source: \(op): " + sourceReason(c, status, err)) }
        return status == 0 ? String(decoding: out, as: UTF8.self) : nil
    }
    let session = "garden-update"
    if try src("log", "upstream", optional: true) == nil {
        guard let first = try src("log", "main")!.split(separator: "\n").last?.prefix(64) else { throw Failure("this disk has no source") }
        _ = try src("merge", "upstream", String(first))
    }
    _ = try src("abort", session, optional: true)
    do { _ = try src("open", "upstream", session) }
    catch let e as Failure where e.message.contains("sessions are open") {
        throw Failure(e.message + ". End a source session you no longer need in the app you used before, and try again")
    }
    if try !src("import", session, directory)!.hasPrefix("unchanged ") {
        _ = try src("commit", session, "The source of this Garden.app")
    }
}

func tryUpdate(_ instance: Instance) throws {
    guard standalone, URL(fileURLWithPath: home).lastPathComponent.hasPrefix("update.") else {
        throw Failure("garden try-update is for Garden.app, on the copy of a disk that it is updating")
    }
    let file = bundle + "/Contents/Resources/disk.version"
    guard let want = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
        throw Failure("\(file) is missing: this Garden.app is not whole")
    }
    let reservation: Int32
    do { reservation = try reserveProfileBoot(home, .selection) }
    catch { throw Failure("cannot reserve \(home): \(error.localizedDescription)") }
    defer { close(reservation) }

    // Current without GOOD. The answer commits it, and the halt that follows
    // starts nothing.
    try during(instance, ["--prepare-source", "local"], "this version could not be put on the disk") { c in
        try bringsSource(c)
        let parts = try shippedRoot()
        let root = try stage(c, bedrock: parts.bedrock, initBinary: parts.initBinary, roles: parts.roles).trial.root
        guard root == want else { throw Failure("the root made here is \(root), and this Garden.app's disk has \(want)") }
        // After its answer init waits on that connection for the word to restart.
        // Its end is the word not to.
        try withConnection(instance) { a in
            try sendRecord(a, AGENT_ACTIVATE, parseHash(root) + le32(1)) // INIT_ACTIVATE_ACK
            let result = try recvDone(a, for: AGENT_ACTIVATE, timeoutMs: 30000)
            guard result == 0 else { throw Failure("the activation was refused (\(result.map(String.init) ?? "no answer"))") }
        }
    }
    // The start the person gets, without a window, a network or the vault's
    // secret. GOOD is last: it is what keeps a root.
    try during(instance, ["--try-update"], "this version did not work with the disk") { c in
        try until(60, "another version started in its place") {
            let current = try roots(c)[0]
            return current.booted && current.root == want
        }
        try opensWork(c)
        try readsSource(c)
        try until(60, "the root was not kept") {
            try good(c)
            // Under this app Bedrock refuses the other's root, so good must be this one too.
            return try roots(c).prefix(2).allSatisfy { $0.root == want }
        }
        if let why = ended() { throw Failure(why) }
    }
    say("garden: the root \(want) runs this disk")
}
