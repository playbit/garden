// Native source and native reader are separate processes. They communicate only
// with the named pasteboard and print callbacks for the integration driver.
import AppKit

private let types: [[NSPasteboard.PasteboardType]] = [
    [.string, .init("app.garden.test.one")], [.init("app.garden.test.two"), .string]
]

private func fixture(_ i: Int, _ f: Int) -> Data {
    switch (i, f) {
    case (0, 0): return Data("first".utf8)
    case (0, 1): return Data([1, 0, 255])
    case (1, 0): return Data((0..<(256 * 1024 + 3)).map { UInt8($0 % 251) })
    case (1, 1): return Data("second".utf8)
    default: preconditionFailure()
    }
}

private func report(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }

private final class Source: NSObject, NSPasteboardItemDataProvider {
    var indices: [ObjectIdentifier: Int] = [:]
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        let i = indices[ObjectIdentifier(item)]!
        let f = types[i].firstIndex(of: type)!
        report("provided \(i) \(f)")
        precondition(item.setData(fixture(i, f), forType: type))
    }
}

private func source(_ board: NSPasteboard) -> Never {
    let provider = Source()
    var items: [NSPasteboardItem] = []
    for i in 0..<2 {
        let item = NSPasteboardItem()
        provider.indices[ObjectIdentifier(item)] = i
        for f in 0..<2 {
            let type = types[i][f]
            let ok = type == .string ? item.setData(fixture(i, f), forType: type)
                                     : item.setDataProvider(provider, forTypes: [type])
            precondition(ok)
        }
        items.append(item)
    }
    board.clearContents()
    precondition(board.writeObjects(items))
    report("ready")
    withExtendedLifetime((provider, items)) { RunLoop.main.run() }
    exit(0)
}

private func check(_ board: NSPasteboard, _ operation: String) {
    let items = board.pasteboardItems ?? []
    precondition(items.count == 2)
    for (i, item) in items.enumerated() { precondition(item.types == types[i]) }
    switch operation {
    case "list": break
    case "orphan":
        precondition(items[0].data(forType: .string) == Data())
        precondition(items[0].data(forType: types[0][1]) == nil)
    case "second": precondition(items[1].data(forType: types[1][0]) == fixture(1, 0))
    case "all":
        for i in 0..<2 { for f in 0..<2 { precondition(items[i].data(forType: types[i][f]) == fixture(i, f)) } }
    default: preconditionFailure()
    }
    report("ok")
}

private func sendKey(_ command: String, board: String, pid: pid_t) {
    guard let app = NSRunningApplication(processIdentifier: pid) else { fatalError("no Garden instance with this PID") }
    let center = DistributedNotificationCenter.default()
    let channel = "garden.test.clipboard." + board + ".key." + String(pid)
    let request = UUID().uuidString
    final class Reply { var status: String? }
    let reply = Reply()
    let observer = center.addObserver(forName: .init(channel + "." + request), object: nil, queue: .main) { note in
        reply.status = note.object as? String
    }
    defer { center.removeObserver(observer) }
    _ = app.activate(options: [.activateAllWindows])
    let activating = Date(timeIntervalSinceNow: 2)
    while !app.isActive && Date() < activating {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    center.postNotificationName(.init(channel), object: command, userInfo: ["request": request], deliverImmediately: true)
    let deadline = Date(timeIntervalSinceNow: 6)
    while reply.status == nil && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    guard reply.status == "ok" else {
        let reason = reply.status ?? "no acknowledgement from the requested test window"
        FileHandle.standardError.write(Data(("ClipboardTest " + command + ": " + reason + "\n").utf8))
        exit(1)
    }
}

@main struct ClipboardFixture {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3, UUID(uuidString: args[2]) != nil else { exit(2) }
        _ = NSApplication.shared
        let board = NSPasteboard(name: .init("garden.test.clipboard." + args[2]))
        switch args[1] {
        case "source": source(board)
        case "list", "second", "all", "orphan": check(board, args[1])
        case "expire":
            let items = board.pasteboardItems ?? []
            precondition(items.count == 1 && items[0].types.count == 9)
            for (i, type) in items[0].types.enumerated() {
                precondition(type.rawValue == "app.garden.test.timeout." + String(i))
                let bytes = items[0].data(forType: type)
                precondition(bytes == (i == 8 ? Data("recovered".utf8) : nil))
            }
        case "completed":
            precondition(board.data(forType: .init("app.garden.test.completed")) == Data("complete".utf8))
        case "focus", "paste", "enter":
            guard args.count == 4, let pid = Int32(args[3]), pid > 0 else { exit(2) }
            sendKey(args[1], board: args[2], pid: pid)
        case "blur":
            // Put keyboard focus in a different native window long enough
            // for Garden to receive didResignKey before resuming the test.
            precondition(NSApp.setActivationPolicy(.regular))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 80),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Clipboard focus test"
            _ = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                      object: window, queue: .main) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exit(0) }
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(1) }
            NSApp.run()
        case "write-text":
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            board.clearContents()
            precondition(board.setData(bytes, forType: .string))
        case "read-text":
            guard let bytes = board.data(forType: .string) else { exit(1) }
            FileHandle.standardOutput.write(bytes)
        case "replace":
            board.clearContents()
            precondition(board.setString("replacement", forType: .string))
        case "release": board.releaseGlobally()
        default: exit(2)
        }
    }
}
