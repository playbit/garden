// Linked only into ClipboardTest.app. The production window's responder,
// input port and ClipboardPort drive the test with an isolated pasteboard.
import AppKit

private let clipboardFixture = ProcessInfo.processInfo.environment["GARDEN_TEST_PASTEBOARD"] ?? ""

func testClipboardBoard() -> NSPasteboard {
    guard UUID(uuidString: clipboardFixture) != nil else { fail("ClipboardTest needs a named pasteboard UUID") }
    return NSPasteboard(name: .init("garden.test.clipboard." + clipboardFixture))
}

// The private fixture supplies key-window state while macOS keeps delivering
// real keyboard events to the application the user is working in.
final class ClipboardTestWindow: NSWindow {
    var testKey = false
    override var isKeyWindow: Bool { testKey }
}

private func deliver(_ command: String, to window: ClipboardTestWindow) -> String {
    if command == "blur" {
        window.testKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        return "ok"
    }
    window.testKey = true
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

func testClipboardKeyboard(_ window: ClipboardTestWindow) {
    let channel = "garden.test.clipboard." + clipboardFixture + ".key." + String(getpid())
    let center = DistributedNotificationCenter.default()
    _ = center.addObserver(forName: .init(channel), object: nil, queue: .main) { note in
        guard let command = note.object as? String, ["blur", "paste", "enter"].contains(command),
              let id = note.userInfo?["request"] as? String, UUID(uuidString: id) != nil else { return }
        let reply = Notification.Name(channel + "." + id)
        let result = deliver(command, to: window)
        center.postNotificationName(reply, object: result, userInfo: nil, deliverImmediately: true)
    }
}
