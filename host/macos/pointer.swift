// A listen-only tap receives this process's pointer events before AppKit
// batches delivery on the main run loop. Only the main thread touches the
// view. Its geometry and focus changes serialize with the worker's reports.
import AppKit

final class PointerInput {
    private let writer: Int32
    // A paused VM can fill its pipe. Never block the tap, the main thread
    // or shutdown on a write. Bound the backlog to eight seconds at 8 kHz.
    private let output = DispatchQueue(label: "garden.input", qos: .userInteractive)
    private let slots = DispatchSemaphore(value: 65536)
    private let lock = NSLock()
    private var bounds = CGRect.zero
    private var scale = 1.0
    private var windowID: Int64 = 0
    private var focusedSince: UInt64 = 0
    private let left: UInt16 = 0x110, right: UInt16 = 0x111, middle: UInt16 = 0x112
    private var held: UInt16 = 0
    private var lastDrag = [UInt64](repeating: 0, count: 3)
    private var x: Int32 = 0, y: Int32 = 0
    private var tap: CFMachPort?

    struct Counts {
        var reports = 0, most = 0, drags = 0, dragMost = 0
        var second: UInt64 = 0, inSecond = 0, dragInSecond = 0
    }
    private var counts = Counts()
    var totals: Counts { lock.withLock { counts } }

    init(writer: Int32) { self.writer = writer }

    func start() {
        let types: [CGEventType] = [
            .mouseMoved, .scrollWheel,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreateForPid(
            pid: getpid(), place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                let input = Unmanaged<PointerInput>.fromOpaque(context!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    CGEvent.tapEnable(tap: input.tap!, enable: true)
                } else {
                    input.receive(type, event)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { fail("cannot receive this process's pointer events") }
        tap = port
        // One window and one worker for the lifetime of the runner.
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            withExtendedLifetime(self) { CFRunLoopRun() }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func update(_ view: NSView, resigning: Bool = false) {
        guard let window = view.window else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        // Quartz measures down from the primary screen's top left.
        let top = NSScreen.screens[0].frame.maxY - rect.maxY
        let active = !resigning && window.isKeyWindow && !window.isMiniaturized && !rect.isEmpty
        let number = Int64(window.windowNumber)
        let factor = window.backingScaleFactor
        lock.withLock {
            bounds = CGRect(x: rect.minX, y: top, width: rect.width, height: rect.height)
            scale = factor
            windowID = number
            if active {
                if focusedSince == 0 { focusedSince = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
            } else {
                focusedSince = 0
                // A release after deactivation may go to another process.
                for index: UInt16 in 0..<3 where held & (1 << index) != 0 {
                    send(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), button: left + index)
                }
                held = 0
            }
        }
    }

    // Enqueue whole reports under the lock. Only the serial queue writes.
    private func enqueue(_ bytes: [UInt8]) {
        guard slots.wait(timeout: .now()) == .success else { fail("input port backlog full") }
        output.async { [writer, slots] in
            if !PortBridge.writeAll(writer, bytes, bytes.count) { fail("the input port's pipe is closed") }
            slots.signal()
        }
    }

    func writeKeys(_ bytes: [UInt8]) {
        lock.withLock { enqueue(bytes) }
    }

    // struct port_pointer in bedrock/input.c. All fields little endian on the Mac.
    private func send(_ ns: UInt64, button: UInt16 = 0, down: Bool = false,
                      wheelX: Int32 = 0, wheelY: Int32 = 0) {
        let report = (UInt16(0x8003), button, Int32(down ? 1 : 0), x, y, wheelX, wheelY, ns)
        withUnsafeBytes(of: report) { bytes in
            precondition(bytes.count == 32)
            enqueue(Array(bytes))
        }
    }

    // Only the view admits button transitions, in order with keys and IME.
    // A drag may reach the tap before the view has admitted its press.
    // Accept that drag at view dispatch if the tap hasn't sent it already.
    func buttonEvent(_ event: NSEvent) {
        guard let sample = event.cgEvent else { return }
        receive(sample.type, sample)
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        let ns = event.timestamp
        let point = event.location
        guard point.x.isFinite, point.y.isFinite else { return }
        lock.lock()
        defer { lock.unlock() }
        guard focusedSince != 0, ns >= focusedSince else { return }
        var button: UInt16 = 0
        switch type {
        case .mouseMoved, .scrollWheel: break
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: button = left
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: button = right
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged: button = middle
        default: return
        }
        let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        let drag = type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged
        if button == 0 || down {
            let target = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
            guard bounds.contains(point), target == 0 || target == windowID else { return }
        }
        if button != 0 {
            let bit = UInt16(1) << (button - left)
            let index = Int(button - left)
            if down {
                held |= bit
                lastDrag[index] = ns
            } else {
                // Only a press inside the view can drag or release outside.
                guard held & bit != 0 else { return }
                if drag {
                    guard ns > lastDrag[index] else { return }
                    lastDrag[index] = ns
                    button = 0
                } else {
                    held &= ~bit
                }
            }
        }
        x = Int32((min(1, max(0, (point.x - bounds.minX) / bounds.width)) * 32767).rounded())
        y = Int32((min(1, max(0, (point.y - bounds.minY) / bounds.height)) * 32767).rounded())
        if type == .scrollWheel {
            // Point deltas include macOS wheel acceleration and momentum.
            func pixels(_ field: CGEventField) -> Int32 {
                let value = Double(event.getIntegerValueField(field)) * scale
                return Int32(min(Double(Int32.max), max(Double(Int32.min), value)))
            }
            let dx = pixels(.scrollWheelEventPointDeltaAxis2)
            let dy = pixels(.scrollWheelEventPointDeltaAxis1)
            if dx != 0 || dy != 0 { send(ns, wheelX: dx, wheelY: dy) }
            return
        }
        send(ns, button: button, down: down)
        let second = ns / 1_000_000_000
        if second != counts.second {
            counts.second = second
            counts.inSecond = 0
            counts.dragInSecond = 0
        }
        counts.reports += 1
        counts.inSecond += 1
        counts.most = max(counts.most, counts.inSecond)
        if drag {
            counts.drags += 1
            counts.dragInSecond += 1
            counts.dragMost = max(counts.dragMost, counts.dragInSecond)
        }
    }
}
