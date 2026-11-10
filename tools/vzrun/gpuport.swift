// tools/vzrun/gpuport.swift: the GPU port and the ring behind it
// (docs/m7.md 3; cell/gpu.h). With gpu=1, vzrun attaches port 3 of the
// console device and a virtio device of its own that the guest has no
// driver for. The device is there for one call, guestMemoryMapping: sv
// writes where the ring's three pieces are in the guest's physical memory
// as the port's first bytes, vzrun maps them, and from then on the cell
// that holds the ring and tools/vzrun/gpuring.c pass frames through that
// memory, the port carrying only the bytes that wake a sleeping side.

import Foundation
import Virtualization

final class GPUPort: NSObject, VZCustomVirtioDeviceConfigurationDelegate, VZCustomVirtioDeviceDelegate {
    let queue = DispatchQueue(label: "garden.vzrun.gpuport")
    var device: VZCustomVirtioDevice?
    let toGuest = Pipe()
    let fromGuest = Pipe()
    var mappings: [VZGuestMemoryMapping] = [] // kept: a mapping lives as long as it is held

    // A device no driver in Linux claims: the guest's virtio core lists it
    // and nothing binds, which is all the mapping call needs (docs/m7.md 3,
    // what spike S1 found).
    func configuration() -> VZCustomVirtioDeviceConfiguration {
        let c = VZCustomVirtioDeviceConfiguration()
        c.deviceID = 62
        c.pciClassID = 0xff // unassigned
        c.pciSubclassID = 0
        c.virtioQueueCount = 1
        c.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return c
    }

    func customVirtioConfiguration(
        _ deviceConfiguration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice
    ) {
        self.device = device
        device.delegate = self
    }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        while let element = queue.nextElement() { element.returnToQueue() } // nothing drives the queue
    }

    func port() -> VZVirtioConsolePortConfiguration {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-gpu"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: toGuest.fileHandleForReading,
            fileHandleForWriting: fromGuest.fileHandleForWriting)
        return port
    }

    // The thread that waits for sv's setup record, maps the pieces and
    // serves the ring. A guest that never names gpu=<cell> writes no record
    // and the thread waits in its read until vzrun ends.
    func start() {
        let t = Thread { [self] in
            let inFd = fromGuest.fileHandleForReading.fileDescriptor
            let outFd = toGuest.fileHandleForWriting.fileDescriptor
            var address = [UInt64](repeating: 0, count: Int(GPURING_PIECES))
            if gpuring_read_setup(inFd, &address) != 0 {
                fail("gpu: the GPU port's first bytes are not sv's setup record")
            }
            var pieces: [UnsafeMutablePointer<UInt8>?] = []
            queue.sync {
                guard let dev = device else { fail("gpu: no device to map guest memory through") }
                for a in address {
                    guard let m = dev.guestMemoryMapping(atPhysicalAddress: a, length: Int(GPURING_PIECE_BYTES)) else {
                        fail("gpu: cannot map the guest's memory at 0x\(String(a, radix: 16))")
                    }
                    mappings.append(m)
                    pieces.append(m.mutableBytes.assumingMemoryBound(to: UInt8.self))
                }
            }
            gpuring_serve(&pieces, inFd, outFd)
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
}
