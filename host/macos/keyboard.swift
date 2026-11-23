import AppKit

// The Mac's virtual key codes of a US keyboard to the kernel's KEY_* numbers.
private let KEY_V: UInt16 = 47
let keyCodes: [UInt16: UInt16] = [
    0: 30, 1: 31, 2: 32, 3: 33, 4: 35, 5: 34, 6: 44, 7: 45, 8: 46, 9: KEY_V, 11: 48, 12: 16, 13: 17,
    14: 18, 15: 19, 16: 21, 17: 20, 18: 2, 19: 3, 20: 4, 21: 5, 22: 7, 23: 6, 24: 13, 25: 10,
    26: 8, 27: 12, 28: 9, 29: 11, 30: 27, 31: 24, 32: 22, 33: 26, 34: 23, 35: 25, 36: 28, 37: 38,
    38: 36, 39: 40, 40: 37, 41: 39, 42: 43, 43: 51, 44: 53, 45: 49, 46: 50, 47: 52, 48: 15, 49: 57,
    50: 41, 51: 14, 53: 1, 54: 126, 55: 125, 56: 42, 57: 58, 58: 56, 59: 29, 60: 54, 61: 100,
    62: 97, 96: 63, 97: 64, 98: 65, 99: 61, 100: 66, 101: 67, 103: 87, 109: 68, 111: 88, 115: 102,
    116: 104, 117: 111, 118: 62, 119: 107, 120: 60, 121: 109, 122: 59, 123: 105, 124: 106,
    125: 108, 126: 103,
]

// Keep the evdev code sent for each physical Mac key. Repeats and key-up
// use the original code even after the keyboard layout or modifiers change.
struct GuestKeys {
    private var held = [UInt16: UInt16]()
    private let standalone: Bool
    private(set) var unmapped = 0

    init(standalone: Bool) { self.standalone = standalone }

    static func isPaste(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        return event.type == .keyDown && flags == .command && event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    mutating func update(_ event: NSEvent) -> (UInt16, Int32)? {
        let physical = event.keyCode
        let logicalPaste = standalone && Self.isPaste(event)
        guard let code = held[physical] ?? (logicalPaste ? KEY_V : keyCodes[physical]) else {
            unmapped += 1
            return nil
        }
        if event.type == .keyUp {
            guard held.removeValue(forKey: physical) != nil, !held.values.contains(code) else { return nil }
            return (code, 0)
        }
        if event.isARepeat {
            guard held[physical] != nil else { return nil }
            return (code, 2)
        }
        let alreadyDown = held.values.contains(code)
        held[physical] = code
        return (code, alreadyDown ? 2 : 1)
    }

    mutating func releaseAll() -> Set<UInt16> {
        let codes = Set(held.values)
        held.removeAll()
        return codes
    }
}
