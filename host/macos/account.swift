// The vault receives this profile's device secret over the vault port, so
// a remembered identity opens with no route (docs/vault.md).
import Foundation
import LocalAuthentication
import Security

private struct DeviceSecretError: Error {
    let status: OSStatus
}

// The signed app ID selects the private group. The profile directory's
// persistent identity selects its item, including after a rename. A VM
// started from another directory must never receive this profile's secret.
private func deviceSecret(account: String?) throws(DeviceSecretError) -> Data {
    guard let account else { throw DeviceSecretError(status: errSecIO) }
    guard let task = SecTaskCreateFromSelf(nil),
          let group = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString,
                                                     nil) as? String else {
        throw DeviceSecretError(status: errSecMissingEntitlement)
    }
    let context = LAContext()
    context.interactionNotAllowed = true
    let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrAccessGroup: group,
        kSecAttrService: "playbit.garden.vault",
        kSecAttrAccount: account,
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

private let vaultQueue = DispatchQueue(label: "Garden vault unlock")

// One record for the vault's cell: a length, the kind 1, a tag the answer
// repeats and the secret (src/sys/vault.g, host). With no secret the
// record has none either, which tells the vault to stay locked: a vault
// that hears nothing holds every request, and Home would never open.
// A start that isn't a verified installation has no installation key and
// never asks the Keychain: a source root may then run its own Bedrock,
// which reads this port (docs/system.md, "Approving a system on one
// instance"). With a key for this boot alone Bedrock is still the app's
// own, and no approval on the disk is good under that key.
func startVaultUnlock(_ output: FileHandle, account: String?, keyed: Bool) {
    let locked = Data([0, 5, 1, 0, 0, 0, 0])
    guard keyed else {
        FileHandle.standardError.write(Data("Garden device secret withheld (no installation key): the vault stays locked\n".utf8))
        try? output.write(contentsOf: locked)
        return
    }
    vaultQueue.async {
        do throws(DeviceSecretError) {
            let secret = try deviceSecret(account: account)
            try? output.write(contentsOf: Data([0, 37, 1, 0, 0, 0, 0]) + secret)
        } catch {
            let status = error.status
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            FileHandle.standardError.write(Data("Garden device secret unavailable (\(status), \(reason)): the vault stays locked\n".utf8))
            try? output.write(contentsOf: locked)
        }
    }
}
