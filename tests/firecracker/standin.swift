// Firecracker's command line on a Mac, for tests of host/firecracker/run.py.
// Takes the same configuration file and gives the guest the same virtio PCI
// devices, with vsock ports on the same Unix sockets. It says nothing about
// Nitro: this guest has a device tree, a virtio console and no UEFI.
import Foundation
import Virtualization

setvbuf(stdout, nil, _IONBF, 0)
func fail(_ why: String) -> Never {
    FileHandle.standardError.write(Data("standin: \(why)\n".utf8))
    exit(1)
}
let words = CommandLine.arguments
guard let at = words.firstIndex(of: "--config-file"), words.count > at + 1,
      let data = FileManager.default.contents(atPath: words[at + 1]),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let boot = json["boot-source"] as? [String: Any],
      let machine = json["machine-config"] as? [String: Any],
      let drives = json["drives"] as? [[String: Any]],
      let vsock = json["vsock"] as? [String: Any]
else { fail("no usable --config-file") }

// A guest's connection to host port N goes to the socket PATH_N, and is reset
// when nobody listens there (Firecracker docs/vsock.md).
final class Vsock: NSObject, VZVirtioSocketListenerDelegate {
    let path: String
    var open: [VZVirtioSocketConnection] = []
    init(path: String) { self.path = path }

    func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                  from device: VZVirtioSocketDevice) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let name = Array("\(path)_\(connection.destinationPort)".utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in name.enumerated() { buf[i] = b }
        }
        let done = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if done != 0 {
            close(fd)
            return false
        }
        open.append(connection)
        copy(connection.fileDescriptor, fd)
        copy(fd, connection.fileDescriptor)
        return true
    }

    func copy(_ from: Int32, _ to: Int32) {
        Thread {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(from, &buf, buf.count)
                if n <= 0 { break }
                var sent = 0
                while sent < n {
                    let w = buf.withUnsafeBytes { write(to, $0.baseAddress! + sent, n - sent) }
                    if w <= 0 { return }
                    sent += w
                }
            }
            shutdown(to, SHUT_WR)
        }.start()
    }
}

final class Ended: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ vm: VZVirtualMachine) {
        Thread.sleep(forTimeInterval: 0.2) // for the console's last bytes
        exit(0)
    }
    func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) { fail("\(error)") }
}

signal(SIGPIPE, SIG_IGN)
// The runner's lock on the store came with this process. The framework takes
// its own on the same file, which Firecracker does not, so make way for it.
for fd: Int32 in 3..<64 { flock(fd, LOCK_UN) }
let config = VZVirtualMachineConfiguration()
let loader = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: boot["kernel_image_path"] as! String))
loader.initialRamdiskURL = URL(fileURLWithPath: boot["initrd_path"] as! String)
loader.commandLine = (boot["boot_args"] as! String).replacingOccurrences(of: "console=ttyS0", with: "console=hvc0")
config.bootLoader = loader
config.cpuCount = machine["vcpu_count"] as! Int
config.memorySize = UInt64(machine["mem_size_mib"] as! Int) << 20
let console = VZVirtioConsoleDeviceSerialPortConfiguration()
let output = Pipe()
console.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil,
                                                      fileHandleForWriting: output.fileHandleForWriting)
// The framework starts a guest that resets itself again. Firecracker exits.
Thread {
    var tail = Data()
    while true {
        let data = output.fileHandleForReading.availableData
        FileHandle.standardOutput.write(data)
        tail = tail.suffix(32) + data
        if tail.range(of: Data("Rebooting in ".utf8)) != nil { exit(0) }
    }
}.start()
config.serialPorts = [console]
config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
do {
    config.storageDevices = try drives.map {
        VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
            url: URL(fileURLWithPath: $0["path_on_host"] as! String), readOnly: $0["is_read_only"] as! Bool,
            cachingMode: .automatic, synchronizationMode: .full))
    }
    try config.validate()
} catch { fail("\(error)") }

let vm = VZVirtualMachine(configuration: config)
let ended = Ended(), sockets = Vsock(path: vsock["uds_path"] as! String), listener = VZVirtioSocketListener()
vm.delegate = ended
listener.delegate = sockets
let device = vm.socketDevices[0] as! VZVirtioSocketDevice
for port: UInt32 in 7000...7011 { device.setSocketListener(listener, forPort: port) }
vm.start { if case .failure(let error) = $0 { fail("\(error)") } }
RunLoop.main.run()
