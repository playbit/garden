import AppKit

@main struct PasteShortcutTest {
    static func event(_ key: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = .command,
                      up: Bool = false, repeated: Bool = false, keyboard: Int64? = nil, ignoring: String? = nil) -> NSEvent {
        let event = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: ignoring ?? text,
                         isARepeat: repeated, keyCode: key)!
        guard let keyboard else { return event }
        let cg = event.cgEvent!
        cg.setIntegerValueField(.keyboardEventKeyboardType, value: keyboard)
        return NSEvent(cgEvent: cg)!
    }

    static func modifiers() {
        var keys = GuestModifiers()
        let both = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 6)
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 4)
        func codes(_ events: [(UInt16, Bool)]) -> [Int] {
            events.map { Int($0.0) * ($0.1 ? 1 : -1) }
        }
        precondition(codes(keys.update(.shift, changed: 56)) == [42])
        precondition(codes(keys.update(both, changed: 60)) == [54])
        precondition(codes(keys.update(right, changed: 56)) == [-42])
        precondition(keys.update(right).isEmpty)
        precondition(keys.releaseAll() == [54])
        precondition(codes(keys.update(right)) == [54])
        precondition(codes(keys.update([], changed: 60)) == [-54])
        // Aggregate-only flagsChanged still names the physical side.
        for (flag, left, right, l, r): (NSEvent.ModifierFlags, UInt16, UInt16, Int, Int) in [
            (.shift, 56, 60, 42, 54), (.control, 59, 62, 29, 97),
            (.option, 58, 61, 56, 100), (.command, 55, 54, 125, 126)
        ] {
            precondition(codes(keys.update(flag, changed: right)) == [r])
            precondition(codes(keys.update(flag, changed: left)) == [l])
            precondition(codes(keys.update(flag, changed: right)) == [-r])
            precondition(codes(keys.update([], changed: left)) == [-l])
        }
        _ = keys.update([both, .capsLock])
        precondition(keys.releaseAll() == [42, 54])
        precondition(keys.update(.capsLock).isEmpty)
    }

    static func main() {
        modifiers()
        var keys = GuestKeys()
        // USB keyboard types 40, 41 and 42 are ANSI, ISO and JIS.
        for (keyboard, mac, evdev): (Int64, UInt16, UInt16) in [
            (40, 10, 86), (40, 50, 41), (41, 10, 41), (41, 50, 86),
            (42, 10, 86), (42, 50, 41), (42, 93, 124), (42, 94, 89)
        ] {
            let press = keys.update(event(mac, "§", [], keyboard: keyboard))!
            precondition(press.code == evdev && press.logical == 0xa7 && press.text == [0xc2, 0xa7])
            let release = keys.update(event(mac, "§", [], up: true, keyboard: keyboard))!
            precondition(release.code == evdev && release.value == 0)
        }
        let dead = keys.update(event(51, "", []))!
        precondition(dead.code == 14 && dead.logical == 0x110000 && dead.text.isEmpty)
        precondition(keys.update(event(51, "", [], up: true))!.logical == dead.logical)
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
        let deadOptionE = keys.update(event(14, "", [.option], ignoring: "e"))!
        precondition(deadOptionE.code == 18 && deadOptionE.logical == 0x110000 && deadOptionE.text.isEmpty)
        precondition(keys.update(event(14, "", up: true, ignoring: "e"))!.logical == 0x110000)
        let logo = keys.update(event(40, "\u{f8ff}", [.shift, .option], ignoring: "K"))!
        precondition(logo.logical == 107 && logo.text == [0xef, 0xa3, 0xbf])
        precondition(GuestKeys.logicalKey(event(40, "\u{f8ff}", []), physical: 37) == 0xf8ff)
        precondition(keys.update(event(0, "", .command, ignoring: "a"))!.logical == 97)
        let accented = keys.update(event(10, "é", [.option], keyboard: 40))!
        precondition(accented.code == 86 && accented.text == [0xc3, 0xa9])
        let multibyte = keys.update(event(93, "日本", []))!
        precondition(multibyte.code == 124 && multibyte.logical == 0x110000 && multibyte.text == Array("日本".utf8))
        precondition(keys.update(event(94, "", []))!.text.isEmpty)
        let long = String(repeating: "é", count: 17)
        precondition(keys.update(event(0, long, []))!.text.isEmpty)
        precondition(keys.update(down)!.code == 52)
        precondition(keys.update(event(9, "v", []))!.code == 47)
        precondition(keys.update(event(47, ".", [], up: true))!.logical == 118)
        precondition(keys.releaseAll().map { $0.code }.contains(47))
        print("AppKit paste shortcut: ANSI/ISO/JIS positions, Dvorak, dead keys, paired modifiers, repeat, release and focus loss passed")
    }
}
