// host/macos/network.swift: the guest's NAT interface, and macOS leaving it
// off the network (docs/vzrun.md 2, "The network").
//
// The Mac runs one NAT network for every VM, made with the first interface
// and stopped when the last one goes. An interface asked for while macOS is
// about to stop it is dropped with the network: nothing reports it, the VM
// runs on, and the guest's DHCP is never answered. It happens to a boot right
// after another VM's end. What shows on the Mac is the interface's own end, a
// vmenet that is down and stays so, past the VM's end too: one that appears
// with this VM's start is replaced by attaching the interface anew.
import Foundation
import Virtualization

/// The Mac's ends of VM interfaces that are down, by name.
func vmenetsDown() -> Set<String> {
    var down = Set<String>()
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return down }
    defer { freeifaddrs(list) }
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let name = String(cString: entry.pointee.ifa_name)
        if name.hasPrefix("vmenet") && entry.pointee.ifa_flags & UInt32(IFF_UP) == 0 {
            down.insert(name)
        }
    }
    return down
}

/// An interface comes up within a second of the start on a loaded Mac; three
/// seconds is past that and before the guest's fourth DHCP ask, at seven.
let networkCheckSeconds = 3.0

/// Called on the VM's queue once the VM has started. `downBefore` is what was
/// down before the start, another VM's or a leftover, and is left alone. A
/// replacement can meet the same stop, so there is another look after it, and
/// `tries` replacements at most. The dropped ones stay down, and are left alone
/// from then on.
func watchNetwork(_ vm: VZVirtualMachine, queue: DispatchQueue, downBefore: Set<String>, tries: Int) {
    queue.asyncAfter(deadline: .now() + networkCheckSeconds) {
        guard vm.state == .running, let nic = vm.networkDevices.first else { return }
        let lost = vmenetsDown().subtracting(downBefore)
        if lost.isEmpty { return }
        let said = "vzrun: network: macOS left \(lost.sorted().joined(separator: " ")) down"
        if tries == 0 {
            FileHandle.standardError.write("\(said): the guest may have no network\n".data(using: .utf8)!)
            return
        }
        FileHandle.standardError.write("\(said): attaching the interface again\n".data(using: .utf8)!)
        nic.attachment = VZNATNetworkDeviceAttachment()
        watchNetwork(vm, queue: queue, downBefore: downBefore.union(lost), tries: tries - 1)
    }
}
