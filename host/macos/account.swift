// The standalone AP cell receives a profile-local unlock key over its own
// profile port. DNS runs off the AppKit and VM queues. The first packet also
// unlocks a remembered identity when there is no route.
import AppKit
import Foundation
import Network
import Security

private func profileKey() -> Data? {
    let path = profileDirectory() + "/account.unlock"
    let flags = O_CLOEXEC | O_NOFOLLOW
    let created = open(path, O_WRONLY | O_CREAT | O_EXCL | flags, 0o600)
    if created >= 0 {
        var bytes = [UInt8](repeating: 0, count: 32)
        let ok = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
            && PortBridge.writeAll(created, bytes, bytes.count) && fsync(created) == 0
        let closed = close(created) == 0
        guard ok && closed else { unlink(path); return nil }
        return Data(bytes)
    }
    guard errno == EEXIST else { return nil }
    let fd = open(path, O_RDONLY | O_NONBLOCK | flags)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    var bytes = [UInt8](repeating: 0, count: 32)
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
          st.st_uid == getuid(), st.st_mode & 0o077 == 0, st.st_size == 32,
          read(fd, &bytes, 32) == 32 else { return nil }
    return Data(bytes)
}

// Serialize complete port records, including a paste explicitly made in the VM window.
private let accountQueue = DispatchQueue(label: "Garden account profile")
// The AppKit thread arms one physical Command-V. The clipboard is read only
// when the focused Home field requests that gesture from inside the guest.
private weak var pasteWindow: NSWindow?
private var pasteUntil: TimeInterval = 0
func armAccountPaste(in window: NSWindow) {
    pasteWindow = window
    pasteUntil = ProcessInfo.processInfo.systemUptime + 1
}

func disarmAccountPaste(in window: NSWindow?) {
    if pasteWindow === window { pasteWindow = nil }
}

func listenForPaste(_ requests: FileHandle, write: @escaping (Data) -> Void) {
    DispatchQueue(label: "Garden account paste requests").async {
        while true {
            var id = Data()
            while id.count < 8 {
                guard let bytes = try? requests.read(upToCount: 8 - id.count), !bytes.isEmpty else { return }
                id.append(bytes)
            }
            let request = id
            DispatchQueue.main.sync {
                let window = pasteWindow
                pasteWindow = nil
                guard window?.isKeyWindow == true, ProcessInfo.processInfo.systemUptime <= pasteUntil else { return }
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                let valid = text.utf8.count <= 254 &&
                      text.unicodeScalars.allSatisfy({ $0.value >= 32 && !(127...159).contains($0.value) })
                let bytes = valid ? Data(text.utf8) : Data()
                let length = 9 + bytes.count
                let record = Data([UInt8(length >> 8), UInt8(truncatingIfNeeded: length), 3]) + request + bytes
                accountQueue.async { write(record) }
            }
        }
    }
}

private let accountNetwork = NWPathMonitor()
private let resolverQueue = DispatchQueue(label: "Garden relay DNS")
func startAccountProfile(_ output: FileHandle, requests: FileHandle) {
    listenForPaste(requests) { try? output.write(contentsOf: $0) }
    accountQueue.async {
        guard let key = profileKey(), let url = Bundle.main.url(forResource: "garden-ap", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .ascii),
              let anchor = Data(base64Encoded: pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("---") }.joined()),
              !anchor.isEmpty, anchor.count <= 3000 else {
            FileHandle.standardError.write(Data("Garden account profile unavailable\n".utf8))
            return
        }
        let name = "ap.garden.playbit.app"
        do {
            let length = 10 + name.utf8.count + anchor.count + 32
            var packet = Data([UInt8(length >> 8), UInt8(truncatingIfNeeded: length), 1])
            packet.append(contentsOf: [0, 0, 0, 0])
            packet.append(contentsOf: [17, 81, UInt8(name.utf8.count), UInt8(anchor.count >> 8), UInt8(truncatingIfNeeded: anchor.count)])
            packet.append(contentsOf: name.utf8)
            packet.append(anchor)
            packet.append(key)
            try? output.write(contentsOf: packet)
        }
        func publish(_ ip: [UInt8]) {
            accountQueue.async { try? output.write(contentsOf: Data([0, 5, 2] + ip)) }
        }
        var retry: DispatchWorkItem?
        func resolve() {
            guard accountNetwork.currentPath.status == .satisfied else { return }
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_DGRAM
            var info: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(name, nil, &hints, &info) == 0, let info else {
                publish([0, 0, 0, 0])
                let work = DispatchWorkItem { resolve() }
                retry = work
                resolverQueue.asyncAfter(deadline: .now() + 5, execute: work)
                return
            }
            defer { freeaddrinfo(info) }
            let addr = UnsafeRawPointer(info.pointee.ai_addr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            publish(withUnsafeBytes(of: addr) { Array($0) })
        }
        accountNetwork.pathUpdateHandler = { path in
            retry?.cancel()
            retry = nil
            if path.status == .satisfied { resolve() } else { publish([0, 0, 0, 0]) }
        }
        accountNetwork.start(queue: resolverQueue)
    }
}
