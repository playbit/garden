// tools/vzrun.swift: boots the Garden kernel and initramfs in a VM made by
// Virtualization.framework, with nested virtualization on so that the kernel's
// KVM can run cells. docs/m1.md section 1.3.
//
//   vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus>
//         [share=<dir>] [disk=<image>]
//
// The virtio console is the terminal: the guest's hvc0 reads stdin and writes
// stdout. With share=<dir>, that directory is shared as virtio-fs tag
// "garden". With disk=<image>, that file is a virtio-blk device: the store
// (docs/m2.md 2), written through to the drive on every flush the guest asks
// for. A virtio entropy device is always attached: sv's ids are random.
// Nothing else: no network, no balloon.
//
// vzrun does not parse the console. Exit status: 0 when the guest powered
// off; 1 for a usage or setup error; 2 when the VM stopped with an error;
// 3 when the guest was still running after the timeout.
//
// build.sh compiles this with swiftc and ad-hoc signs it with
// tools/vzrun.entitlements (com.apple.security.virtualization).
import Foundation
import Virtualization

// Long enough for apps/hello's million synchronous round trips (M0 measured
// 33 s nested); a guest that is still up after this has hung.
let timeoutSeconds = 120.0

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(("vzrun: " + message + "\n").data(using: .utf8)!)
    exit(status)
}

let usage =
    "usage: vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus> [share=<dir>] [disk=<image>]"
let args = CommandLine.arguments
if args.count < 6 || args.count > 8 {
    fail(usage)
}
let kernelURL = URL(fileURLWithPath: args[1])
let initrdURL = URL(fileURLWithPath: args[2])
let commandLine = args[3]
guard let memoryMiB = UInt64(args[4]), memoryMiB > 0 else { fail("memory: not a positive number of MiB") }
guard let cpus = Int(args[5]), cpus > 0 else { fail("cpus: not a positive number") }
var shareDir: String? = nil
var diskPath: String? = nil
for arg in args.dropFirst(6) {
    if arg.hasPrefix("share=") {
        shareDir = String(arg.dropFirst("share=".count))
    } else if arg.hasPrefix("disk=") {
        diskPath = String(arg.dropFirst("disk=".count))
    } else {
        fail(usage)
    }
}

for url in [kernelURL, initrdURL] where !FileManager.default.isReadableFile(atPath: url.path) {
    fail("cannot read \(url.path)")
}
if !VZGenericPlatformConfiguration.isNestedVirtualizationSupported {
    fail("nested virtualization is not supported on this machine (needs an M3 or later and macOS 15 or later)")
}

let bootLoader = VZLinuxBootLoader(kernelURL: kernelURL)
bootLoader.initialRamdiskURL = initrdURL
bootLoader.commandLine = commandLine

let platform = VZGenericPlatformConfiguration()
platform.isNestedVirtualizationEnabled = true

let console = VZVirtioConsoleDeviceSerialPortConfiguration()
console.attachment = VZFileHandleSerialPortAttachment(
    fileHandleForReading: FileHandle.standardInput,
    fileHandleForWriting: FileHandle.standardOutput)

let config = VZVirtualMachineConfiguration()
config.bootLoader = bootLoader
config.platform = platform
config.cpuCount = cpus
config.memorySize = memoryMiB * 1024 * 1024
config.serialPorts = [console]
if let dir = shareDir {
    let share = VZSharedDirectory(url: URL(fileURLWithPath: dir), readOnly: false)
    let device = VZVirtioFileSystemDeviceConfiguration(tag: "garden")
    device.share = VZSingleDirectoryShare(directory: share)
    config.directorySharingDevices = [device]
}
if let path = diskPath {
    // Synchronization .full: a flush from the guest (sv's fsync) reaches the
    // drive, not only the Mac's page cache, which is what a commit with SYNC
    // promises (docs/m2.md 3).
    let attachment: VZDiskImageStorageDeviceAttachment
    do {
        attachment = try VZDiskImageStorageDeviceAttachment(
            url: URL(fileURLWithPath: path), readOnly: false,
            cachingMode: .automatic, synchronizationMode: .full)
    } catch {
        fail("cannot attach \(path) as a disk: \(error.localizedDescription)")
    }
    config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: attachment)]
}
config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
do {
    try config.validate()
} catch {
    fail("configuration rejected: \(error.localizedDescription)")
}

// The VM is created on, and must be driven from, the main queue; the delegate
// and the timeout fire there too.
final class Delegate: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ vm: VZVirtualMachine) {
        exit(0)
    }
    func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) {
        fail("the VM stopped with an error: \(error.localizedDescription)", status: 2)
    }
}
let delegate = Delegate()
let vm = VZVirtualMachine(configuration: config)
vm.delegate = delegate
vm.start { result in
    if case .failure(let error) = result {
        fail("cannot start the VM: \(error.localizedDescription)")
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
    fail("the guest is still running after \(Int(timeoutSeconds)) s", status: 3)
}
dispatchMain()
