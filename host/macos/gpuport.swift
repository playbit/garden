// host/macos/gpuport.swift: the GPU port, the ring port and the ring
// behind them (docs/m7.md 3; cell/gpu.h). With gpu=1, vzrun attaches ports
// 3 and 5 of the console device and a virtio device of its own that the
// guest has no driver for. The device is there for one call,
// guestMemoryMapping: Bedrock writes where the ring's three pieces are in the
// guest's physical memory on the ring port, which only Bedrock holds, vzrun maps
// them, and from then on the cell that holds the ring and
// host/macos/gpuring.c pass frames through that memory, the GPU port
// carrying only the bytes that wake a sleeping side. Before Bedrock executes
// itself it asks for the ring back on the ring port, and its next life
// makes a ring of its own.

import Foundation
import Virtualization

final class GPUPort: NSObject, VZCustomVirtioDeviceConfigurationDelegate, VZCustomVirtioDeviceDelegate {
    let queue = DispatchQueue(label: "garden.vzrun.gpuport")
    var device: VZCustomVirtioDevice?
    let toGuest = Pipe() // the GPU port: knocks, the cell's and vzrun's
    let fromGuest = Pipe()
    let ringToGuest = Pipe() // the ring port: Bedrock's records and vzrun's answer
    let ringFromGuest = Pipe()
    var mappings: [VZGuestMemoryMapping] = [] // kept: a mapping lives as long as it is held
    private let backend = NSCondition()
    private var backendReady = false

    func didConfigureBackend() {
        backend.lock()
        backendReady = true
        backend.signal()
        backend.unlock()
    }

    // A trial root may need its ring back before AppKit has a surface.
    // In that case the control reader cancels this ring before it serves Dawn.
    private func waitForBackend() -> Bool {
        backend.lock()
        defer { backend.unlock() }
        while !backendReady && !Thread.current.isCancelled { backend.wait() }
        return !Thread.current.isCancelled
    }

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

    func ringPort() -> VZVirtioConsolePortConfiguration {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-gpu-ring"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: ringToGuest.fileHandleForReading,
            fileHandleForWriting: ringFromGuest.fileHandleForWriting)
        return port
    }

    // The pieces at Bedrock's addresses, mapped through the device and kept in
    // mappings until Bedrock takes the ring back.
    func map(_ address: [UInt64]) -> [UnsafeMutablePointer<UInt8>?] {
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
        return pieces
    }

    // The thread that reads Bedrock's records on the ring port. A setup maps the
    // pieces and starts a thread that serves the ring. A release has that
    // thread end every stream and return, unmaps the pieces and answers:
    // the next life of Bedrock, whose pool is on the memory this one gives back,
    // comes once vzrun touches none of it (docs/m7.md 4). The two come in
    // that order, a release only for a ring set up; anything else is a
    // bug of Bedrock's, and vzrun ends. A guest that never names gpu=<cell>
    // writes no record and the thread waits in its read until vzrun ends.
    func start() {
        let t = Thread { [self] in
            let ringIn = ringFromGuest.fileHandleForReading.fileDescriptor
            let ringOut = ringToGuest.fileHandleForWriting.fileDescriptor
            let inFd = fromGuest.fileHandleForReading.fileDescriptor
            let outFd = toGuest.fileHandleForWriting.fileDescriptor
            var serving: (ring: Thread, done: DispatchSemaphore)? = nil
            while true {
                var address = [UInt64](repeating: 0, count: Int(GPURING_PIECES))
                let kind = gpuring_read_control(ringIn, &address)
                if kind == GPURING_SETUP && serving == nil {
                    let pieces = map(address)
                    let done = DispatchSemaphore(value: 0)
                    let ring = Thread { [self] in
                        if waitForBackend() {
                            var p = pieces
                            gpuring_serve(&p, inFd, outFd)
                        }
                        done.signal()
                    }
                    serving = (ring, done)
                    ring.qualityOfService = .userInteractive
                    ring.start()
                } else if kind == GPURING_RELEASE, let active = serving {
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    backend.lock()
                    active.ring.cancel()
                    backend.signal()
                    backend.unlock()
                    gpuring_release()
                    active.done.wait()
                    queue.sync { mappings.removeAll() }
                    serving = nil
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                    FileHandle.standardError.write(
                        String(format: "vzrun: gpu: the ring given back for Bedrock's restart in %.1f ms\n", ms)
                            .data(using: .utf8)!)
                    if gpuring_released(ringOut) != 0 { fail("gpu: the ring port's pipe failed") }
                } else {
                    fail("gpu: the ring port's bytes are not Bedrock's setup and release, in that order")
                }
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
}
