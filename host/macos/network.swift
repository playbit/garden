// host/macos/network.swift: the guest's NAT interface, and macOS leaving it
// off the network (docs/vzrun.md 2, "The network").
//
// The Mac runs one NAT network for every VM, made with the first interface
// and stopped when the last one goes. An interface asked for while macOS is
// about to stop it is dropped with the network: the VM runs on, and the guest's
// DHCP is never answered. It happens to a boot right after another VM's end.
// Some drops the framework reports, and leaves no attachment: it is made
// again. Others it says nothing of, and what shows on the Mac is the
// interface's own end, a vmenet that is down and has never carried a packet,
// and stays so: one that appears with this VM's start is replaced by attaching
// the interface anew.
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

/// One look a second for this long after the start, and after a replacement:
/// an interface asked for behind the network's stop shows only once that stop
/// is done, a few seconds in.
let networkLooks = 20
/// An interface coming up is silent and down too, for up to three seconds seen
/// on a loaded Mac: it is lost at this many looks in a row, four seconds apart
/// from first to last.
let networkLooksLost = 5

/// `body` on the VM's queue a second from now, of a VM that runs: a paused one
/// is waited for, and one that ended is left.
private func inASecond(_ vm: VZVirtualMachine, queue: DispatchQueue, _ body: @escaping () -> Void) {
    queue.asyncAfter(deadline: .now() + 1) {
        switch vm.state {
        case .running: body()
        case .pausing, .paused, .resuming: inASecond(vm, queue: queue, body)
        default: return
        }
    }
}

/// Called on the VM's queue once the VM has started. `before` is what was
/// silent before the start, another VM's or a leftover, and is left alone. So
/// is all that is silent at a replacement, which came before it: a dropped
/// vmenet stays. A replacement can meet the same stop, so it is looked for in
/// turn, `tries` replacements at most.
/// `down` counts the looks in a row each silent interface has been seen in.
func watchNetwork(_ vm: VZVirtualMachine, queue: DispatchQueue, before: Set<SilentVmenet>, tries: Int,
                  looks: Int = networkLooks, down: [SilentVmenet: Int] = [:]) {
    if looks == 0 { return }
    inASecond(vm, queue: queue) {
        guard let nic = vm.networkDevices.first else { return }
        var now: [SilentVmenet: Int] = [:]
        for silent in silentVmenets().subtracting(before) { now[silent] = (down[silent] ?? 0) + 1 }
        let lost = Set(now.filter { $0.value >= networkLooksLost }.keys)
        let failed = nic.attachment == nil
        if lost.isEmpty && !failed {
            watchNetwork(vm, queue: queue, before: before, tries: tries, looks: looks - 1, down: now)
            return
        }
        let said = failed
            ? "vzrun: network: no interface is attached"
            : "vzrun: network: macOS left \(lost.map(\.name).sorted().joined(separator: " ")) down"
        if tries == 0 {
            FileHandle.standardError.write("\(said): the guest may have no network\n".data(using: .utf8)!)
            return
        }
        FileHandle.standardError.write("\(said): attaching the interface again\n".data(using: .utf8)!)
        nic.attachment = VZNATNetworkDeviceAttachment()
        watchNetwork(vm, queue: queue, before: before.union(now.keys), tries: tries - 1)
    }
}
