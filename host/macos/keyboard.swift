import AppKit
import Carbon
import IOKit.hidsystem

// The Mac's hardware key codes to evdev, including the extra ISO and JIS keys.
private let KEY_V: UInt16 = 47
let keyCodes: [UInt16: UInt16] = [
    0: 30, 1: 31, 2: 32, 3: 33, 4: 35, 5: 34, 6: 44, 7: 45, 8: 46, 9: KEY_V, 10: 86, 11: 48, 12: 16, 13: 17,
    14: 18, 15: 19, 16: 21, 17: 20, 18: 2, 19: 3, 20: 4, 21: 5, 22: 7, 23: 6, 24: 13, 25: 10,
    26: 8, 27: 12, 28: 9, 29: 11, 30: 27, 31: 24, 32: 22, 33: 26, 34: 23, 35: 25, 36: 28, 37: 38,
    38: 36, 39: 40, 40: 37, 41: 39, 42: 43, 43: 51, 44: 53, 45: 49, 46: 50, 47: 52, 48: 15, 49: 57,
    50: 41, 51: 14, 53: 1, 54: 126, 55: 125, 56: 42, 57: 58, 58: 56, 59: 29, 60: 54, 61: 100,
    62: 97, 76: 96, 93: 124, 94: 89, 96: 63, 97: 64, 98: 65, 99: 61, 100: 66, 101: 67, 103: 87, 109: 68, 111: 88, 115: 102,
    116: 104, 117: 111, 118: 62, 119: 107, 120: 60, 121: 109, 122: 59, 123: 105, 124: 106,
    125: 108, 126: 103,
]

// A key has a stable physical identity throughout the press. AppKit resolves
// the logical shortcut and the produced characters using its active layout.
struct GuestKey {
    let code: UInt16
    let value: Int32
    let logical: UInt32
    let text: [UInt8]
}

struct GuestKeys {
    private var held = [UInt16: UInt32]()
    private(set) var unmapped = 0

    static func isPaste(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        return event.type == .keyDown && flags == .command && event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    static func printable(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory != .control && !(0xf700...0xf747).contains(scalar.value)
    }

    // Named Cocoa key characters are independent of their hardware position.
    // Keep the numeric keypad Enter distinct when the event names it.
    static func logicalKey(_ event: NSEvent, physical: UInt16) -> UInt32 {
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased().unicodeScalars
        guard chars.count == 1, let scalar = chars.first else { return 0x110000 }
        if printable(scalar) {
            // A dead key can name its base letter without producing characters.
            // Command and Control shortcuts still name that letter.
            if event.characters?.isEmpty == true && event.modifierFlags.intersection([.command, .control]).isEmpty {
                return 0x110000
            }
            return scalar.value
        }
        let named: UInt32
        switch scalar.value {
        case 3: named = 96
        case 8, 127: named = 14
        case 9, 25: named = 15
        case 10, 13: named = physical == 96 ? 96 : 28
        case 27: named = 1
        case 0xf700: named = 103
        case 0xf701: named = 108
        case 0xf702: named = 105
        case 0xf703: named = 106
        case 0xf704...0xf70d: named = 59 + scalar.value - 0xf704
        case 0xf70e, 0xf70f: named = 87 + scalar.value - 0xf70e
        case 0xf727: named = 110
        case 0xf728: named = 111
        case 0xf729: named = 102
        case 0xf72b: named = 107
        case 0xf72c: named = 104
        case 0xf72d: named = 109
        default: named = 0
        }
        return 0x110000 + named
    }

    mutating func update(_ event: NSEvent) -> GuestKey? {
        var mac = event.keyCode
        if mac == kVK_ISO_Section || mac == kVK_ANSI_Grave {
            // AppKit exchanges these two positions on ISO hardware (WebKit bug 244202).
            let source = event.cgEvent?.getIntegerValueField(.keyboardEventKeyboardType) ?? 0
            let keyboard = source > 0 ? Int16(exactly: source) : Int16(LMGetKbdType())
            if let keyboard, KBGetLayoutType(keyboard) == kKeyboardISO {
                mac = UInt16(mac == kVK_ISO_Section ? kVK_ANSI_Grave : kVK_ISO_Section)
            }
        }
        guard let code = keyCodes[mac] else {
            unmapped += 1
            return nil
        }
        if event.type == .keyUp {
            guard let logical = held.removeValue(forKey: code) else { return nil }
            return GuestKey(code: code, value: 0, logical: logical, text: [])
        }
        if event.isARepeat && held[code] == nil { return nil }
        let logical = Self.logicalKey(event, physical: code)
        let value: Int32 = held.updateValue(logical, forKey: code) == nil ? 1 : 2
        let typed = event.characters ?? ""
        let bytes = Array(typed.utf8)
        let text = event.modifierFlags.intersection([.command, .control]).isEmpty
            && bytes.count <= 32 && typed.unicodeScalars.allSatisfy(Self.printable) ? bytes : []
        return GuestKey(code: code, value: value, logical: logical, text: text)
    }

    mutating func releaseAll() -> [GuestKey] {
        let releases = held.sorted { $0.key < $1.key }.map {
            GuestKey(code: $0.key, value: 0, logical: $0.value, text: [])
        }
        held.removeAll()
        return releases
    }
}

// AppKit supplies a shared flag for each pair and, on a physical keyboard,
// device flags for the individual keys. A flagsChanged event also identifies
// the key that changed when a synthetic event supplies only the shared flag.
struct GuestModifiers {
    private static let pairs: [(NSEvent.ModifierFlags, UInt16, UInt16, Int32, Int32)] = [
        (.shift, 56, 60, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK),
        (.control, 59, 62, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK),
        (.option, 58, 61, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK),
        (.command, 55, 54, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK),
    ]
    private var held = Set<UInt16>() // Mac hardware codes
    private var capsLock = false

    mutating func update(_ flags: NSEvent.ModifierFlags, changed: UInt16? = nil) -> [(UInt16, Bool)] {
        var changes: [(UInt16, Bool)] = []
        for (mask, left, right, leftMask, rightMask) in Self.pairs {
            var sides = Set<UInt16>()
            if flags.contains(mask) {
                if flags.rawValue & UInt(leftMask | rightMask) != 0 {
                    if flags.rawValue & UInt(leftMask) != 0 { sides.insert(left) }
                    if flags.rawValue & UInt(rightMask) != 0 { sides.insert(right) }
                } else {
                    sides = held.intersection([left, right])
                    if let changed, changed == left || changed == right {
                        if sides.remove(changed) == nil { sides.insert(changed) }
                        if sides.isEmpty { sides.insert(changed == left ? right : left) }
                    } else if sides.isEmpty {
                        sides.insert(left) // reacquired focus with only an aggregate flag
                    }
                }
            }
            for key in [left, right] where sides.contains(key) != held.contains(key) {
                let down = sides.contains(key)
                if down { held.insert(key) } else { held.remove(key) }
                changes.append((keyCodes[key]!, down))
            }
        }
        if flags.contains(.capsLock) != capsLock {
            capsLock = flags.contains(.capsLock)
            changes.append((keyCodes[57]!, capsLock))
        }
        return changes
    }

    mutating func releaseAll() -> [UInt16] {
        let codes = held.map { keyCodes[$0]! }.sorted()
        held.removeAll()
        return codes // Caps Lock remains as it was.
    }
}
