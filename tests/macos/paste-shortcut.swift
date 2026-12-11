import AppKit

@main struct PasteShortcutTest {
    static func event(_ key: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = .command,
                      up: Bool = false, repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: repeated, keyCode: key)!
    }

    static func main() {
        var keys = GuestKeys()
        // ISO and JIS keyboards have printable keys outside the ANSI block.
        for (mac, evdev) in [(UInt16(10), UInt16(86)), (93, 124), (94, 89)] {
            let press = keys.update(event(mac, "§", []))!
            precondition(press.code == evdev && press.value == 1)
            let release = keys.update(event(mac, "§", [], up: true))!
            precondition(release.code == evdev && release.value == 0)
        }
        // On Dvorak the physical US period key is logical V.
        let down = event(47, "V", [.command, .capsLock])
        precondition(GuestKeys.isPaste(down))
        let press = keys.update(down)!
        precondition(press.code == 52 && press.logical == 118 && press.value == 1 && press.text.isEmpty)
        let repeated = keys.update(event(47, "v", repeated: true))!
        precondition(repeated.code == 52 && repeated.logical == 118 && repeated.value == 2)
        let up = keys.update(event(47, ".", [], up: true))!
        precondition(up.code == 52 && up.logical == 118 && up.value == 0 && up.text.isEmpty)
        for extra: NSEvent.ModifierFlags in [.shift, .option, .control, .function] {
            precondition(!GuestKeys.isPaste(event(47, "v", [.command, extra])))
        }
        precondition(keys.update(event(0xffff, "?", [])) == nil && keys.unmapped == 1)
        precondition(!GuestKeys.isPaste(event(47, ".")))
        precondition(keys.update(event(47, ".", []))!.text == [46])
        precondition(keys.releaseAll().map { $0.code } == [52])
        precondition(keys.update(event(47, ".", up: true)) == nil)
        let escape = keys.update(event(11, "\u{1b}", []))!
        precondition(escape.code == 48 && escape.logical == 0x110001 && escape.text.isEmpty)
        let accented = keys.update(event(10, "é", [.option]))!
        precondition(accented.code == 86 && accented.text == [0xc3, 0xa9])
        let multibyte = keys.update(event(93, "日本", []))!
        precondition(multibyte.code == 124 && multibyte.text == Array("日本".utf8))
        precondition(keys.update(event(94, "", []))!.text.isEmpty)
        let long = String(repeating: "é", count: 17)
        precondition(keys.update(event(0, long, []))!.text.isEmpty)
        precondition(keys.update(down)!.code == 52)
        precondition(keys.update(event(9, "v", []))!.code == 47)
        precondition(keys.update(event(47, ".", [], up: true))!.logical == 118)
        precondition(keys.releaseAll().map { $0.code }.contains(47))
        print("AppKit paste shortcut: Dvorak, Caps Lock, modifiers, repeat, release and focus loss passed")
    }
}
