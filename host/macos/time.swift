// host/macos/time.swift: the time port (docs/time.md), port 4 of the
// console device, /dev/vport<n>p4 in the guest. The guest has no clock of
// its own that knows the time, and the one it counts with stops while the
// VM does: a pause, or the Mac asleep. So Bedrock asks and vzrun answers. An ask
// is 8 bytes of Bedrock's choosing; the answer is a record with those 8 bytes,
// the Mac's clock and the Mac's time zone (struct time_record in
// bedrock/time.h). The same record with zeros for the ask is a notice, sent
// unasked when the Mac's clock may have moved against the guest's: the Mac
// woke, its clock was set, its zone changed, the VM was resumed, and once a
// minute for the drift between the Mac's clock and the counter the guest
// counts on, and for a daylight saving change. Bedrock answers a notice with an
// ask, so that every time it uses is one whose age it measured.
import AppKit
import Foundation
import Virtualization

final class TimePort {
    static let periodSeconds = 60 // a notice this often: what bounds the drift (docs/time.md 4)
    static let recordSize = 72 // sizeof(struct time_record)
    static let zoneSize = 40 // its zone name, NUL included

    let toGuest = Pipe()
    let fromGuest = Pipe()
    let lock = NSLock() // one record at a time into the pipe; guards asked
    var asked = false // the guest has asked once: it reads the port
    var timer: DispatchSourceTimer? = nil

    func port() -> VZVirtioConsolePortConfiguration {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-time"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: toGuest.fileHandleForReading,
            fileHandleForWriting: fromGuest.fileHandleForWriting)
        return port
    }

    // The record: the zone first, the clock last, the write right after it.
    private func send(ask: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        if ask.allSatisfy({ $0 == 0 }) {
            if !asked { return } // nobody reads yet: Bedrock's first ask gets the first record
        } else {
            asked = true
        }
        NSTimeZone.resetSystemTimeZone() // the zone as it is now, whether or not we were told
        let zone = TimeZone.current
        let offset = Int32(zone.secondsFromGMT(for: Date()))
        var record = [UInt8](repeating: 0, count: TimePort.recordSize)
        record.replaceSubrange(8..<16, with: ask)
        withUnsafeBytes(of: offset.littleEndian) { record.replaceSubrange(16..<20, with: $0) }
        let name = Array(zone.identifier.utf8.prefix(TimePort.zoneSize - 1)) // the longest IANA name is 32
        record.replaceSubrange(24..<24 + name.count, with: name)
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) // CGEvent.timestamp's clock
        let wall = UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
        withUnsafeBytes(of: wall.littleEndian) { record.replaceSubrange(0..<8, with: $0) }
        withUnsafeBytes(of: uptime.littleEndian) { record.replaceSubrange(64..<72, with: $0) }
        if !PortBridge.writeAll(toGuest.fileHandleForWriting.fileDescriptor, record, record.count) {
            fail("the time port's pipe is closed")
        }
    }

    // Whether Bedrock has asked. It asks at its start, before any cell runs, so
    // a guest that has not is one whose Bedrock is not up (main.swift, startVM).
    func hasAsked() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    // The Mac's clock may have moved against the guest's.
    func notice() {
        send(ask: [UInt8](repeating: 0, count: 8))
    }

    func startReader() {
        let asks = fromGuest.fileHandleForReading.fileDescriptor
        Thread { [self] in
            var ask = [UInt8](repeating: 0, count: 8)
            while true { // Bound: the run; each turn is one ask
                var have = 0
                let size = ask.count
                while have < size {
                    let n = ask.withUnsafeMutableBytes { read(asks, $0.baseAddress! + have, size - have) }
                    if n <= 0 { fail("the time port's pipe is closed") }
                    have += n
                }
                send(ask: ask)
            }
        }.start()
    }

    func observeClockChanges() {
        // What moves the Mac's clock against the guest's. The three
        // notifications come on the main run loop; the timer does not need
        // them, so a missed one costs at most a period.
        let woke = NSWorkspace.didWakeNotification
        NSWorkspace.shared.notificationCenter.addObserver(forName: woke, object: nil, queue: nil) { [self] _ in notice() }
        for name in [Notification.Name.NSSystemClockDidChange, Notification.Name.NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [self] _ in notice() }
        }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        t.schedule(deadline: .now() + .seconds(TimePort.periodSeconds), repeating: .seconds(TimePort.periodSeconds))
        t.setEventHandler { [self] in notice() }
        t.resume()
        timer = t
    }
}
