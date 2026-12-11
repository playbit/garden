import AppKit

@main struct CompositionTest {
    static func main() {
        var state = NativeComposition()
        let missing = NativeComposition.missing
        func cursor(_ position: Int) -> NSRange { NSRange(location: position, length: 0) }
        func check(_ packet: [UInt8]?, action: Int, before: Int, start: Int, end: Int, text: String) {
            guard let p = packet else { fatalError("no composition report") }
            precondition(p.count == 216 && p[0] == 2 && p[1] == 0x80 && p[2] == action && p[3] == 0)
            let words = p.withUnsafeBytes { buf in
                (0..<5).map { Int(UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: 4 + $0 * 4, as: UInt32.self))) }
            }
            precondition(words == [93, start, end, before, text.utf8.count])
            precondition(p[24..<24 + text.utf8.count].elementsEqual(text.utf8) && p.dropFirst(24 + text.utf8.count).allSatisfy { $0 == 0 })
        }
        state.generation = 93
        for field: UInt32 in [0, 3] {
            state.field = field
            precondition(state.replace("secret", selected: cursor(1), range: missing, decide: false) == nil)
            precondition(state.selectedRange == missing && state.sent.isEmpty && state.mark.isEmpty)
        }
        state.field = 1
        let emoji = "👩🏽‍💻"
        state.remember("x" + emoji)
        let caret = state.selectedRange.location
        let prior = NSRange(location: caret - emoji.utf16.count, length: emoji.utf16.count)
        precondition(state.replace("a", selected: cursor(1), range: NSRange(location: prior.location + 1, length: prior.length - 1), decide: false) == nil)
        check(state.replace("に", selected: cursor(1), range: prior, decide: false), action: 0, before: 1, start: 3, end: 3, text: "に")
        check(state.replace("に😀", selected: NSRange(location: 1, length: 2), range: missing, decide: false),
              action: 0, before: 1, start: 3, end: 7, text: "に😀")
        precondition(state.selectedRange.location == prior.location + 1 && state.markedRange.location == prior.location)
        precondition(state.replace("に😀", selected: cursor(2), range: missing, decide: false) == nil)
        let tooLong = String(repeating: "x", count: 193)
        precondition(state.replace(tooLong, selected: cursor(0), range: missing, decide: true) == nil)
        precondition(state.mark == "に😀" && state.sent == "x" + emoji)
        check(state.replace("本", selected: cursor(1), range: NSRange(location: prior.location + 1, length: 2), decide: false),
              action: 0, before: 1, start: 6, end: 6, text: "に本")
        check(state.replace("日本", selected: cursor(2), range: missing, decide: true),
              action: 1, before: 1, start: 6, end: 6, text: "日本")
        precondition(state.sent == "x日本" && state.markedRange == missing)
        state.reset()
        check(state.replace("e\u{301}", selected: cursor(1), range: NSRange(location: 0, length: 1), decide: false),
              action: 0, before: 1, start: 1, end: 1, text: "e\u{301}")
        check(state.cancel(), action: 2, before: 0, start: 0, end: 0, text: "")
        precondition(state.cancel() == nil)
        print("AppKit composition: UTF-16 ranges, grapheme replacement, marks, decision, cancellation, capacity and private fields passed")
    }
}
