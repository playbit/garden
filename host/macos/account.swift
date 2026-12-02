// The standalone AP cell receives the relay's address, name and trust
// anchor over its own profile port. DNS runs off the AppKit and VM queues.
// The vault receives this profile's device secret over the vault port, so
// a remembered identity opens with no route (docs/vault.md).
import AppKit
import Foundation
import Network
import Security

// The profile's device secret, 32 random bytes in a mode-0600 file of its
// own, made at the first start.
private func deviceSecret() -> Data? {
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

private let accountQueue = DispatchQueue(label: "Garden account profile")

private let accountNetwork = NWPathMonitor()
private let resolverQueue = DispatchQueue(label: "Garden relay DNS")
// One record for the vault's cell: a length, the kind 1, a tag the answer
// repeats and the secret (src/sys/vault.g, host). With no secret the
// record has none either, which tells the vault to stay locked: a vault
// that hears nothing holds every request, and Home would never open.
func startVaultUnlock(_ output: FileHandle) {
    accountQueue.async {
        guard let secret = deviceSecret() else {
            FileHandle.standardError.write(Data("Garden device secret unavailable: the vault stays locked\n".utf8))
            try? output.write(contentsOf: Data([0, 5, 1, 0, 0, 0, 0]))
            return
        }
        try? output.write(contentsOf: Data([0, 37, 1, 0, 0, 0, 0]) + secret)
    }
}

func startAccountProfile(_ output: FileHandle) {
    accountQueue.async {
        guard let url = Bundle.main.url(forResource: "garden-ap", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .ascii),
              let anchor = Data(base64Encoded: pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("---") }.joined()),
              !anchor.isEmpty, anchor.count <= 3000 else {
            FileHandle.standardError.write(Data("Garden account profile unavailable\n".utf8))
            return
        }
        let name = "ap.garden.playbit.app"
        do {
            let length = 10 + name.utf8.count + anchor.count
            var packet = Data([UInt8(length >> 8), UInt8(truncatingIfNeeded: length), 1])
            packet.append(contentsOf: [0, 0, 0, 0])
            packet.append(contentsOf: [17, 81, UInt8(name.utf8.count), UInt8(anchor.count >> 8), UInt8(truncatingIfNeeded: anchor.count)])
            packet.append(contentsOf: name.utf8)
            packet.append(anchor)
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
