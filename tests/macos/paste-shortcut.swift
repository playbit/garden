import AppKit

@main struct PasteShortcutTest {
    static func event(_ key: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = .command,
                      up: Bool = false, repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: repeated, keyCode: key)!
    }

    static func main() {
        var keys = GuestKeys(standalone: true)
        // On Dvorak the physical US period key is logical V.
        let down = event(47, "V", [.command, .capsLock])
        precondition(GuestKeys.isPaste(down))
        var namedVM = GuestKeys(standalone: false)
        precondition(namedVM.update(down)! == (52, 1))
        precondition(keys.update(down)! == (47, 1))
        precondition(keys.update(event(47, "v", repeated: true))! == (47, 2))
        precondition(keys.update(event(47, ".", [], up: true))! == (47, 0))
        for extra: NSEvent.ModifierFlags in [.shift, .option, .control, .function] {
            precondition(!GuestKeys.isPaste(event(47, "v", [.command, extra])))
        }
        precondition(keys.update(event(0xffff, "?", [])) == nil && keys.unmapped == 1)
        precondition(!GuestKeys.isPaste(event(47, ".")))
        precondition(keys.update(event(47, "."))! == (52, 1))
        precondition(keys.releaseAll() == [52])
        precondition(keys.update(event(47, ".", up: true)) == nil)

        // Focus loss releases the logical key once even when its physical
        // US counterpart was held too. Later Mac releases cannot stick it.
        precondition(keys.update(down)! == (47, 1))
        precondition(keys.update(event(9, "v", []))! == (47, 2))
        precondition(keys.update(event(47, "v", up: true)) == nil)
        precondition(keys.releaseAll() == [47])
        precondition(keys.update(event(9, "v", [], up: true)) == nil)
        print("AppKit paste shortcut: Dvorak, Caps Lock, modifiers, repeat, release and focus loss passed")
    }
}
