// The Mac adapter for cell/clipboard.h. AppKit owns pasteboard objects on
// the main thread. The port reader can fulfill a synchronous AppKit promise
// while that thread is inside provideDataForType.
import AppKit
import Foundation
import Virtualization

private func le<T: FixedWidthInteger>(_ value: T) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
}

private extension Data {
    func little<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

struct ClipboardPacket {
    var session: UInt64
    var op: UInt8
    var request: UInt32
    var offer: UInt64
    var item: UInt16 = 0
    var format: UInt16 = 0
    var body = Data()

    init(session: UInt64, op: UInt8, request: UInt32, offer: UInt64 = 0,
         item: UInt16 = 0, format: UInt16 = 0, body: Data = Data()) {
        self.session = session
        self.op = op
        self.request = request
        self.offer = offer
        self.item = item
        self.format = format
        self.body = body
    }

    init?(bytes: Data) {
        guard bytes.count >= 8 + CLIPBOARD_HEADER, bytes.count <= CLIPBOARD_FRAME_MAX - 2 else { return nil }
        session = bytes.little(UInt64.self, at: 0)
        op = bytes[8]
        request = bytes.little(UInt32.self, at: 9)
        offer = bytes.little(UInt64.self, at: 13)
        item = bytes.little(UInt16.self, at: 21)
        format = bytes.little(UInt16.self, at: 23)
        body = Data(bytes.dropFirst(25))
    }

    func frame() -> Data {
        var out = withUnsafeBytes(of: UInt16(25 + body.count).bigEndian) { Data($0) }
        out.append(le(session))
        out.append(op)
        out.append(le(request))
        out.append(le(offer))
        out.append(le(item))
        out.append(le(format))
        out.append(body)
        return out
    }

    func with(_ op: Int32, _ body: Data = Data()) -> Self {
        var reply = self
        reply.op = UInt8(op)
        reply.body = body
        return reply
    }
}

private final class StagedRepresentation {
    let type: NSPasteboard.PasteboardType
    let promised: Bool
    var data = Data()
    var complete: Bool
    init(_ type: NSPasteboard.PasteboardType, promised: Bool) {
        self.type = type
        self.promised = promised
        self.complete = promised
    }
}

private final class StagedClipboard {
    let begin: ClipboardPacket
    var items: [[StagedRepresentation]]
    var lastItem = 0
    var total = 0
    init(_ begin: ClipboardPacket, count: Int) {
        self.begin = begin
        items = Array(repeating: [], count: count)
    }

    func append(_ packet: ClipboardPacket) -> UInt8 {
        let i = Int(packet.item), f = Int(packet.format)
        guard items.indices.contains(i) else { return UInt8(CLIPBOARD_INVALID) }
        if packet.op == CLIPBOARD_FORMAT {
            guard i >= lastItem, f == items[i].count,
                  items[lastItem].last?.complete != false,
                  let mode = packet.body.first, mode <= 1,
                  packet.body.count >= 2,
                  let id = String(data: packet.body.dropFirst(), encoding: .utf8), !id.utf8.contains(0),
                  !items[i].contains(where: { $0.type.rawValue.utf8.elementsEqual(id.utf8) })
            else { return UInt8(CLIPBOARD_INVALID) }
            guard f < CLIPBOARD_FORMATS_MAX, packet.body.count <= 1 + CLIPBOARD_TYPE_MAX else { return UInt8(CLIPBOARD_TOO_LARGE) }
            items[i].append(StagedRepresentation(.init(id), promised: mode == 1))
            lastItem = i
        } else {
            guard i == lastItem, f + 1 == items[i].count, let rep = items[i].last, !rep.complete
            else { return UInt8(CLIPBOARD_INVALID) }
            if packet.op == CLIPBOARD_DATA {
                guard !packet.body.isEmpty else { return UInt8(CLIPBOARD_INVALID) }
                guard total + packet.body.count <= CLIPBOARD_BYTES_MAX else { return UInt8(CLIPBOARD_TOO_LARGE) }
                rep.data.append(packet.body)
                total += packet.body.count
            } else {
                guard packet.op == CLIPBOARD_END_DATA, packet.body.isEmpty else { return UInt8(CLIPBOARD_INVALID) }
                rep.complete = true
            }
        }
        return UInt8(CLIPBOARD_OK)
    }
}

private struct ImportedClipboard {
    let session: UInt64
    let generation: Int
    let items: [NSPasteboardItem]
    let types: [[NSPasteboard.PasteboardType]]
}

// All pending native reads are bounded, including the data held across requests.
private final class ClipboardReads {
    private final class Read {
        let packet: ClipboardPacket
        var bytes = Data()
        var status: UInt8?
        var abandoned = false
        init(_ packet: ClipboardPacket) { self.packet = packet }
    }

    private weak var owner: GardenPasteProvider?
    private var reads: [UInt32: Read] = [:]
    private var sequence: UInt32 = 0x80000000
    private let condition = NSCondition()
    private var total = 0

    func activate(_ provider: GardenPasteProvider) {
        condition.lock()
        owner = provider
        condition.unlock()
    }

    func fetch(_ provider: GardenPasteProvider, item: UInt16, format: UInt16,
               send: (ClipboardPacket) -> Void) -> Data? {
        condition.lock()
        guard owner === provider, reads.count < CLIPBOARD_REQUESTS_MAX else { condition.unlock(); return nil }
        repeat { sequence = (sequence &+ 1) | 0x80000000 } while reads[sequence] != nil
        let req = sequence
        let r = Read(.init(session: provider.session, op: UInt8(CLIPBOARD_READ), request: req, offer: provider.offer,
                           item: item, format: format))
        reads[req] = r
        // Enqueue the READ before another thread can retire its offer.
        send(r.packet)
        defer {
            total -= r.bytes.count
            reads.removeValue(forKey: req)
            condition.unlock()
        }
        let until = Date(timeIntervalSinceNow: 5)
        while r.status == nil && condition.wait(until: until) {}
        if r.status == nil || r.abandoned {
            // Retire the remote route before this capacity is available to
            // another native paste. A terminal reply already recorded wins.
            send(r.packet.with(CLIPBOARD_CANCEL))
        }
        return r.status == UInt8(CLIPBOARD_OK) ? r.bytes : nil
    }

    func receive(_ p: ClipboardPacket) {
        condition.lock()
        defer { condition.unlock() }
        guard let r = reads[p.request], r.status == nil, r.packet.session == p.session,
              r.packet.offer == p.offer, r.packet.item == p.item, r.packet.format == p.format else { return }
        switch Int32(p.op) {
        case CLIPBOARD_DATA:
            if p.body.isEmpty { r.status = UInt8(CLIPBOARD_INVALID) }
            else if total + p.body.count > CLIPBOARD_BYTES_MAX { r.status = UInt8(CLIPBOARD_TOO_LARGE) }
            else { r.bytes.append(p.body); total += p.body.count }
            r.abandoned = r.status != nil
        case CLIPBOARD_END_DATA:
            r.status = UInt8(p.body.isEmpty ? CLIPBOARD_OK : CLIPBOARD_INVALID)
        case CLIPBOARD_DONE:
            r.status = p.body.count == 1 && p.body[0] != 0 ? p.body[0] : UInt8(CLIPBOARD_INVALID)
        default:
            r.status = UInt8(CLIPBOARD_INVALID)
            r.abandoned = true
        }
        if r.status != nil { condition.broadcast() }
    }

    func close(_ session: UInt64?) {
        condition.lock()
        if session == nil || owner?.session == session { owner = nil }
        for r in reads.values where r.status == nil && (session == nil || r.packet.session == session) {
            r.status = UInt8(CLIPBOARD_GONE)
        }
        condition.broadcast()
        condition.unlock()
    }
}

private final class GardenPasteProvider: NSObject, NSPasteboardItemDataProvider {
    let session: UInt64
    let offer: UInt64
    private weak var bridge: ClipboardPort?
    var formats: [ObjectIdentifier: (UInt16, [Data: UInt16])] = [:]
    init(_ bridge: ClipboardPort, _ packet: ClipboardPacket) {
        self.bridge = bridge
        session = packet.session
        offer = packet.offer
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard let bridge, let (i, types) = formats[ObjectIdentifier(item)],
              let f = types[Data(type.rawValue.utf8)],
              let bytes = bridge.fulfill(self, i, f) else { return }
        item.setData(bytes, forType: type)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        DispatchQueue.main.async { [weak self] in
            if let self { bridge?.finished(self) }
        }
    }
}

final class ClipboardPort {
    private let board: NSPasteboard
    let toGuest = Pipe()
    let fromGuest = Pipe()
    private let writer = DispatchQueue(label: "Garden clipboard output")
    private let reads = ClipboardReads()
    private var staged: [UInt64: StagedClipboard] = [:]
    private var imports: [UInt64: ImportedClipboard] = [:]
    private var published: GardenPasteProvider?
    private var nextOffer: UInt64 = 0
    private var ticket: UInt32 = 0
    private var ticketGeneration = 0
    private var expiry: TimeInterval = 0
    private var windowActive: (() -> Bool)?
    // Maximum main-thread operations the guest reader can place ahead of itself.
    private let space = DispatchSemaphore(value: 16)

    init(pasteboard: NSPasteboard) { board = pasteboard }

    func port() -> VZVirtioConsolePortConfiguration {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-clipboard"
        port.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: toGuest.fileHandleForReading,
                                                          fileHandleForWriting: fromGuest.fileHandleForWriting)
        start()
        return port
    }

    func arm(in window: NSWindow) -> UInt32 {
        arm { [weak window] in window?.isKeyWindow == true }
    }

    func arm(whileActive: @escaping () -> Bool) -> UInt32 {
        dispatchPrecondition(condition: .onQueue(.main))
        ticket = UInt32.random(in: 1...UInt32.max)
        ticketGeneration = board.changeCount
        expiry = ProcessInfo.processInfo.systemUptime + 1
        windowActive = whileActive
        return ticket
    }

    func disarm() {
        dispatchPrecondition(condition: .onQueue(.main))
        ticket = 0
        windowActive = nil
        imports.removeAll()
    }

    func reset() {
        reads.close(nil)
        DispatchQueue.main.async { [self] in
            disarm()
            staged.removeAll()
            reads.close(nil)
            published = nil
        }
    }

    private func send(_ packet: ClipboardPacket) {
        writer.async { [toGuest] in
            try? toGuest.fileHandleForWriting.write(contentsOf: packet.frame())
        }
    }

    private func sendData(_ data: Data, reply: ClipboardPacket) {
        writer.async { [toGuest] in
            do {
                for offset in stride(from: 0, to: data.count, by: Int(CLIPBOARD_CHUNK_MAX)) {
                    let part = data.subdata(in: offset..<min(offset + Int(CLIPBOARD_CHUNK_MAX), data.count))
                    try toGuest.fileHandleForWriting.write(contentsOf: reply.with(CLIPBOARD_DATA, part).frame())
                }
                try toGuest.fileHandleForWriting.write(contentsOf: reply.with(CLIPBOARD_END_DATA).frame())
            } catch { return }
        }
    }

    fileprivate func fulfill(_ provider: GardenPasteProvider, _ item: UInt16, _ format: UInt16) -> Data? {
        reads.fetch(provider, item: item, format: format, send: send)
    }

    fileprivate func finished(_ owner: GardenPasteProvider) {
        guard published === owner else { return }
        reads.close(owner.session)
        send(.init(session: owner.session, op: UInt8(CLIPBOARD_RELEASE), request: 0, offer: owner.offer))
        published = nil
    }

    private func close(_ session: UInt64) {
        reads.close(session)
        DispatchQueue.main.async { [self] in
            imports = imports.filter { $0.value.session != session }
            staged.removeValue(forKey: session)
            if published?.session == session {
                // AppKit retains eager data. Outstanding promises now fail.
                reads.close(session)
                published = nil
            }
        }
    }

    // Each frame is independently bounded. Complete reads on this thread even
    // while AppKit waits synchronously for a promised representation.
    func start() {
        Thread { [self] in
            let input = fromGuest.fileHandleForReading
            func exact(_ count: Int) -> Data? {
                var bytes = Data()
                while bytes.count < count {
                    guard let more = try? input.read(upToCount: count - bytes.count), !more.isEmpty else { return nil }
                    bytes.append(more)
                }
                return bytes
            }
            while let size = exact(2) {
                let count = Int(size[0]) << 8 | Int(size[1])
                guard let bytes = exact(count) else { break }
                if count == 8 { close(bytes.little(UInt64.self, at: 0)); continue }
                guard let packet = ClipboardPacket(bytes: bytes), packet.session != 0 else { continue }
                if packet.request & 0x80000000 != 0 { reads.receive(packet); continue }
                space.wait()
                DispatchQueue.main.async { [self] in
                    receive(packet)
                    // A reader that never drains a reply must apply back pressure
                    // before another representation is read from the pasteboard.
                    writer.async { [space] in space.signal() }
                }
            }
            reset()
        }.start()
    }

    private func done(_ packet: ClipboardPacket, _ status: Int32) {
        send(packet.with(CLIPBOARD_DONE, Data([UInt8(status)])))
    }

    private func receive(_ p: ClipboardPacket) {
        switch Int32(p.op) {
        case CLIPBOARD_IMPORT: open(p)
        case CLIPBOARD_READ: read(p)
        case CLIPBOARD_RELEASE:
            if imports[p.offer]?.session == p.session { imports.removeValue(forKey: p.offer) }
        case CLIPBOARD_BEGIN:
            guard p.request != 0, p.offer != 0, p.body.count == 2 else { done(p, CLIPBOARD_INVALID); return }
            let count = Int(p.body.little(UInt16.self, at: 0))
            guard count <= CLIPBOARD_ITEMS_MAX,
                  staged[p.session] != nil || staged.count < CLIPBOARD_REQUESTS_MAX else { done(p, CLIPBOARD_TOO_LARGE); return }
            staged[p.session] = StagedClipboard(p, count: count)
        case CLIPBOARD_FORMAT, CLIPBOARD_DATA, CLIPBOARD_END_DATA, CLIPBOARD_PUBLISH:
            guard let s = staged[p.session], s.begin.offer == p.offer,
                  s.begin.request == p.request else { done(p, CLIPBOARD_STALE); return }
            if p.op == CLIPBOARD_PUBLISH {
                staged.removeValue(forKey: p.session)
                publish(s, p)
            } else {
                let status = s.append(p)
                if status != CLIPBOARD_OK { staged.removeValue(forKey: p.session); done(p, Int32(status)) }
            }
        default: done(p, CLIPBOARD_INVALID)
        }
    }

    private func open(_ p: ClipboardPacket) {
        guard p.offer == 0, p.body.count == 8, p.request != 0, ticket != 0,
              UInt64(ticket) == p.body.little(UInt64.self, at: 0),
              windowActive?() == true, ProcessInfo.processInfo.systemUptime <= expiry else { done(p, CLIPBOARD_DENIED); return }
        ticket = 0
        let generation = board.changeCount
        guard generation == ticketGeneration else { done(p, CLIPBOARD_STALE); return }
        guard let items = board.pasteboardItems else { done(p, CLIPBOARD_GONE); return }
        imports = imports.filter { $0.value.generation == generation }
        guard items.count <= CLIPBOARD_ITEMS_MAX, imports.count < CLIPBOARD_REQUESTS_MAX else { done(p, CLIPBOARD_TOO_LARGE); return }
        let types = items.map { $0.types }
        guard types.allSatisfy({ item in
            !item.isEmpty && item.allSatisfy { !$0.rawValue.isEmpty && !$0.rawValue.utf8.contains(0) }
        }) else { done(p, CLIPBOARD_INVALID); return }
        guard types.allSatisfy({ item in
            item.count <= CLIPBOARD_FORMATS_MAX && item.allSatisfy { $0.rawValue.utf8.count <= CLIPBOARD_TYPE_MAX }
        }) else { done(p, CLIPBOARD_TOO_LARGE); return }
        guard board.changeCount == generation else { done(p, CLIPBOARD_STALE); return }
        nextOffer &+= 1
        if nextOffer == 0 { nextOffer = 1 }
        imports[nextOffer] = ImportedClipboard(session: p.session, generation: generation, items: items, types: types)
        var reply = p.with(CLIPBOARD_BEGIN, le(UInt16(items.count)))
        reply.offer = nextOffer
        send(reply)
        for (i, itemTypes) in types.enumerated() {
            for (j, type) in itemTypes.enumerated() {
                var format = reply.with(CLIPBOARD_FORMAT, Data([1]) + Data(type.rawValue.utf8))
                format.item = UInt16(i)
                format.format = UInt16(j)
                send(format)
            }
        }
        send(reply.with(CLIPBOARD_PUBLISH))
    }

    private func read(_ p: ClipboardPacket) {
        guard p.body.isEmpty, let offer = imports[p.offer], p.session == offer.session,
              offer.generation == board.changeCount, windowActive?() == true else { done(p, CLIPBOARD_STALE); return }
        let i = Int(p.item), f = Int(p.format)
        guard offer.items.indices.contains(i), offer.types[i].indices.contains(f) else { done(p, CLIPBOARD_INVALID); return }
        let data = offer.items[i].data(forType: offer.types[i][f])
        guard board.changeCount == offer.generation, imports[p.offer]?.session == p.session,
              windowActive?() == true else { done(p, CLIPBOARD_STALE); return }
        guard let data else { done(p, CLIPBOARD_GONE); return }
        guard data.count <= CLIPBOARD_BYTES_MAX else { done(p, CLIPBOARD_TOO_LARGE); return }
        sendData(data, reply: p)
    }

    private func publish(_ stage: StagedClipboard, _ p: ClipboardPacket) {
        // AppKit silently drops an item without types. Validate every item
        // before retiring the old owner or clearing its pasteboard.
        guard p.body.isEmpty, stage.items.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.complete) }) else {
            done(p, CLIPBOARD_INVALID)
            return
        }
        let owner = GardenPasteProvider(self, p)
        var items: [NSPasteboardItem] = []
        for (i, formats) in stage.items.enumerated() {
            let item = NSPasteboardItem()
            var indices: [Data: UInt16] = [:]
            for (j, rep) in formats.enumerated() {
                let ok: Bool
                if rep.promised {
                    ok = item.setDataProvider(owner, forTypes: [rep.type])
                    indices[Data(rep.type.rawValue.utf8)] = UInt16(j)
                } else {
                    ok = item.setData(rep.data, forType: rep.type)
                }
                guard ok else { done(p, CLIPBOARD_INVALID); return }
            }
            // AppKit must be able to reproduce even opaque private type names
            // and their priority exactly before we replace the pasteboard.
            guard item.types.map({ Data($0.rawValue.utf8) }) == formats.map({ Data($0.type.rawValue.utf8) })
            else { done(p, CLIPBOARD_INVALID); return }
            owner.formats[ObjectIdentifier(item)] = (UInt16(i), indices)
            items.append(item)
        }
        if let old = published { finished(old) }
        board.clearContents()
        guard items.isEmpty || board.writeObjects(items) else { done(p, CLIPBOARD_GONE); return }
        published = owner
        reads.activate(owner)
        done(p, CLIPBOARD_OK)
    }
}
