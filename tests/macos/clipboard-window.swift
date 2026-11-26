// Linked only into ClipboardTest.app. The production window's responder,
// input port and ClipboardPort drive the test with an isolated pasteboard.
import AppKit

private let clipboardFixture = ProcessInfo.processInfo.environment["GARDEN_TEST_PASTEBOARD"] ?? ""

func testClipboardBoard() -> NSPasteboard {
    guard UUID(uuidString: clipboardFixture) != nil else { fail("ClipboardTest needs a named pasteboard UUID") }
    return NSPasteboard(name: .init("garden.test.clipboard." + clipboardFixture))
}

private func deliver(_ command: String, to window: NSWindow) -> String {
    guard window.isKeyWindow && NSApp.isActive else { return "the requested window lost focus" }
    if command == "focus" { return "ok" }
    guard window.firstResponder is EventView else { return "the Garden input view has no keyboard focus" }
    let paste = command == "paste"
    let code: UInt16 = paste ? 9 : 36
    let text = paste ? "v" : "\r"
    func key(_ type: NSEvent.EventType, _ key: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: chars,
                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: key)!
    }
    let flags: NSEvent.ModifierFlags = paste ? .command : []
    if paste { window.sendEvent(key(.flagsChanged, 55, "", flags)) }
    let down = key(.keyDown, code, text, flags)
    let handled: Bool
    if paste {
        // The return value acknowledges that the actual responder handled
        // Command-V. A queued event can disappear during window activation.
        handled = window.performKeyEquivalent(with: down)
    } else {
        window.sendEvent(down)
        handled = true
    }
    window.sendEvent(key(.keyUp, code, text, flags))
    if paste { window.sendEvent(key(.flagsChanged, 55, "", [])) }
    return handled ? "ok" : "the Garden window did not handle Command-V"
}

func testClipboardKeyboard(_ window: NSWindow) {
    let channel = "garden.test.clipboard." + clipboardFixture + ".key." + String(getpid())
    let center = DistributedNotificationCenter.default()
    _ = center.addObserver(forName: .init(channel), object: nil, queue: .main) { note in
        guard let command = note.object as? String, ["focus", "paste", "enter"].contains(command),
              let id = note.userInfo?["request"] as? String, UUID(uuidString: id) != nil else { return }
        let reply = Notification.Name(channel + "." + id)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let deadline = Date(timeIntervalSinceNow: 3)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
            let focused = window.isKeyWindow && NSApp.isActive
            guard focused || Date() >= deadline else { return }
            timer.invalidate()
            let result = focused ? deliver(command, to: window) :
                "the requested window did not become key (active \(NSApp.isActive), key \(window.isKeyWindow), visible \(window.isVisible))"
            center.postNotificationName(reply, object: result, userInfo: nil, deliverImmediately: true)
        }
        timer.fire()
    }
}
