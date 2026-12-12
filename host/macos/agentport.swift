// host/macos/agentport.swift: the agent port's bridge (docs/m6.md 2), a
// Unix socket that any number of the Mac's garden processes connect to at
// once, and a pipe each way to the port: a garden mcp an agent holds open,
// a person's commands, Garden.app's agent service (garden agent, which
// vzrun starts beside the instance, startService below).
//
// The gateway answers one request whole before it takes the next, from the
// port or from the home (docs/m6.md 3), and an answer's records do not say
// which request they answer. So the clients take turns: a client's record
// is read whole into the client's queue, the scheduler sends one request at
// a time to the guest, from each client in turn, and every record the guest
// sends belongs to the request in the guest, whose client gets it, until
// the record that ends the answer: a DONE or an ERROR, or for a PING its
// PONG. What the gateway sends unasked goes elsewhere: an EXITED to every
// client, a RUN_ASKED to the client that said it runs programs (RUNNER)
// and, when none did, back to the guest as a RAN that says no service runs
// them (cell/agent.h). The runner holds one run at most, as the gateway
// passes one at a time: when it leaves before its RAN for it, vzrun sends
// the guest a RAN of its own that says the run failed, the service gone,
// and a second RUN_ASKED while one is out it answers the same way. A
// client that goes away in the middle of its turn
// loses the rest of its answer: the records are dropped and counted, and
// the turn ends with the answer's end as any other.
//
// What a turn may take is bounded, since a turn holds every other client:
//   - a thread request (THREADS, THREAD_READ, THREAD_SAY, THREAD_SET) is
//     the home's to answer, and a home that does not answer must not hold
//     the port (docs/m6.md 3): ten seconds after it went, its client is sent
//     an ERROR of AGENT_E_LATE, and vzrun sends a PING of its own, whose
//     bytes have the gateway give the request up; every record until that
//     PING's PONG is the given-up answer's, and dropped;
//   - a source operation may say nothing for seconds, an import or a check
//     of a large tree: 120 seconds between records, 180 for a build, as garden
//     waits for them;
//   - ACTIVATE restarts the run, which may end it before its DONE: two
//     seconds, then the resync PING as above, which the next life's gateway
//     answers; one is also sent after its DONE;
//   - any other request is the gateway's, init's or Bedrock's to answer, which
//     they do within a few: 30 seconds between two records.
// A resync PING that the guest does not answer in five seconds, as when the
// run restarted under it, is sent again with a new number, until one is.
// What a client waits for its own request is the turns before it, which may
// be many and long, so vzrun tells it: while a record of a client's waits
// in its queue behind a turn of another client's, of vzrun's own RAN or a
// shot's hold, the client is sent a WAITING each second, which vzrun
// sends and the gateway never does, with the milliseconds it waited since
// the last; garden counts its own wait for an answer from its turn on
// (host/macos/cli/port.swift, portNow). Behind a resync PING nobody is
// told: a guest that answers nothing is not waited for without end.
//
// A SHOT keeps its picture in the gateway until the next SHOT, whoever asks
// (cell/agent.h), and its rows are asked for after it, a ROWS at a time. So
// a client whose SHOT counted rows holds the turns while its next record
// is a ROWS, and no longer than the shot needs: the hold ends at a record
// of another kind, at a ROWS the gateway refused, at the ROWS that read
// the shot's last row, a quarter of a second after a ROWS's answer with no
// next one (garden sends it at once), at the client's end, and five
// seconds after the SHOT whatever comes. A hold that ended lets another
// client's SHOT replace the picture, so vzrun keeps whose SHOT the kept one
// is, and answers a ROWS of any other client's itself, never sending it to
// the guest: DONE with SYS_E_BUSY, take the shot again, which garden does
// (host/macos/cli/shot.swift). Its rows would be of another picture than
// the one its SHOT took, of the same size and so passing every check.
//
// The bounds: 32 clients at once, a connection past them closed at once; 16
// records waiting in a client's queue, past which its reader waits; 64 MiB
// of answers waiting for a client that does not read, past which it is cut
// off. A record of a client's longer than the gateway takes is answered by
// vzrun with the gateway's ERROR, AGENT_E_SIZE, its payload read and
// dropped, so that it never reaches the guest.
import Foundation
import Virtualization

fileprivate let AGENT_RECORD_MAX = 0x100000
fileprivate let AGENT_PING: UInt32 = 1, AGENT_HALT: UInt32 = 8, AGENT_START: UInt32 = 11, AGENT_ACTIVATE: UInt32 = 17, AGENT_SHOT: UInt32 = 20
fileprivate let AGENT_ROWS: UInt32 = 21, AGENT_SOURCE: UInt32 = 22, AGENT_THREADS: UInt32 = 23, AGENT_THREAD_SET: UInt32 = 26
fileprivate let AGENT_RAN: UInt32 = 28, AGENT_RUNNER: UInt32 = 29, AGENT_STAGE_SOURCE: UInt32 = 35
fileprivate let AGENT_PONG: UInt32 = 101, AGENT_EXITED: UInt32 = 106, AGENT_DONE: UInt32 = 107, AGENT_ERROR: UInt32 = 108
fileprivate let AGENT_RUN_ASKED: UInt32 = 123
// vzrun's own record to a client, never the gateway's: a u32, the
// milliseconds its request waited for its turn since the last one
// (host/macos/cli/port.swift has the same number).
fileprivate let AGENT_WAITING: UInt32 = 200 // cell/agent.h keeps the number from the gateway
fileprivate let AGENT_E_SIZE: UInt32 = 2, AGENT_E_LATE: UInt32 = 5
fileprivate let AGENT_E_CLOSED: UInt32 = 6
fileprivate let AGENT_RAN_FAILED: Int32 = 1, AGENT_RAN_NOSERVICE: Int32 = 2
fileprivate let SYS_E_BUSY: Int64 = -7
fileprivate let SYS_E_CLOSED: Int64 = -8

fileprivate func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
fileprivate func le64(_ v: UInt64) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
fileprivate func record(_ type: UInt32, _ payload: [UInt8]) -> [UInt8] { le32(type) + le32(UInt32(payload.count)) + payload }
fileprivate func word(_ b: [UInt8], _ at: Int) -> UInt32 {
    UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
}
fileprivate func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func isSourceBuild(_ bytes: [UInt8]) -> Bool {
    // A selected START appends a SOURCE_BUILD to the usual agent_start.
    if word(bytes, 0) == AGENT_START { return bytes.count == 8 + 272 + 1376 }
    return bytes.count >= 12 && word(bytes, 0) == AGENT_SOURCE && word(bytes, 8) == 30
}

// The zero Blob ID fills the required where field. Source releases by owner.
private func blobReadRelease(_ owner: UInt64) -> [UInt8] {
    var q = [UInt8](repeating: 0, count: 1376) // struct source_request
    q[0] = 32 // SOURCE_BLOB_READ
    q[8] = 16 // offset and owner
    q.replaceSubrange(120..<152, with: repeatElement(UInt8(ascii: "1"), count: 32))
    return record(AGENT_SOURCE, q + le64(UInt64.max) + le64(owner))
}

struct QueuedRequest {
    let bytes: [UInt8]
    var buildRefusal: Int64
}

// A connection: its records waiting for their turn, and what goes back to
// it, written by a thread of its own so that a client that is slow to read
// never stops the reading of the guest.
final class AgentClient {
    let fd: Int32
    let number: Int
    var inbox: [QueuedRequest] = [] // whole records, under the port's lock
    weak var blobReadStream: AgentStream? // the guest whose read format was probed
    var blobReadWithOwner = false // disconnect must release even if the guest port reopened
    var gone = false // its end, or cut off: nothing more is sent to it (under the port's lock)
    var waitNoted: UInt64 = 0 // since when it waits for its turn untold, 0 while it does not (under the port's lock)
    let outLock = NSCondition()
    var out: [UInt8] = [] // under outLock
    var outClosed = false
    var ends = 0 // the reader's end and the writer's (under outLock)

    init(fd: Int32, number: Int) {
        self.fd = fd
        self.number = number
    }

    // Bytes for the client, false when it has too many waiting already and
    // is to be cut off.
    func give(_ bytes: [UInt8]) -> Bool {
        outLock.lock()
        defer { outLock.unlock() }
        if outClosed { return true }
        if out.count + bytes.count > AgentPort.outMax { return false }
        out += bytes
        outLock.signal()
        return true
    }

    func closeOut() {
        outLock.lock()
        outClosed = true
        outLock.signal()
        outLock.unlock()
    }

    // The writer: until the out side is closed and empty, or a write fails.
    func writer() {
        while true { // Bound: the connection
            outLock.lock()
            while out.isEmpty && !outClosed { outLock.wait() }
            if out.isEmpty {
                outLock.unlock()
                break
            }
            let bytes = out
            out = []
            outLock.unlock()
            if !PortBridge.writeAll(fd, bytes, bytes.count) {
                shutdown(fd, SHUT_RDWR) // the reader ends with it
                break
            }
        }
        ended()
    }

    // The reader's end or the writer's: the descriptor is closed after both,
    // so that neither works on a number another connection has by then.
    func ended() {
        outLock.lock()
        ends += 1
        let last = ends == 2
        outClosed = true
        outLock.signal()
        outLock.unlock()
        if last { close(fd) }
    }
}

// The request in the guest now: whose, of which type, and until when its
// answer may take to come; client nil for one of vzrun's own, a resync
// PING (marker) or the HALT.
struct AgentTurn {
    let client: AgentClient?
    let type: UInt32
    var deadline: UInt64
    let extends: UInt64 // each record of the answer moves the deadline this far on; 0: it does not
    var marker: UInt64 = 0 // a resync PING's eight bytes
    var ping: [UInt8] = [] // a client's PING's eight bytes, which its PONG carries back
    var acknowledgeActivation = false
    var awaitingReceipt = false
    var blobReadAfterProbe: QueuedRequest?
    var blobReadProbeAnswered = false
    var building = false
    var rowsEnd: UInt64 = 0 // a ROWS's first row and its count, added
}

// A Unix stream socket of the agent port holds a record's payload each way,
// AGENT_RECORD_MAX bytes: macOS gives
// one 8 KiB each way (net.local.stream.sendspace), and a record of a MiB
// then crosses in 128 pieces, a wake of the reader for each
// (docs/measurements/port-pulls.md). False when the socket refuses.
func agentSocketBuffers(_ fd: Int32) -> Bool {
    var size = Int32(AGENT_RECORD_MAX)
    for name in [SO_SNDBUF, SO_RCVBUF] {
        if setsockopt(fd, SOL_SOCKET, name, &size, socklen_t(MemoryLayout<Int32>.size)) != 0 { return false }
    }
    return true
}

// One open of the guest's agent device. Shutdown wakes partial reads and
// writes; their FileHandles live until the last user of this stream returns.
final class AgentStream {
    let host, guest: FileHandle
    init() {
        var fds = [Int32](repeating: -1, count: 2)
        if socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) != 0 { fail("cannot create the agent port") }
        for fd in fds {
            if fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 { fail("cannot protect the agent port descriptor") }
            if !agentSocketBuffers(fd) { fail("cannot size the agent port's buffers") }
        }
        host = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        guest = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    }
    var attachment: VZSerialPortAttachment {
        VZFileHandleSerialPortAttachment(fileHandleForReading: guest, fileHandleForWriting: guest)
    }
}

final class AgentPort {
    private(set) var stream = AgentStream()
    let lock = NSCondition() // guards everything below; broadcast when a turn may begin
    var clients: [AgentClient] = []
    var numbered = 0
    var nextClient = 0 // where the round of turns goes on
    var turn: AgentTurn? = nil
    var holder: AgentClient? = nil // took a SHOT: its ROWS go first
    var holdUntil: UInt64 = 0 // the hold ends unless the holder's next ROWS came by then
    var holdEnd: UInt64 = 0 // the hold ends then whatever comes
    var holdRows: UInt64 = 0 // the shot's rows, which SHOT's DONE counted
    var shotOwner: AgentClient? = nil // sent the last SHOT, whose picture the gateway keeps: ROWS are its alone
    var runner: AgentClient? = nil // said RUNNER: RUN_ASKED goes to it
    var runOut: [UInt8]? = nil // the id of the RUN_ASKED the runner was given and has sent no RAN for
    var own: [[UInt8]] = [] // vzrun's own records for the guest, a RAN, first in the round
    var markers: UInt64 = 0
    var pendingMarker: UInt64 = 0 // only the latest resync PING needs sending
    private var guestOpen = false
    var closing = false // halt or end: nothing more is taken or answered
    var dropped = 0 // bytes from the guest that no client was there for
    var lateCount = 0 // requests given up for their time
    var haltPassed = false // a client's HALT went to the guest: the run's end is asked for
    let writing = NSLock() // a record to the guest is written whole

    static let clientsMax = 32
    static let inboxMax = 16
    static let outMax = 64 << 20
    static let threadSeconds: UInt64 = 10
    static let sourceSeconds: UInt64 = 120
    static let activateSeconds: UInt64 = 2
    static let pingSeconds: UInt64 = 2
    static let otherSeconds: UInt64 = 30
    static let resyncSeconds: UInt64 = 5
    static let holdGapNs: UInt64 = 250_000_000 // garden sends the next ROWS at once
    static let holdSeconds: UInt64 = 5 // a full half-float shot fits in about 32 ROWS

    var haltWasAsked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return haltPassed
    }

    init(path: String) {
        signal(SIGPIPE, SIG_IGN) // a connection gone is a write error, not the end of vzrun
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        if listener < 0 { fail("agent=: cannot make a socket") }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC) // not the agent service's, which vzrun spawns
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        if bytes.count >= MemoryLayout.size(ofValue: addr.sun_path) { fail("agent=: the path is too long for a socket") }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        unlink(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound < 0 || listen(listener, Int32(AgentPort.clientsMax)) < 0 { fail("agent=: cannot listen on \(path)") }
        Thread { [self] in
            while true { // Bound: the run; each turn is one connection
                let c = accept(listener, nil, nil)
                if c < 0 { continue }
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                if !agentSocketBuffers(c) {
                    close(c)
                    continue
                }
                lock.lock()
                if closing || clients.count >= AgentPort.clientsMax {
                    lock.unlock()
                    close(c)
                    continue
                }
                numbered += 1
                let client = AgentClient(fd: c, number: numbered)
                clients.append(client)
                lock.unlock()
                Thread { client.writer() }.start()
                Thread { [self] in reader(client) }.start()
            }
        }.start()
        Thread { [self] in scheduler() }.start()
        Thread { [self, stream] in guestReader(stream) }.start()
        Thread { [self] in noter() }.start()
    }

    // The clients that wait for their turn behind another's told so, a
    // WAITING each second (above).
    func noter() {
        while true { // Bound: the run
            usleep(250_000)
            lock.lock()
            if closing {
                lock.unlock()
                return
            }
            let t = now()
            let busy = (turn.map { $0.client != nil || $0.marker == 0 } ?? false) || holder != nil
            for c in clients where !c.gone {
                if c.inbox.isEmpty || !busy || c === turn?.client || c === holder {
                    c.waitNoted = 0
                } else if c.waitNoted == 0 {
                    c.waitNoted = t
                } else if t - c.waitNoted >= 1_000_000_000 {
                    if !c.give(record(AGENT_WAITING, le32(UInt32(min((t - c.waitNoted) / 1_000_000, 60_000))))) { cutOff(c) }
                    c.waitNoted = t
                }
            }
            lock.unlock()
        }
    }

    // ---- The clients' records ----

    // A client's records into its queue, whole, until it closes; then it is
    // gone, and its descriptor closed once its writer is done with it.
    func reader(_ c: AgentClient) {
        var header = [UInt8](repeating: 0, count: 8)
        while true { // Bound: the connection's bytes
            if !readAll(c.fd, &header, 8) { break }
            let type = word(header, 0), size = Int(word(header, 4))
            if size > AGENT_RECORD_MAX {
                // the gateway's refusal, said here: its header, the reason, 0
                if !c.give(record(AGENT_ERROR, header + le32(AGENT_E_SIZE) + le32(0))) || !skip(c.fd, size) { break }
                continue
            }
            var payload = [UInt8](repeating: 0, count: size)
            if size > 0 && !readAll(c.fd, &payload, size) { break }
            if type == AGENT_RUNNER && size == 0 {
                runnerAsked(c)
                continue
            }
            lock.lock()
            // A receipt ends the active turn and never enters the inbox.
            // That turn must finish before the scheduler can free a slot.
            let receipt = type == AGENT_ACTIVATE && size == 0
            while !receipt && c.inbox.count >= AgentPort.inboxMax && !closing { lock.wait() }
            if closing {
                lock.unlock()
                break
            }
            let bytes = header + payload
            var refusal: Int64 = 0
            if isSourceBuild(bytes) {
                if !guestOpen { refusal = SYS_E_CLOSED }
                else if turn?.building == true || clients.contains(where: { client in
                    client.inbox.contains { $0.buildRefusal == 0 && isSourceBuild($0.bytes) }
                }) { refusal = SYS_E_BUSY }
            }
            if receipt {
                // This socket has read its commit reply. The scheduler forwards
                // the receipt even if the CLI closes the socket immediately.
                if turn?.awaitingReceipt == true && turn?.client === c {
                    resync(acknowledgeActivation: true)
                } else if !c.give(record(AGENT_DONE, le32(type) + le32(0) + le64(UInt64.max))) {
                    cutOff(c)
                }
            } else if refusal != 0 && c.inbox.isEmpty && turn?.client !== c {
                finishSource(c, refusal, type: type)
            } else {
                c.inbox.append(QueuedRequest(bytes: bytes, buildRefusal: refusal))
            }
            lock.broadcast()
            lock.unlock()
        }
        lock.lock()
        if turn?.awaitingReceipt == true && turn?.client === c { resync() }
        c.gone = true
        c.inbox = []
        clients.removeAll { $0 === c }
        if c.blobReadWithOwner { own.append(blobReadRelease(UInt64(c.number))) }
        if runner === c {
            runner = nil
            if let id = runOut { ownRan(id, AGENT_RAN_FAILED, "the agent service went away before it said what became of the run") }
            runOut = nil
        }
        if holder === c { holder = nil }
        if shotOwner === c { shotOwner = nil }
        lock.broadcast()
        lock.unlock()
        c.ended() // the writer writes what waits, and ends
    }

    func guestPort(open: Bool) {
        lock.lock()
        guestOpen = open
        if !open {
            let old = stream
            stream = AgentStream()
            shutdown(old.host.fileDescriptor, SHUT_RDWR)
            Thread { [self, stream] in guestReader(stream) }.start()
            for c in clients {
                for i in c.inbox.indices where isSourceBuild(c.inbox[i].bytes) {
                    c.inbox[i].buildRefusal = SYS_E_CLOSED
                }
            }
            // A reply on the discarded stream can never finish its turn.
            // A source request has its own closed status. Other clients
            // get a bridge error: only the guest can attest the outcome.
            holder = nil
            shotOwner = nil
            if !closing {
                if let t = turn, let c = t.client, !c.gone {
                    if t.type == AGENT_SOURCE {
                        finishSource(c, SYS_E_CLOSED)
                    } else {
                        let error = le32(t.type) + le32(0) + le32(AGENT_E_CLOSED) + le32(0)
                        if !c.give(record(AGENT_ERROR, error)) { cutOff(c) }
                    }
                }
                resync()
            }
        } else if let t = turn, t.marker != 0 {
            // The closed port may have dropped the previous marker.
            resync()
        }
        lock.broadcast()
        lock.unlock()
    }

    private func finishSource(_ c: AgentClient, _ status: Int64, type: UInt32 = AGENT_SOURCE) {
        if !c.give(record(AGENT_DONE, le32(type) + le32(0) + le64(UInt64(bitPattern: status)))) {
            cutOff(c)
        }
    }

    // RUNNER, which vzrun answers and the gateway never sees: the client is
    // the one RUN_ASKED goes to, DONE 0, unless another holds that, DONE
    // SYS_E_BUSY.
    func runnerAsked(_ c: AgentClient) {
        lock.lock()
        let taken = runner != nil && runner !== c
        if !taken { runner = c }
        lock.unlock()
        let result: Int64 = taken ? SYS_E_BUSY : 0
        _ = c.give(record(AGENT_DONE, le32(AGENT_RUNNER) + le32(0) + le64(UInt64(bitPattern: result))))
    }

    func readAll(_ fd: Int32, _ buf: inout [UInt8], _ n: Int) -> Bool {
        var done = 0
        while done < n {
            let got = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + done, n - done) }
            if got <= 0 { return false }
            done += got
        }
        return true
    }

    func skip(_ fd: Int32, _ n: Int) -> Bool {
        var left = n
        var buf = [UInt8](repeating: 0, count: 65536)
        while left > 0 { // Bound: the record's size
            let got = read(fd, &buf, min(left, buf.count))
            if got <= 0 { return false }
            left -= got
        }
        return true
    }

    // ---- The turns ----

    // How long the answer to a request of type may take.
    static func limits(_ type: UInt32, building: Bool) -> (first: UInt64, extends: UInt64) {
        let s: UInt64 = 1_000_000_000
        switch type {
        case AGENT_THREADS...AGENT_THREAD_SET: return (threadSeconds * s, 0)
        case AGENT_SOURCE where building: return (180 * s, 180 * s)
        case AGENT_SOURCE: return (sourceSeconds * s, sourceSeconds * s)
        case AGENT_STAGE_SOURCE: return (2550 * s, otherSeconds * s) // 120 s lookup, 16 × 150 s builds, 30 s to commit
        case AGENT_START: return (260 * s, 0) // build and up to nine resource lookups
        case AGENT_ACTIVATE: return (activateSeconds * s, 0)
        case AGENT_PING: return (pingSeconds * s, 0)
        default: return (otherSeconds * s, otherSeconds * s)
        }
    }

    // One request at a time to the guest: vzrun's own first, then the
    // holder of a shot's ROWS, then a record of each client in turn.
    func scheduler() {
        while true { // Bound: the run
            lock.lock()
            var next: (client: AgentClient?, request: QueuedRequest)? = nil
            var probed = false
            while next == nil { // each wait ends at a request, a marker or a deadline
                if closing {
                    lock.unlock()
                    return
                }
                if pendingMarker != 0 { break }
                let n = now() // one sample: a second one past the deadline would make the difference wrap
                if var t = turn {
                    if t.blobReadProbeAnswered, let read = t.blobReadAfterProbe, let c = t.client {
                        turn = nil
                        if !c.gone {
                            next = (c, read)
                            probed = true
                        }
                        continue
                    }
                    let left = t.deadline > n ? t.deadline - n : 0
                    if left == 0 {
                        expire(&t) // under the lock; sets turn anew
                        continue
                    }
                    lock.wait(until: Date().addingTimeInterval(Double(left) / 1e9))
                    continue
                }
                next = pick()
                if next == nil {
                    if holder != nil {
                        let left = holdUntil > n ? holdUntil - n : 0
                        if left == 0 { holder = nil } else { lock.wait(until: Date().addingTimeInterval(Double(left) / 1e9)) }
                    } else {
                        lock.wait()
                    }
                }
            }
            if pendingMarker != 0 {
                let marker = pendingMarker
                pendingMarker = 0
                let current = stream
                // Forward the client's receipt before the new guest stream answers the marker.
                let receipt = turn?.acknowledgeActivation == true ? record(AGENT_ACTIVATE, []) : []
                lock.unlock()
                send(receipt + record(AGENT_PING, le64(marker)), current)
                continue
            }
            var readAfterProbe: QueuedRequest?
            var bytes = next!.request.bytes
            if let c = next!.client, bytes.count >= 12,
               word(bytes, 0) == AGENT_SOURCE, word(bytes, 8) == 32 { // SOURCE_BLOB_READ
                // On the socket the text is one offset. Stamp the connection
                // here so a client can only release its own guest-side grant.
                let offsetAt = 8 + 1376 // agent_header and source_request
                guard bytes.count == offsetAt + 8, word(bytes, 16) == 8 else {
                    finishSource(c, -1)
                    lock.broadcast()
                    lock.unlock()
                    continue
                }
                let offset = UInt64(word(bytes, offsetAt)) | UInt64(word(bytes, offsetAt + 4)) << 32
                if !probed && (offset == 0 || c.blobReadStream !== stream) {
                    // A release for an unassigned owner has no side effects. Old
                    // packaged Source refuses its size before looking up the ID.
                    readAfterProbe = next!.request
                    bytes = blobReadRelease(UInt64.max)
                } else if c.blobReadWithOwner {
                    bytes.replaceSubrange(4..<8, with: le32(UInt32(offsetAt - 8 + 16)))
                    bytes.replaceSubrange(16..<20, with: le32(16))
                    bytes += le64(UInt64(c.number))
                } else if offset == UInt64.max {
                    // The offset-only Source holds no reader to release.
                    finishSource(c, 0)
                    lock.broadcast()
                    lock.unlock()
                    continue
                }
            }
            let refusal = isSourceBuild(bytes) && !guestOpen ? SYS_E_CLOSED : next!.request.buildRefusal
            if refusal != 0, let c = next!.client {
                finishSource(c, refusal, type: word(bytes, 0))
                lock.broadcast()
                lock.unlock()
                continue
            }
            let type = word(bytes, 0)
            if type == AGENT_ROWS, let c = next!.client, c !== shotOwner {
                // another client's SHOT replaced the picture this one took (above)
                if !c.give(record(AGENT_DONE, le32(AGENT_ROWS) + le32(0) + le64(UInt64(bitPattern: SYS_E_BUSY)))) { cutOff(c) }
                if holder === c { holder = nil }
                lock.broadcast()
                lock.unlock()
                continue
            }
            if type == AGENT_SHOT { shotOwner = next!.client }
            let ack = type == AGENT_ACTIVATE && bytes.count == 44 && word(bytes, 40) == 1 // INIT_ACTIVATE_ACK
            let building = isSourceBuild(bytes)
            let l = AgentPort.limits(type, building: building)
            // Wait for the durable commit when the client asked for its result.
            let first = ack ? AgentPort.otherSeconds * 1_000_000_000 : l.first
            turn = AgentTurn(client: next!.client, type: type, deadline: now() + first,
                             extends: l.extends, acknowledgeActivation: ack)
            turn!.blobReadAfterProbe = readAfterProbe
            turn!.building = building
            if type == AGENT_PING { turn!.ping = Array(bytes[8...]) }
            if type == AGENT_ROWS && bytes.count == 16 { turn!.rowsEnd = UInt64(word(bytes, 8)) + UInt64(word(bytes, 12)) }
            if next!.client != nil && type == AGENT_HALT && bytes.count == 8 { haltPassed = true }
            // The gateway accepts a 24-byte agent_ran plus up to AGENT_RAN_TEXT_MAX
            // bytes (cell/agent.h). A refused record leaves disconnect recovery armed.
            if type == AGENT_RAN && (8 + 24...4000).contains(bytes.count) && runOut == Array(bytes[8..<12]) {
                runOut = nil
            }
            lock.broadcast() // a reader that waited for room in its queue
            let current = stream
            lock.unlock()
            send(bytes, current)
        }
    }

    // The next request, taken from its queue, or nil; under the lock.
    func pick() -> (client: AgentClient?, request: QueuedRequest)? {
        if !own.isEmpty { return (nil, QueuedRequest(bytes: own.removeFirst(), buildRefusal: 0)) }
        if let h = holder {
            if h.gone || now() >= holdEnd {
                holder = nil
            } else if let first = h.inbox.first {
                if word(first.bytes, 0) != AGENT_ROWS { holder = nil } // the hold ends; the record is served all the same
                return (h, h.inbox.removeFirst())
            } else if now() < holdUntil {
                return nil
            } else {
                holder = nil
            }
        }
        if clients.isEmpty { return nil }
        for k in 0..<clients.count {
            let c = clients[(nextClient + k) % clients.count]
            if !c.inbox.isEmpty {
                nextClient = (nextClient + k + 1) % clients.count
                return (c, c.inbox.removeFirst())
            }
        }
        return nil
    }

    // A turn past its time, under the lock: its client told, and a resync
    // PING of vzrun's own in its place, whose PONG ends the given-up answer.
    // A PING is the exception: one sent before the guest opened its port is
    // dropped by the guest's kernel, as every boot's first are, and its PONG
    // never comes; its turn simply ends, and a PONG that comes late is
    // dropped as one no turn asked for (route).
    func expire(_ t: inout AgentTurn) {
        if t.awaitingReceipt, let c = t.client {
            // A client which has not acknowledged in time must reconnect and
            // activate again. Its old socket cannot authorize a later restart.
            shutdown(c.fd, SHUT_RDWR)
            resync()
            return
        }
        if t.type == AGENT_PING && t.client != nil {
            turn = nil
            lock.broadcast()
            return
        }
        if let c = t.client {
            lateCount += 1
            let header = [UInt8](le32(t.type)) + le32(0) // the request's type; its size is not kept
            if !c.gone { _ = c.give(record(AGENT_ERROR, header + le32(AGENT_E_LATE) + le32(0))) }
            FileHandle.standardError.write(
                "vzrun: agent: a request of type \(t.type) had no whole answer in its time: given up, and its client told\n".data(using: .utf8)!)
        }
        resync()
    }

    // Reserve the next turn for a PING. The single scheduler writes it after
    // the old request, even when the guest closes and reopens between them.
    func resync(acknowledgeActivation: Bool = false) {
        markers += 1
        let marker = 0x7a72_756e_0000_0000 | markers // "vzrun"'s bytes and a count
        turn = AgentTurn(client: nil, type: AGENT_PING, deadline: now() + AgentPort.resyncSeconds * 1_000_000_000, extends: 0, marker: marker, acknowledgeActivation: acknowledgeActivation)
        pendingMarker = marker
        lock.broadcast()
    }

    func send(_ bytes: [UInt8], _ current: AgentStream) {
        writing.lock()
        defer { writing.unlock() }
        if !PortBridge.writeAll(current.host.fileDescriptor, bytes, bytes.count) {
            checkClosed(current)
        }
    }

    private func checkClosed(_ closed: AgentStream) {
        lock.lock()
        defer { lock.unlock() }
        if closed === stream && !closing { fail("the agent port's stream is closed") }
    }

    // ---- The guest's records ----

    // The guest's bytes as records, each to whom it is for.
    func guestReader(_ current: AgentStream) {
        let fd = current.host.fileDescriptor
        var header = [UInt8](repeating: 0, count: 8)
        while true { // Bound: the run
            if !readAll(fd, &header, 8) { break }
            let type = word(header, 0), size = Int(word(header, 4))
            if size > AGENT_RECORD_MAX { // the gateway sends none; its bytes are passed over
                FileHandle.standardError.write("vzrun: agent: a record of \(size) bytes from the guest, passed over\n".data(using: .utf8)!)
                if !skip(fd, size) { break }
                lock.lock()
                dropped += 8 + size
                lock.unlock()
                continue
            }
            var payload = [UInt8](repeating: 0, count: size)
            if size > 0 && !readAll(fd, &payload, size) { break }
            route(type, header + payload, current)
        }
        checkClosed(current)
    }

    func route(_ type: UInt32, _ bytes: [UInt8], _ current: AgentStream) {
        lock.lock()
        defer { lock.unlock() }
        if closing || current !== stream {
            dropped += bytes.count
            return
        }
        switch type {
        case AGENT_EXITED:
            for c in clients where !c.gone { if !c.give(bytes) { cutOff(c) } }
            return
        case AGENT_RUN_ASKED:
            if bytes.count < 12 {
                dropped += bytes.count
                return
            }
            let id = Array(bytes[8..<12])
            if let r = runner, !r.gone, runOut == nil {
                runOut = id
                if !r.give(bytes) { cutOff(r) }
            } else if runner != nil && runOut != nil {
                // The gateway passes one run at a time; a second is answered here
                // all the same, so that the runner never holds more than one.
                ownRan(id, AGENT_RAN_FAILED, "a run is out already: the agent service runs one at a time")
            } else {
                // No service runs programs: said back to the gateway, which tells the home.
                ownRan(id, AGENT_RAN_NOSERVICE, "")
            }
            return
        default: break
        }
        guard var t = turn else {
            dropped += bytes.count
            return
        }
        // A PONG ends the PING it carries back, a client's or a resync's;
        // any other is one whose turn ended, and is dropped.
        if type == AGENT_PONG {
            let carried = Array(bytes[8...])
            if t.client == nil && t.marker != 0 && carried == le64(t.marker) {
                turn = nil
                lock.broadcast()
            } else if let c = t.client, t.type == AGENT_PING && carried == t.ping {
                if !c.gone && !c.give(bytes) { cutOff(c) }
                turn = nil
                lock.broadcast()
            } else {
                dropped += bytes.count
            }
            return
        }
        let ends = type == AGENT_DONE || type == AGENT_ERROR
        guard let c = t.client else {
            // vzrun's own: during a resync what comes is a given-up answer's;
            // a RAN's DONE or ERROR ends it.
            dropped += bytes.count
            if t.marker == 0 && ends {
                turn = nil
                lock.broadcast()
            }
            return
        }
        if t.blobReadAfterProbe != nil {
            guard ends else { return } // the probe has no client output
            if type == AGENT_DONE && bytes.count == 24 && word(bytes, 8) == AGENT_SOURCE {
                let status = UInt64(word(bytes, 16)) | UInt64(word(bytes, 20)) << 32
                if status == 0 || status == UInt64.max { // supported or SYS_E_INVALID
                    c.blobReadStream = current
                    c.blobReadWithOwner = status == 0
                    t.blobReadProbeAnswered = true
                    turn = t // this client keeps the turn until its actual read
                    lock.broadcast()
                    return // scheduler now sends the original read
                }
            }
        }
        if c.gone {
            dropped += bytes.count
        } else if !c.give(bytes) {
            cutOff(c)
        }
        if !ends {
            if t.extends != 0 { t.deadline = now() + t.extends }
            turn = t
            return
        }
        turn = nil
        // The hold of a shot (above): from a SHOT's DONE that counted rows,
        // while the holder's ROWS are served and leave some to read.
        let result: Int64 = type == AGENT_DONE && bytes.count == 24
            ? Int64(bitPattern: UInt64(word(bytes, 16)) | UInt64(word(bytes, 20)) << 32) : -1
        if t.type == AGENT_SHOT && result > 0 && !c.gone {
            holder = c
            holdRows = UInt64(result)
            holdEnd = now() + AgentPort.holdSeconds * 1_000_000_000
            holdUntil = min(now() + AgentPort.holdGapNs, holdEnd)
        } else if t.type == AGENT_ROWS && holder === c {
            if result > 0 && t.rowsEnd < holdRows && !c.gone {
                holdUntil = min(now() + AgentPort.holdGapNs, holdEnd)
            } else {
                holder = nil // refused, or the last rows read
            }
        }
        if t.type == AGENT_ACTIVATE && type == AGENT_DONE {
            if t.acknowledgeActivation && !c.gone && result == 0 && word(bytes, 8) == AGENT_ACTIVATE {
                t.awaitingReceipt = true
                t.deadline = now() + AgentPort.otherSeconds * 1_000_000_000
                turn = t
            } else {
                resync()
            }
        }
        lock.broadcast()
    }
    // A RAN of vzrun's own for the run of id, first in the round, under the lock.
    func ownRan(_ id: [UInt8], _ status: Int32, _ text: String) {
        own.append(record(AGENT_RAN, id + le32(UInt32(bitPattern: status)) + le32(0) + le32(0) + le64(0) + Array(text.utf8)))
        lock.broadcast()
    }

    // A client with more answers waiting than it reads: cut off, under the lock.
    func cutOff(_ c: AgentClient) {
        if c.gone { return }
        FileHandle.standardError.write("vzrun: agent: a client left more than \(AgentPort.outMax >> 20) MiB unread and is cut off\n".data(using: .utf8)!)
        c.gone = true
        shutdown(c.fd, SHUT_RDWR)
    }

    // ---- The run's end ----

    // vzrun's own HALT (shutDown; cell/agent.h: a header of type 8 and size
    // 0). The run is ending, so every client is ended first and hears it:
    // its DONE answers a request no client sent, and from then on the
    // guest's bytes go to nobody. It goes at once, whatever turn is in the
    // guest: the gateway takes it after the request it serves, and a thread
    // request it gives up for it.
    func halt() {
        lock.lock()
        closing = true
        for c in clients { shutdown(c.fd, SHUT_RDWR) }
        pendingMarker = 0
        turn = AgentTurn(client: nil, type: AGENT_HALT, deadline: UInt64.max, extends: 0)
        lock.broadcast()
        let current = stream
        lock.unlock()
        send(record(AGENT_HALT, []), current)
    }

    // The run is over and nobody asked the guest for it (standaloneRelease):
    // a client that is connected hears the end now.
    func end() {
        lock.lock()
        closing = true
        for c in clients { shutdown(c.fd, SHUT_RDWR) }
        lock.broadcast()
        lock.unlock()
    }

    // ---- The agent service ----

    // Garden.app's agent service, garden agent (host/macos/cli/agent.swift),
    // started beside the instance, with service=1 on vzrun's line, which
    // garden boot and Garden by itself put there: the garden beside vzrun in
    // the bundle, on the instance this socket is, its lines in a log file
    // beside the socket, <instance>.agent.log. It ends when vzrun does: told
    // at vzrun's exit, and in any case at its connection's end. On a disk
    // the run throws away, incognito=1, it is told so, and keeps its files
    // for that run alone.
    static var servicePid: pid_t = 0

    static func startService(socket path: String, incognito: Bool) {
        let garden = Bundle.main.bundlePath + "/Contents/MacOS/garden"
        let dir = (path as NSString).deletingLastPathComponent
        var name = (path as NSString).lastPathComponent
        if name.hasSuffix(".sock") { name = String(name.dropLast(5)) }
        let log = dir + "/" + name + ".agent.log"
        let fd = open(log, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        if fd < 0 {
            FileHandle.standardError.write("vzrun: the agent service is not started: cannot open \(log)\n".data(using: .utf8)!)
            return
        }
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fd, 1)
        posix_spawn_file_actions_adddup2(&actions, fd, 2)
        let argv = [garden, "agent", "-n", name] + (incognito ? ["incognito=1"] : [])
        let cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let r = posix_spawn(&pid, garden, &actions, nil, cargs, environ)
        posix_spawn_file_actions_destroy(&actions)
        close(fd)
        for p in cargs { free(p) }
        if r != 0 {
            FileHandle.standardError.write("vzrun: the agent service is not started: \(String(cString: strerror(r)))\n".data(using: .utf8)!)
            return
        }
        servicePid = pid
        atexit { if AgentPort.servicePid > 0 { kill(AgentPort.servicePid, SIGTERM) } }
        FileHandle.standardError.write("vzrun: the agent service runs as pid \(pid), its log \(log)\n".data(using: .utf8)!)
    }
}
