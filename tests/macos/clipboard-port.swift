// The host half of the port with real native source and destination processes.
// The VM acceptance uses the same native helper with a G clipboard client.
import AppKit

private func require(_ ok: @autoclosure () throws -> Bool, _ message: String) rethrows {
    if try !ok() { fatalError(message) }
}

private func leBytes<T: FixedWidthInteger>(_ n: T) -> Data {
    withUnsafeBytes(of: n.littleEndian) { Data($0) }
}

private final class Peer {
    let port: ClipboardPort
    let session: UInt64
    init(_ port: ClipboardPort, session: UInt64 = 7) {
        self.port = port
        self.session = session
    }
    func send(_ op: Int32, _ request: UInt32, _ offer: UInt64 = 0, _ item: UInt16 = 0,
              _ format: UInt16 = 0, _ body: Data = Data()) throws {
        let p = ClipboardPacket(session: session, op: UInt8(op), request: request,
                                offer: offer, item: item, format: format, body: body)
        try port.fromGuest.fileHandleForWriting.write(contentsOf: p.frame())
    }
    func closeSession() throws {
        var bytes = Data([0, 8])
        bytes.append(leBytes(session))
        try port.fromGuest.fileHandleForWriting.write(contentsOf: bytes)
    }
    func read() throws -> ClipboardPacket {
        func exact(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                let part = try port.toGuest.fileHandleForReading.read(upToCount: count - data.count)
                guard let part, !part.isEmpty else { fatalError("port closed") }
                data.append(part)
            }
            return data
        }
        let size = try exact(2)
        return try ClipboardPacket(bytes: exact(Int(size[0]) << 8 | Int(size[1])))!
    }
    func expect(_ op: Int32, _ req: UInt32, _ status: Int32? = nil) throws -> ClipboardPacket {
        let p = try read()
        require(p.op == op && p.request == req, "unexpected packet \(p) for \(op) \(req)")
        if let status { require(p.body == Data([UInt8(status)]), "unexpected status \(p)") }
        return p
    }
}

@main struct NativeClipboardPortTest {
    private static func timeouts(_ peer: Peer, process: (String) throws -> Process,
                                 gesture: () -> Data) throws {
        let offer: UInt64 = 40
        try peer.send(CLIPBOARD_BEGIN, 1, offer, 0, 0, leBytes(UInt16(1)))
        for i in 0...8 {
            let type = "app.garden.test.timeout." + String(i)
            try peer.send(CLIPBOARD_FORMAT, 1, offer, 0, UInt16(i), Data([1]) + Data(type.utf8))
        }
        try peer.send(CLIPBOARD_PUBLISH, 1, offer)
        _ = try peer.expect(CLIPBOARD_DONE, 1, CLIPBOARD_OK)
        let reader = try process("expire")
        var late: ClipboardPacket?
        for i in 0...8 {
            let r = try peer.read()
            require(r.session == peer.session && r.op == CLIPBOARD_READ && r.request & 0x80000000 != 0 &&
                    r.offer == offer && r.item == 0 && r.format == i && r.body.isEmpty, "missing native read")
            if let late {
                require(late.request != r.request, "reused expired request")
                try peer.send(CLIPBOARD_END_DATA, late.request, offer, 0, late.format)
            }
            if i == 8 {
                try peer.send(CLIPBOARD_DATA, r.request, offer, 0, r.format, Data("recovered".utf8))
                try peer.send(CLIPBOARD_END_DATA, r.request, offer, 0, r.format)
                break
            }
            try peer.send(CLIPBOARD_DATA, r.request, offer, 0, r.format, Data([0xf0]))
            let cancel = try peer.expect(CLIPBOARD_CANCEL, r.request)
            require(cancel.session == r.session && cancel.offer == offer && cancel.item == 0 &&
                    cancel.format == r.format && cancel.body.isEmpty, "cancelled a different read")
            late = r
        }
        reader.waitUntilExit()
        require(reader.terminationStatus == 0, "expired data or an old reply reached a new native read")
        let replace = try process("replace")
        replace.waitUntilExit()
        require(replace.terminationStatus == 0, "native replacement failed")
        // AppKit may release the former export during the native replacement,
        // or when the bridge next publishes. Check its identity if it arrives.
        var released = false
        func reply(_ op: Int32, _ request: UInt32) throws -> ClipboardPacket {
            var p = try peer.read()
            if p.op == CLIPBOARD_RELEASE {
                require(!released && p.session == peer.session && p.request == 0 && p.offer == offer,
                        "released unexpected native offer")
                released = true
                p = try peer.read()
            }
            require(p.op == op && p.session == peer.session && p.request == request, "unexpected native reply")
            return p
        }
        try peer.send(CLIPBOARD_IMPORT, 2, 0, 0, 0, gesture())
        let start = try reply(CLIPBOARD_BEGIN, 2)
        require(start.body == leBytes(UInt16(1)), "missing new native item")
        let f = try reply(CLIPBOARD_FORMAT, 2)
        require(f.item == 0 && f.format == 0 && f.body == Data([1]) + Data("public.utf8-plain-text".utf8),
                "incorrect replacement representation")
        _ = try reply(CLIPBOARD_PUBLISH, 2)
        try peer.send(CLIPBOARD_READ, 3, start.offer, 0, 0)
        let data = try reply(CLIPBOARD_DATA, 3)
        require(data.body == Data("replacement".utf8), "failed to read native replacement")
        _ = try reply(CLIPBOARD_END_DATA, 3)

        try peer.send(CLIPBOARD_BEGIN, 4, offer + 1, 0, 0, leBytes(UInt16(1)))
        try peer.send(CLIPBOARD_FORMAT, 4, offer + 1, 0, 0, Data([1]) + Data("app.garden.test.completed".utf8))
        try peer.send(CLIPBOARD_PUBLISH, 4, offer + 1)
        let done = try reply(CLIPBOARD_DONE, 4)
        require(done.body == Data([UInt8(CLIPBOARD_OK)]) && released, "replaced owner was retained")
        let completed = try process("completed")
        let r = try peer.read()
        require(r.op == CLIPBOARD_READ && r.session == peer.session && r.offer == offer + 1 &&
                r.item == 0 && r.format == 0 && r.request & 0x80000000 != 0, "missing final native read")
        try peer.send(CLIPBOARD_DATA, r.request, r.offer, r.item, r.format, Data("complete".utf8))
        try peer.send(CLIPBOARD_END_DATA, r.request, r.offer, r.item, r.format)
        try peer.closeSession()
        completed.waitUntilExit()
        require(completed.terminationStatus == 0, "disconnect overrode a previously completed read")
    }

    static func run(_ bridge: ClipboardPort, _ uuid: String) throws {
        let peer = Peer(bridge)
        let helper = URL(fileURLWithPath: CommandLine.arguments[1])
        func process(_ op: String, output: FileHandle? = nil) throws -> Process {
            let p = Process()
            p.executableURL = helper
            p.arguments = [op, uuid]
            p.standardOutput = output ?? FileHandle.nullDevice
            try p.run()
            return p
        }

        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: log.path, contents: Data())
        let handle = try FileHandle(forWritingTo: log)
        let src = try process("source", output: handle)
        defer {
            src.terminate()
            src.waitUntilExit()
            try? handle.close()
            try? FileManager.default.removeItem(at: log)
        }
        func events() throws -> [String] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        while try events().isEmpty { usleep(5000) }
        let formats = [["public.utf8-plain-text", "app.garden.test.one"],
                       ["app.garden.test.two", "public.utf8-plain-text"]]
        func gesture() -> Data {
            let t = DispatchQueue.main.sync { bridge.arm(whileActive: { true }) }
            return leBytes(UInt64(t))
        }
        func open(_ request: UInt32) throws -> UInt64 {
            try peer.send(CLIPBOARD_IMPORT, request, 0, 0, 0, gesture())
            let start = try peer.expect(CLIPBOARD_BEGIN, request)
            require(start.body == leBytes(UInt16(2)), "wrong count")
            for (i, fs) in formats.enumerated() {
                for (f, type) in fs.enumerated() {
                    let p = try peer.expect(CLIPBOARD_FORMAT, request)
                    require(p.item == i && p.format == f && p.offer == start.offer &&
                            p.body == Data([1]) + Data(type.utf8), "incorrect ordered types")
                }
            }
            _ = try peer.expect(CLIPBOARD_PUBLISH, request)
            return start.offer
        }
        try peer.send(CLIPBOARD_IMPORT, 1, 0, 0, 0, leBytes(UInt64(0)))
        _ = try peer.expect(CLIPBOARD_DONE, 1, CLIPBOARD_DENIED)
        let lost = gesture()
        DispatchQueue.main.sync { bridge.disarm() }
        try peer.send(CLIPBOARD_IMPORT, 2, 0, 0, 0, lost)
        _ = try peer.expect(CLIPBOARD_DONE, 2, CLIPBOARD_DENIED)

        // A rejected publication must leave the native source in place.
        try peer.send(CLIPBOARD_BEGIN, 10, 19, 0, 0, leBytes(UInt16(CLIPBOARD_ITEMS_MAX + 1)))
        _ = try peer.expect(CLIPBOARD_DONE, 10, CLIPBOARD_TOO_LARGE)
        try peer.send(CLIPBOARD_BEGIN, 9, 18, 0, 0, leBytes(UInt16(1)))
        try peer.send(CLIPBOARD_FORMAT, 9, 18, 0, 0, Data([0]) + Data("public.data".utf8))
        try peer.send(CLIPBOARD_PUBLISH, 9, 18)
        _ = try peer.expect(CLIPBOARD_DONE, 9, CLIPBOARD_INVALID)
        try peer.send(CLIPBOARD_BEGIN, 13, 22, 0, 0, leBytes(UInt16(1)))
        try peer.send(CLIPBOARD_FORMAT, 13, 22, 0, 0, Data([1]) + Data(repeating: 65, count: Int(CLIPBOARD_TYPE_MAX) + 1))
        _ = try peer.expect(CLIPBOARD_DONE, 13, CLIPBOARD_TOO_LARGE)
        try peer.send(CLIPBOARD_BEGIN, 14, 23, 0, 0, leBytes(UInt16(1)))
        try peer.send(CLIPBOARD_FORMAT, 14, 23, 0, 0, Data([1]) + Data(repeating: 0, count: Int(CLIPBOARD_TYPE_MAX) + 1))
        _ = try peer.expect(CLIPBOARD_DONE, 14, CLIPBOARD_INVALID)
        let offer = try open(3)
        let board = DispatchQueue.main.sync { NSPasteboard(name: .init("garden.test.clipboard." + uuid)) }
        let generation = DispatchQueue.main.sync { board.changeCount }
        try peer.send(CLIPBOARD_BEGIN, 12, 21, 0, 0, leBytes(UInt16(1)))
        try peer.send(CLIPBOARD_PUBLISH, 12, 21)  // the one declared item has no formats
        _ = try peer.expect(CLIPBOARD_DONE, 12, CLIPBOARD_INVALID)
        require(DispatchQueue.main.sync { board.changeCount } == generation, "a formatless item replaced the original board")
        // A second focused client can import the same generation, releasing
        // its own snapshot while the first client's promised read survives.
        let another = try open(11)
        require(offer != another, "imports share a return address")
        try peer.send(CLIPBOARD_RELEASE, 0, another)
        try require(events() == ["ready"], "enumeration materialized a representation")
        var roundTrip: [[Data]] = [[Data(), Data()], [Data(), Data()]]
        for (i, f) in [(1, 0), (1, 1), (0, 0), (0, 1)] {
            try peer.send(CLIPBOARD_READ, 4, offer, UInt16(i), UInt16(f))
            var bytes = Data()
            while true {
                let p = try peer.read()
                require(p.item == i && p.format == f && p.offer == offer && p.request == 4, "wrong reply")
                if p.op == CLIPBOARD_END_DATA { break }
                require(p.op == CLIPBOARD_DATA && !p.body.isEmpty, "missing promised data")
                bytes.append(p.body)
            }
            roundTrip[i][f] = bytes
            if i == 1 && f == 0 { try require(events() == ["ready", "provided 1 0"], "materialized an unrelated format") }
        }

        let change = try process("replace")
        change.waitUntilExit()
        try peer.send(CLIPBOARD_READ, 5, offer, 0, 1)
        _ = try peer.expect(CLIPBOARD_DONE, 5, CLIPBOARD_STALE)

        let export: UInt64 = 93
        try peer.send(CLIPBOARD_BEGIN, 6, export, 0, 0, leBytes(UInt16(2)))
        for (i, fs) in formats.enumerated() {
            for (f, id) in fs.enumerated() {
                let eager = id == "public.utf8-plain-text"
                try peer.send(CLIPBOARD_FORMAT, 6, export, UInt16(i), UInt16(f), Data([eager ? 0 : 1]) + Data(id.utf8))
                if eager {
                    try peer.send(CLIPBOARD_DATA, 6, export, UInt16(i), UInt16(f), roundTrip[i][f])
                    try peer.send(CLIPBOARD_END_DATA, 6, export, UInt16(i), UInt16(f))
                }
            }
        }
        try peer.send(CLIPBOARD_PUBLISH, 6, export)
        _ = try peer.expect(CLIPBOARD_DONE, 6, CLIPBOARD_OK)
        let list = try process("list")
        list.waitUntilExit()
        require(list.terminationStatus == 0, "native offer enumeration failed")
        func supply(_ expectedItem: Int, _ expectedFormat: Int) throws {
            let p = try peer.read()
            require(p.op == CLIPBOARD_READ && p.request & 0x80000000 != 0 && p.offer == export &&
                    p.item == expectedItem && p.format == expectedFormat, "unexpected provider request \(p)")
            let bytes = roundTrip[expectedItem][expectedFormat]
            for offset in stride(from: 0, to: bytes.count, by: 3000) {
                try peer.send(CLIPBOARD_DATA, p.request, export, p.item, p.format,
                              bytes.subdata(in: offset..<min(offset + 3000, bytes.count)))
            }
            try peer.send(CLIPBOARD_END_DATA, p.request, export, p.item, p.format)
        }
        let select = try process("second")
        try supply(1, 0)
        select.waitUntilExit()
        require(select.terminationStatus == 0, "native selected promised bytes differ")
        let all = try process("all")
        try supply(0, 1)
        all.waitUntilExit()
        require(all.terminationStatus == 0, "round trip lost bytes")
        // Publish another offer with an empty eager value and a promise whose
        // owner closes before the paste. The empty value stays usable.
        let orphan: UInt64 = export + 1
        try peer.send(CLIPBOARD_BEGIN, 7, orphan, 0, 0, leBytes(UInt16(2)))
        for (i, fs) in formats.enumerated() {
            for (f, id) in fs.enumerated() {
                let eager = id == "public.utf8-plain-text"
                try peer.send(CLIPBOARD_FORMAT, 7, orphan, UInt16(i), UInt16(f), Data([eager ? 0 : 1]) + Data(id.utf8))
                if eager { try peer.send(CLIPBOARD_END_DATA, 7, orphan, UInt16(i), UInt16(f)) }
            }
        }
        try peer.send(CLIPBOARD_PUBLISH, 7, orphan)
        _ = try peer.expect(CLIPBOARD_RELEASE, 0)
        _ = try peer.expect(CLIPBOARD_DONE, 7, CLIPBOARD_OK)
        // A genuine provider-gone reply reaches the pending AppKit callback.
        let emptyAndGone = try process("orphan")
        let missing = try peer.read()
        require(missing.op == CLIPBOARD_READ && missing.offer == orphan, "unfulfilled promise not requested")
        try peer.send(CLIPBOARD_DONE, missing.request, orphan, missing.item, missing.format, Data([UInt8(CLIPBOARD_GONE)]))
        emptyAndGone.waitUntilExit()
        require(emptyAndGone.terminationStatus == 0, "empty bytes and unavailable promise differ")
        try peer.closeSession()
        // Barrier: the reader has dispatched close and the main thread
        // has retired this provider before the next native request.
        try peer.send(CLIPBOARD_IMPORT, 8, 0, 0, 0, leBytes(UInt64(0)))
        _ = try peer.expect(CLIPBOARD_DONE, 8, CLIPBOARD_DENIED)
        let closed = try process("orphan")
        closed.waitUntilExit()
        require(closed.terminationStatus == 0, "closing a session lost its eager bytes")
        // A zero-item offer intentionally clears the board. The eager empty
        // representation above, in contrast, was readable as zero bytes.
        let clearing = Peer(bridge, session: 8)
        try clearing.send(CLIPBOARD_BEGIN, 1, 1, 0, 0, leBytes(UInt16(0)))
        try clearing.send(CLIPBOARD_PUBLISH, 1, 1)
        _ = try clearing.expect(CLIPBOARD_DONE, 1, CLIPBOARD_OK)
        require(DispatchQueue.main.sync { board.pasteboardItems?.isEmpty == true }, "empty offer did not clear the board")
        try clearing.closeSession()
        try clearing.send(CLIPBOARD_IMPORT, 2, 0, 0, 0, leBytes(UInt64(0)))
        _ = try clearing.expect(CLIPBOARD_DONE, 2, CLIPBOARD_DENIED)
        try timeouts(Peer(bridge, session: 9), process: { try process($0) }, gesture: gesture)
        let release = try process("release")
        release.waitUntilExit()
    }

    static func main() {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let board = NSPasteboard(name: .init("garden.test.clipboard." + id))
        let port = ClipboardPort(pasteboard: board)
        port.start()
        alarm(90)
        DispatchQueue.global().async {
            do { try run(port, id); print("clipboard: two native processes, ordered types, lazy round trip, stale offer, denied paste and eight cancelled native requests: ok"); exit(0) }
            catch { fatalError("clipboard test: \(error)") }
        }
        RunLoop.main.run()
    }
}
