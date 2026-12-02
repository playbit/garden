// The standalone AP cell receives the relay's address, name and trust
// anchor over its own profile port. DNS runs off the AppKit and VM queues.
// The vault receives this profile's device secret over the vault port, so
// a remembered identity opens with no route (docs/vault.md).
import AppKit
import Foundation
import LocalAuthentication
import Network
import Security

private struct DeviceSecretError: Error {
    let status: OSStatus
}

// The signed app ID selects the private group. The profile directory's
// persistent identity selects its item, including after a rename. A VM
// started from another directory must never receive this profile's secret.
private func deviceSecret() throws(DeviceSecretError) -> Data {
    guard let task = SecTaskCreateFromSelf(nil),
          let group = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString,
                                                     nil) as? String else {
        throw DeviceSecretError(status: errSecMissingEntitlement)
    }
    let directory = URL(fileURLWithPath: profileDirectory(), isDirectory: true).resolvingSymlinksInPath()
    guard let ids = try? directory.resourceValues(forKeys: [.fileIdentifierKey, .volumeUUIDStringKey,
                                                             .volumeSupportsPersistentIDsKey]),
          ids.volumeSupportsPersistentIDs == true, let volume = ids.volumeUUIDString,
          let inode = ids.fileIdentifier else { throw DeviceSecretError(status: errSecIO) }
    let context = LAContext()
    context.interactionNotAllowed = true
    let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrAccessGroup: group,
        kSecAttrService: "playbit.garden.vault",
        kSecAttrAccount: "\(volume)/\(inode)",
        kSecUseDataProtectionKeychain: true,
        kSecAttrSynchronizable: false,
        kSecUseAuthenticationContext: context,
    ]
    var query = item
    query[kSecReturnData] = true
    var result: CFTypeRef?
    var status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound {
        var bytes = [UInt8](repeating: 0, count: 32)
        status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw DeviceSecretError(status: status) }
        let secret = Data(bytes)
        var add = item
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecValueData] = secret
        status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { return secret }
        guard status == errSecDuplicateItem else { throw DeviceSecretError(status: status) }
        // A concurrent first launch won. Read its item once, even if it has since locked.
        status = SecItemCopyMatching(query as CFDictionary, &result)
    }
    guard status == errSecSuccess else { throw DeviceSecretError(status: status) }
    guard let secret = result as? Data, secret.count == 32 else { throw DeviceSecretError(status: errSecDecode) }
    return secret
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
        do throws(DeviceSecretError) {
            let secret = try deviceSecret()
            try? output.write(contentsOf: Data([0, 37, 1, 0, 0, 0, 0]) + secret)
        } catch {
            let status = error.status
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            FileHandle.standardError.write(Data("Garden device secret unavailable (\(status), \(reason)): the vault stays locked\n".utf8))
            try? output.write(contentsOf: Data([0, 5, 1, 0, 0, 0, 0]))
        }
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
