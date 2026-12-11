import AppKit

// The client has a virtual insertion point, its own recently sent suffix and its mark.
// One opaque unit before the suffix stands for one unknown grapheme. No field bytes
// cross the port. Only whole suffix graphemes can be replaced in committed text.
struct NativeComposition {
    static let capacity = 192
    static let missing = NSRange(location: NSNotFound, length: 0)
    var generation: UInt32 = 0
    var field: UInt32 = 0
    var caret = NSRect.zero
    private(set) var sent = ""
    private(set) var mark = ""
    private(set) var before = 0
    private var selection = NSRange(location: 0, length: 0)

    var accepts: Bool { generation != 0 && (field == 1 || field == 2) }
    private var end: Int { 1 + sent.utf16.count }
    private var origin: Int {
        let known = min(before, sent.count)
        return end - sent.suffix(known).utf16.count - (before > known ? 1 : 0)
    }
    var markedRange: NSRange {
        mark.isEmpty ? Self.missing : NSRange(location: origin, length: mark.utf16.count)
    }
    var selectedRange: NSRange {
        guard accepts else { return Self.missing }
        return NSRange(location: origin + selection.location, length: selection.length)
    }
    mutating func reset() {
        sent = ""
        clearMark()
    }
    mutating func clearMark() {
        mark = ""
        before = 0
        selection = NSRange(location: 0, length: 0)
    }
    mutating func remember(_ text: String) {
        sent += text
        while sent.utf8.count > Self.capacity { sent.removeFirst() }
    }
    // UTF-16 ranges from AppKit may end between two Unicode scalars of a grapheme.
    // Surrogate halves cannot be represented as a UTF-8 byte boundary.
    private static func byteRange(_ range: NSRange, in text: String) -> Range<Int>? {
        guard range.location >= 0, range.location <= text.utf16.count,
              range.length >= 0, range.length <= text.utf16.count - range.location else { return nil }
        let units = text.utf16
        let a = units.index(units.startIndex, offsetBy: range.location)
        let b = units.index(a, offsetBy: range.length)
        guard let start = a.samePosition(in: text.utf8), let end = b.samePosition(in: text.utf8) else { return nil }
        return text.utf8.distance(from: text.utf8.startIndex, to: start)..<text.utf8.distance(from: text.utf8.startIndex, to: end)
    }
    private func suffixCount(from position: Int) -> Int? {
        if position == 0 { return sent.count + 1 }
        var offset = end
        var count = 0
        for ch in sent.reversed() {
            if offset == position { return count }
            offset -= ch.utf16.count
            count += 1
        }
        return offset == position ? count : nil
    }

    // A nil result leaves the previous accepted mark and the guest untouched.
    mutating func replace(_ text: String, selected: NSRange, range: NSRange, decide: Bool) -> [UInt8]? {
        guard accepts, text.utf8.count <= Self.capacity, Self.byteRange(selected, in: text) != nil else { return nil }
        var deleting = before
        var prefix = "", suffix = ""
        if range.location == NSNotFound && range.length != 0 { return nil }
        if range.location != NSNotFound {
            let limit = origin + mark.utf16.count
            guard range.location >= 0, range.location <= limit, range.length >= 0,
                  range.length <= limit - range.location else { return nil }
            let stop = range.location + range.length
            // The wire replaces a suffix immediately before the caret and the mark.
            // A gap in committed text would require reading it back to fill the gap.
            guard stop >= origin else { return nil }
            if range.location < origin {
                guard let count = suffixCount(from: range.location) else { return nil }
                deleting = count
            }
            let at = max(0, range.location - origin)
            let used = NSRange(location: at, length: stop - origin - at)
            guard let bytes = Self.byteRange(used, in: mark) else { return nil }
            prefix = String(decoding: mark.utf8.prefix(bytes.lowerBound), as: UTF8.self)
            suffix = String(decoding: mark.utf8.dropFirst(bytes.upperBound), as: UTF8.self)
        }
        let next = prefix + text + suffix
        let selected = NSRange(location: prefix.utf16.count + selected.location, length: selected.length)
        guard next.utf8.count <= Self.capacity, let bytes = Self.byteRange(selected, in: next) else { return nil }
        if !decide && next.isEmpty { return cancel() }
        let record = packet(decide ? 1 : 0, text: next, selected: bytes, deleting: deleting)
        if decide {
            sent.removeLast(min(deleting, sent.count))
            remember(next)
            clearMark()
        } else {
            mark = next
            selection = selected
            before = deleting
        }
        return record
    }
    mutating func cancel() -> [UInt8]? {
        guard accepts, !mark.isEmpty else { return nil }
        clearMark()
        return packet(2, text: "", selected: 0..<0, deleting: 0)
    }
    private func packet(_ action: UInt16, text: String, selected: Range<Int>, deleting: Int) -> [UInt8] {
        var bytes = [UInt8]()
        for word: UInt16 in [0x8002, action] {
            withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
        }
        for word in [generation, UInt32(selected.lowerBound), UInt32(selected.upperBound), UInt32(deleting), UInt32(text.utf8.count)] {
            withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
        }
        bytes.append(contentsOf: text.utf8)
        bytes.append(contentsOf: repeatElement(0, count: Self.capacity - text.utf8.count))
        return bytes
    }
}
