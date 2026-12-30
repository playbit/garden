// host/macos/network.swift: the guest's NAT interface, and macOS leaving it
// off the network (docs/vzrun.md 2, "The network").
//
// The Mac runs one NAT network for every VM, made with the first interface
// and stopped when the last one goes. An interface asked for while macOS is
// about to stop it is dropped with the network: nothing reports it, the VM
// runs on, and the guest's DHCP is never answered. It happens to a boot right
// after another VM's end. What shows on the Mac is the interface's own end, a
// vmenet that is down and has never carried a packet, and stays so: one that
// appears with this VM's start is replaced by attaching the interface anew.
import Foundation
import Virtualization

/// A VM interface's end on the Mac that is down and has carried nothing. macOS
/// uses a name again, so the time it last changed is part of which one it is.
struct SilentVmenet: Hashable {
    let name: String
    let changed: Int32
}

/// An ending VM's vmenet is down for a moment too, with packets counted.
func silentVmenets() -> Set<SilentVmenet> {
    var found = Set<SilentVmenet>()
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return found }
    defer { freeifaddrs(list) }
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
        // The link's own entry is the one that has the counters.
        guard entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
            entry.pointee.ifa_flags & UInt32(IFF_UP) == 0,
            let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self).pointee,
            data.ifi_ipackets == 0 && data.ifi_opackets == 0
        else { continue }
        let name = String(cString: entry.pointee.ifa_name)
        if name.hasPrefix("vmenet") {
            found.insert(SilentVmenet(name: name, changed: data.ifi_lastchange.tv_sec))
        }
    }
    return found
}

/// An interface still coming up is silent and down as well, for under two
/// seconds on a loaded Mac: one is lost when two looks this far apart see it.
let networkLookSeconds = 2.0

/// `look` on the VM's queue after that long, of a VM that runs: a paused one
/// is waited for, and one that ended is left.
private func look(at vm: VZVirtualMachine, queue: DispatchQueue, _ body: @escaping () -> Void) {
    queue.asyncAfter(deadline: .now() + networkLookSeconds) {
        switch vm.state {
        case .running: body()
        case .pausing, .paused, .resuming: look(at: vm, queue: queue, body)
        default: return
        }
    }
}

/// Called on the VM's queue once the VM has started. `before` is what was
/// silent before the start, another VM's or a leftover, and is left alone. A
/// replacement can meet the same stop, so there is another look after it, and
/// `tries` replacements at most. The dropped ones stay, and are left alone
/// from then on.
func watchNetwork(_ vm: VZVirtualMachine, queue: DispatchQueue, before: Set<SilentVmenet>, tries: Int) {
    look(at: vm, queue: queue) {
        let seen = silentVmenets().subtracting(before)
        if seen.isEmpty { return }
        look(at: vm, queue: queue) {
            let lost = seen.intersection(silentVmenets())
            guard !lost.isEmpty, let nic = vm.networkDevices.first else { return }
            let names = lost.map(\.name).sorted().joined(separator: " ")
            let said = "vzrun: network: macOS left \(names) down"
            if tries == 0 {
                FileHandle.standardError.write("\(said): the guest may have no network\n".data(using: .utf8)!)
                return
            }
            FileHandle.standardError.write("\(said): attaching the interface again\n".data(using: .utf8)!)
            nic.attachment = VZNATNetworkDeviceAttachment()
            watchNetwork(vm, queue: queue, before: before.union(lost), tries: tries - 1)
        }
    }
}
