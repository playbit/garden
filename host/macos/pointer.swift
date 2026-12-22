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
    private var scrolling = false
    // SYS_WHEEL_* in cell/sys.h. The pointer report uses the button
    // state word for the phase when there is no button.
    private enum WheelPhase: Int32 {
        case none, begin, change, end, cancel, momentum
    }
    // A press and release can have the same timestamp. Count consecutive
    // events at that time separately on each copy of the Quartz stream.
    private typealias Position = (time: UInt64, ordinal: Int)
    private var tapped: Position = (0, 0)
    private var dispatched: Position = (0, 0)
    private var tappedButton: Position = (0, 0)
    private var pending: [(after: Position, event: CGEvent)] = []
    private var failed = false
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
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged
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
                pending.removeAll()
                tapped = (0, 0)
                dispatched = (0, 0)
                tappedButton = (0, 0)
                // A release after deactivation may go to another process.
                for index: UInt16 in 0..<3 where held & (1 << index) != 0 {
                    send(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), button: left + index)
                }
                held = 0
                if scrolling {
                    send(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), phase: .cancel)
                    scrolling = false
                }
            }
        }
    }

    // A standalone alert can resign the key window and reenter update.
    private func overflow() {
        if failed { return }
        failed = true
        DispatchQueue.main.async { fail("input port backlog full") }
    }

    // Enqueue whole reports under the lock. Only the serial queue writes.
    private func enqueue(_ bytes: [UInt8]) {
        guard !failed, slots.wait(timeout: .now()) == .success else { return overflow() }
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
                      wheelX: Int32 = 0, wheelY: Int32 = 0, phase: WheelPhase = .none) {
        let report = (UInt16(0x8003), button, down ? 1 : phase.rawValue, x, y, wheelX, wheelY, ns)
        withUnsafeBytes(of: report) { bytes in
            precondition(bytes.count == 32)
            enqueue(Array(bytes))
        }
    }

    // Button transitions must stay in AppKit order with keys, paste and
    // composition. The tap sees the same edges. Hold subsequent samples
    // until the view has handled their edge, including moves after an up.
    private func receive(_ type: CGEventType, _ event: CGEvent) {
        lock.lock()
        defer { lock.unlock() }
        let ns = event.timestamp
        guard focusedSince != 0, ns >= focusedSince else { return }
        tapped = (ns, ns == tapped.time ? tapped.ordinal + 1 : 0)
        guard tapped > dispatched else { return }
        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            tappedButton = tapped
            let target = tapped
            DispatchQueue.main.async { self.drain(through: target) }
        default:
            if tappedButton > dispatched {
                guard pending.count < 8192, let copy = event.copy() else { return overflow() }
                pending.append((tappedButton, copy))
            } else {
                deliver(event)
            }
        }
    }

    // AppKit can batch dispatch until a display tick. On a button edge,
    // give the main thread one chance to dispatch the queued prefix now.
    // Include earlier keys and window events. Leave tracking loops, an
    // empty queue and long backlogs to AppKit's ordinary event loop.
    private func drain(through target: Position) {
        guard let app = NSApp as? Application, !app.sendingEvent,
              RunLoop.current.currentMode == .default, app.modalWindow == nil else { return }
        for _ in 0..<32 {
            guard lock.withLock({ focusedSince != 0 && focusedSince <= target.time && dispatched < target }),
                  let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            else { return }
            app.sendEvent(event)
            if let sample = event.cgEvent, sample.timestamp > target.time { return }
        }
    }

    // The main thread can win the race. If so, deliver the original Quartz
    // event here and skip its later tap callback. A native control can also
    // consume a button. The next dispatch releases motion behind it.
    func dispatch(_ event: NSEvent, button: Bool) {
        guard let sample = event.cgEvent else { return }
        let ns = sample.timestamp
        lock.withLock {
            guard focusedSince != 0, ns >= focusedSince else { return }
            dispatched = (ns, ns == dispatched.time ? dispatched.ordinal + 1 : 0)
            var n = 0
            while n < pending.count && pending[n].after < dispatched {
                deliver(pending[n].event)
                n += 1
            }
            if button || dispatched > tapped { deliver(sample) }
            while n < pending.count && pending[n].after == dispatched {
                deliver(pending[n].event)
                n += 1
            }
            if n > 0 { pending.removeFirst(n) }
        }
    }

    private func deliver(_ event: CGEvent) {
        let type = event.type
        let ns = event.timestamp
        let point = event.location
        guard point.x.isFinite, point.y.isFinite else { return }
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
        if (button == 0 || down) && !(type == .scrollWheel && scrolling) {
            let target = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
            guard bounds.contains(point), target == 0 || target == windowID else { return }
        }
        if button != 0 {
            let bit = UInt16(1) << (button - left)
            if down {
                held |= bit
            } else {
                // Only a press inside the view can drag or release outside.
                guard held & bit != 0 else { return }
                if drag {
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
            let phase: WheelPhase
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
                phase = .momentum
            } else {
                switch CGScrollPhase(rawValue: UInt32(truncatingIfNeeded: event.getIntegerValueField(.scrollWheelEventScrollPhase))) {
                case .began: phase = .begin
                case .changed: phase = .change
                case .ended: phase = .end
                case .cancelled: phase = .cancel
                default: phase = .none
                }
            }
            guard dx != 0 || dy != 0 || phase == .begin || phase == .end || phase == .cancel else { return }
            scrolling = phase == .begin || phase == .change
            send(ns, wheelX: dx, wheelY: dy, phase: phase)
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
