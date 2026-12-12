// Boot an immutable G system. Only the preparation VM has Source, the
// compiler and (on a source miss) the peer transport.
import Foundation

final class PeerLink {
    private let sockets: [Int32]
    private let copies = DispatchGroup()
    private let lock = NSLock()
    private var bytes = [0, 0]
    private var closed = false

    init(_ a: String, _ b: String) throws {
        guard a != b else { throw Failure("a source link needs two different peer sockets") }
        guard let first = try connectPath(a) else { throw Failure("peer unavailable at \(a)") }
        do {
            guard let second = try connectPath(b) else { throw Failure("peer unavailable at \(b)") }
            sockets = [first, second]
        } catch {
            close(first)
            throw error
        }
        for fd in sockets { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK) }
        for i in 0..<2 {
            DispatchQueue.global().async(group: copies) { self.copy(i) }
        }
    }

    private func copy(_ i: Int) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(sockets[i], &buf, buf.count)
            if n <= 0 || !writeAll(sockets[1-i], buf, n) { break }
            lock.lock()
            bytes[i] += n
            lock.unlock()
        }
        lock.lock()
        closed = true
        lock.unlock()
    }

    var progress: (bytes: [Int], closed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (bytes, closed)
    }

    func end() {
        for fd in sockets { shutdown(fd, SHUT_RDWR) }
        copies.wait()
        for fd in sockets { close(fd) }
    }
}

func fetchSource(_ c: Connection, _ hash: String, peer: String?, onDemand: Bool = false) throws {
    func request(_ kind: UInt32) throws -> String {
        var output = Data(), diagnostic = Data()
        let status = try sourceRequest(c, SourceRequest(kind: kind, at: hash),
                                       out: { output.append(contentsOf: $0) },
                                       err: { diagnostic.append(contentsOf: $0) })
        guard status == 0 else {
            throw Failure("source fetch failed (\(status)): " + String(decoding: diagnostic, as: UTF8.self))
        }
        // Status succeeds even when the transfer it describes has failed.
        if kind == SOURCE_STATUS { output.append(diagnostic) }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    if onDemand {
        let state = try request(SOURCE_STATUS).split(separator: " ").first
        if state == "installed" { return }
    }
    let link = try peer.map { try PeerLink(c.instance.peerSocketPath, $0) }
    defer { link?.end() }
    let reply = try request(onDemand ? SOURCE_ON_DEMAND : SOURCE_ADD)
    if reply == (onDemand ? "ready locally" : "installed locally") { return }
    guard reply == "fetching" else { throw Failure("unexpected source add response: \(reply)") }
    var deadline = portNow() + 120_000_000_000
    var elapsed: UInt64 = 0
    while true {
        let status = try request(SOURCE_STATUS)
        if status.hasPrefix("installed ") || onDemand && status.hasPrefix("on-demand ") {
            say("garden: verified transfer: " + status)
            return
        }
        let fields = status.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 7, fields[0] == "fetching", fields[2] == "objects", fields[4] == "bytes",
              let receivedAt = UInt64(fields[5]), fields[6] == "us" else {
            throw Failure("source fetch: " + status)
        }
        if receivedAt > elapsed {
            elapsed = receivedAt
            deadline = portNow() + 120_000_000_000
        }
        // A complete END may still be queued in the guest bridge at EOF.
        // Give Source its normal verification budget before judging the link.
        if portNow() >= deadline {
            if link?.progress.closed == true { throw Failure("source transfer interrupted: " + status) }
            throw Failure("source publisher timed out: " + status)
        }
        usleep(100_000)
    }
}

private func prepareSource(_ instance: Instance, _ hash: String, network: Bool) throws {
    let peer = ProcessInfo.processInfo.environment["GARDEN_SOURCE_PEER"]
    // A complete locally available closure needs neither a pin slot nor a peer.
    for fetch in [false, true] {
        let transport = !fetch ? "local" : peer != nil ? "direct" : "ap"
        if fetch {
            say("garden: source missing on \(instance.name), fetching \(hash)")
            guard network || peer != nil else {
                throw Failure("source missing: network disabled and no direct source peer configured")
            }
        }
        let run: BootResult
        if standalone {
            run = try launchPreparation(instance, ["--prepare-source", transport])
        } else {
            var management = BootSpec()
            management.offscreen = true
            management.service = false
            management.network = transport == "ap"
            management.options = ["gateway=0", "source=1"]
            management.binaries = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
            if transport == "ap" {
                management.options += ["quic=2", "gardenap=3", "vault=4", "fs=5"]
                management.binaries += ["quicprovider.g.bin", "gardenap.g.bin", "vault.g.bin", "fs.g.bin"].map { "_build/apps/" + $0 }
            } else {
                management.options.append("fs=2")
                management.binaries.append("_build/apps/fs.g.bin")
                if transport == "direct" { management.options.append("peer=1") }
            }
            run = try boot(instance, management, preparation: true)
        }
        defer {
            if let proc = run.process, proc.isRunning { proc.terminate(); proc.waitUntilExit() }
        }
        let staged: Bool
        do {
            if transport == "ap" && !standalone {
                guard let secret = ProcessInfo.processInfo.environment["GARDEN_VAULT_SECRET"] else {
                    throw Failure("source discovery needs this instance's vault unlock file in GARDEN_VAULT_SECRET or a direct source peer")
                }
                let unlock = Process()
                unlock.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                unlock.arguments = ["node", "host/macos/profile.mjs", instance.vaultSocketPath, secret]
                try unlock.run()
                unlock.waitUntilExit()
                guard unlock.terminationStatus == 0 else { throw Failure("source discovery: vault unlock failed") }
            }
            if fetch { try fetchSource(run.connection, hash, peer: peer) }
            staged = try stageSource(run.connection, hash)
        } catch {
            do { try halt(run.connection) }
            catch let stop { say("garden: could not halt preparation: \(stop)") }
            throw error
        }
        try halt(run.connection)
        if staged { return }
    }
    throw Failure("verified source closure missing during G4 staging")
}

func bootSource(_ instance: Instance, _ hash: String, _ spec: BootSpec) throws {
    guard spec.options.isEmpty, !spec.background, spec.size == nil else {
        throw Failure("boot by source hash runs the selected G root on the console")
    }
    var selected = spec
    selected.binaries = []
    selected.options = ["system=" + hash]
    selected.console = true
    selected.buildPort = false
    func prepare() throws {
        guard !spec.incognito else { throw Failure("cannot stage a missing source root on a disposable boot") }
        guard spec.buildPort else { throw Failure("no staged root \(hash) and compilation is disabled") }
        try prepareSource(instance, hash, network: spec.network)
    }
    if standalone {
        guard !spec.incognito else { throw Failure("this Garden.app boots the selected root on its profile disk") }
        let reservation: Int32
        do { reservation = try reserveProfileBoot(home, .selection) }
        catch { throw Failure("cannot reserve profile \(home) for boot: \(error.localizedDescription)") }
        defer { close(reservation) }
        try bootConsole(["--boot-source", hash], root: hash, binaries: false, buildPort: false, prepareMissing: prepare)
    } else {
        _ = try boot(instance, selected, prepareMissing: prepare)
    }
}
