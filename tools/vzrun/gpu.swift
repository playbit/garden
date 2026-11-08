// tools/vzrun/gpu.swift: the virtio-gpu device vzrun implements with the
// framework's custom virtio device (docs/vzrun.md 1), so that the guest's
// frames reach the screen at the screen's rate. The kernel's driver speaks
// to it as to any virtio-gpu: one scanout, 2D resources backed by the
// guest's pages, a transfer of the damaged rectangle and a flush per
// frame, an EDID that names the screen's rate so that the driver's vblank
// timer runs at it. Every command's lengths and ids are checked; a bad
// one gets an error response and is counted, never a crash. The structs
// are <linux/virtio_gpu.h>'s, read and written as little-endian bytes.
import Foundation
import Metal
import Virtualization

let VZGPU_RESOURCES_MAX = 16    // the driver makes two dumb buffers and a cursor
let VZGPU_BACKING_MAX = 4096    // pages of a 16 MiB buffer
let VZGPU_SIDE_MAX = 8192
let VZGPU_FRAME_SLOTS = 4       // the layer's three drawables in flight, and one for the next flush

// The protocol's numbers.
let GPU_F_EDID: UInt32 = 1
let CMD_GET_DISPLAY_INFO: UInt32 = 0x0100, CMD_RESOURCE_CREATE_2D: UInt32 = 0x0101
let CMD_RESOURCE_UNREF: UInt32 = 0x0102, CMD_SET_SCANOUT: UInt32 = 0x0103
let CMD_RESOURCE_FLUSH: UInt32 = 0x0104, CMD_TRANSFER_TO_HOST_2D: UInt32 = 0x0105
let CMD_RESOURCE_ATTACH_BACKING: UInt32 = 0x0106, CMD_RESOURCE_DETACH_BACKING: UInt32 = 0x0107
let CMD_GET_EDID: UInt32 = 0x010a
let RESP_OK_NODATA: UInt32 = 0x1100, RESP_OK_DISPLAY_INFO: UInt32 = 0x1101, RESP_OK_EDID: UInt32 = 0x1104
let RESP_ERR_UNSPEC: UInt32 = 0x1200, RESP_ERR_OUT_OF_MEMORY: UInt32 = 0x1201
let RESP_ERR_INVALID_SCANOUT_ID: UInt32 = 0x1202, RESP_ERR_INVALID_RESOURCE_ID: UInt32 = 0x1203
let RESP_ERR_INVALID_PARAMETER: UInt32 = 0x1205
let FLAG_FENCE: UInt32 = 1
let HDR_SIZE = 24

func u32(_ d: Data, _ at: Int) -> UInt32 { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) } }
func u64(_ d: Data, _ at: Int) -> UInt64 { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) } }
func put32(_ d: inout Data, _ at: Int, _ v: UInt32) { d.withUnsafeMutableBytes { $0.storeBytes(of: v, toByteOffset: at, as: UInt32.self) } }
func put64(_ d: inout Data, _ at: Int, _ v: UInt64) { d.withUnsafeMutableBytes { $0.storeBytes(of: v, toByteOffset: at, as: UInt64.self) } }

// A 2D resource: its pixels on the host, and the guest's pages behind it.
final class Resource {
    let id: UInt32
    let width: Int
    let height: Int
    let pixels: UnsafeMutableRawPointer // width * height * 4, B G R X as the driver lays it out
    var backing: [(UnsafeMutableRawPointer, Int)] = [] // the guest's pages, in order, as host pointers
    var starts: [Int] = []                              // each entry's offset in the backing's linear bytes
    var mappings: [VZGuestMemoryMapping] = []          // kept, since a mapping lives as long as it is held

    init(id: UInt32, width: Int, height: Int) {
        self.id = id
        self.width = width
        self.height = height
        pixels = UnsafeMutableRawPointer.allocate(byteCount: width * height * 4, alignment: 4096)
        pixels.initializeMemory(as: UInt8.self, repeating: 0, count: width * height * 4)
    }
    deinit { pixels.deallocate() }

    func attach(_ entries: [(UnsafeMutableRawPointer, Int)], _ maps: [VZGuestMemoryMapping]) {
        backing = entries
        mappings = maps
        starts = []
        var at = 0
        for (_, len) in entries {
            starts.append(at)
            at += len
        }
    }

    func detach() {
        backing = []
        starts = []
        mappings = []
    }

    // count bytes from the backing's linear offset `from` to dst. cursor is
    // the entry the last copy ended in: a transfer's rows go forward, so
    // the walk over the entries is one per transfer, not one per row.
    func copyFromGuest(from: Int, count: Int, to dst: UnsafeMutableRawPointer, cursor: inout Int) -> Bool {
        if backing.isEmpty { return false }
        while cursor > 0 && starts[cursor] > from { cursor -= 1 }
        while cursor + 1 < backing.count && starts[cursor + 1] <= from { cursor += 1 }
        var i = cursor
        var off = from - starts[i]
        var left = count
        var out = dst
        while i < backing.count && left > 0 { // Bound: the entries
            let (ptr, len) = backing[i]
            if off >= len { return false }
            let n = min(len - off, left)
            out.copyMemory(from: ptr + off, byteCount: n)
            out += n
            left -= n
            off = 0
            i += 1
        }
        return left == 0
    }
}

// The EDID the device gives: one 128-byte block, version 1.4, with one
// detailed timing of width x height at hz as the preferred mode and the
// name "Garden". The kernel's driver takes the mode from it, and with it
// the period of its vblank timer.
func makeEdid(width: Int, height: Int, hz: Int) -> [UInt8] {
    var e = [UInt8](repeating: 0, count: 128)
    e[0] = 0
    for i in 1...6 { e[i] = 0xFF }
    e[7] = 0
    e[8] = 0x1C // "GDN": G 7, D 4, N 14, five bits each
    e[9] = 0x8E
    e[10] = 1 // product code
    e[12] = 1 // serial
    e[17] = 36 // 2026
    e[18] = 1 // EDID 1.4
    e[19] = 4
    e[20] = 0xA0 // digital, 8 bits per color
    e[23] = 120 // gamma 2.2
    e[24] = 0x06 // sRGB, the first detailed timing is preferred
    let chroma: [UInt8] = [0xEE, 0x91, 0xA3, 0x54, 0x4C, 0x99, 0x26, 0x0F, 0x50, 0x54]
    for (i, b) in chroma.enumerated() { e[25 + i] = b }
    for i in 0..<8 { e[38 + 2 * i] = 0x01; e[39 + 2 * i] = 0x01 } // no standard timings
    // The detailed timing: generous blanking, so the clock stays small.
    let hblank = 160, vblank = 30, hso = 48, hsw = 32, vso = 3, vsw = 6
    let clock = (width + hblank) * (height + vblank) * hz / 10000 // in 10 kHz
    e[54] = UInt8(clock & 0xFF)
    e[55] = UInt8(clock >> 8)
    e[56] = UInt8(width & 0xFF)
    e[57] = UInt8(hblank & 0xFF)
    e[58] = UInt8(((width >> 8) << 4) | (hblank >> 8))
    e[59] = UInt8(height & 0xFF)
    e[60] = UInt8(vblank & 0xFF)
    e[61] = UInt8(((height >> 8) << 4) | (vblank >> 8))
    e[62] = UInt8(hso & 0xFF)
    e[63] = UInt8(hsw & 0xFF)
    e[64] = UInt8(((vso & 0xF) << 4) | (vsw & 0xF))
    e[65] = UInt8(((hso >> 8) << 6) | ((hsw >> 8) << 4) | ((vso >> 4) << 2) | (vsw >> 4))
    e[71] = 0x1E // digital, separate sync, both positive
    // The name.
    e[75] = 0xFC
    let name = Array("Garden\n".utf8)
    for i in 0..<13 { e[77 + i] = i < name.count ? name[i] : 0x20 }
    // The range limits: this rate alone.
    e[93] = 0xFD
    e[95] = UInt8(hz)
    e[96] = UInt8(hz)
    e[97] = 1
    e[98] = 255
    e[99] = UInt8(min(255, clock / 1000 + 1))
    e[100] = 0
    e[101] = 0x0A
    for i in 102..<108 { e[i] = 0x20 }
    e[111] = 0x10 // a dummy descriptor
    e[126] = 0 // no extensions
    var sum = 0
    for i in 0..<127 { sum += Int(e[i]) }
    e[127] = UInt8((256 - sum % 256) % 256)
    return e
}

final class GPUDevice: NSObject, VZCustomVirtioDeviceConfigurationDelegate, VZCustomVirtioDeviceDelegate {
    let width: Int
    let height: Int
    let hz: Int
    let queue = DispatchQueue(label: "garden.vzrun.gpu")
    var device: VZCustomVirtioDevice?
    var resources: [UInt32: Resource] = [:]
    var scanout: UInt32 = 0 // the resource shown, 0 for none
    // The frames for the view: Metal buffers the CPU and the GPU share, one
    // per slot. A flush of the scanout copies into the latest slot, or a
    // free one when the view has taken the latest; the view takes the
    // latest at a tick and blits it into the drawable, and the slot is free
    // again when the blit is done. All of it under the lock.
    let metal: MTLDevice
    let slots: [MTLBuffer]
    let lock = NSLock()
    var slotState: [UInt8] // per slot: 0 free, 1 the latest flush, 2 in flight to the screen
    var latest = -1
    var flushes = 0
    var transfers = 0
    var dropped = 0 // flushes with no slot: every slot in flight
    var errors = 0
    var driverUp = false

    init(width: Int, height: Int, hz: Int) {
        self.width = width
        self.height = height
        self.hz = hz
        guard let m = MTLCreateSystemDefaultDevice() else { fail("no Metal device for the display") }
        metal = m
        var s: [MTLBuffer] = []
        for _ in 0..<VZGPU_FRAME_SLOTS {
            guard let b = m.makeBuffer(length: width * height * 4, options: .storageModeShared) else {
                fail("cannot allocate the display's frames")
            }
            b.contents().initializeMemory(as: UInt8.self, repeating: 0, count: width * height * 4)
            s.append(b)
        }
        slots = s
        slotState = [UInt8](repeating: 0, count: VZGPU_FRAME_SLOTS)
        super.init()
    }

    // The view's side: the latest slot, now in flight, or -1 when nothing
    // new was flushed since the last take.
    func take() -> Int {
        lock.lock()
        let i = latest
        if i >= 0 {
            slotState[i] = 2
            latest = -1
        }
        lock.unlock()
        return i
    }

    func release(_ i: Int) {
        lock.lock()
        slotState[i] = 0
        lock.unlock()
    }

    func configuration() -> VZCustomVirtioDeviceConfiguration {
        let c = VZCustomVirtioDeviceConfiguration()
        c.deviceID = 16 // virtio-gpu
        c.pciClassID = 3 // a display controller
        c.pciSubclassID = 0x80 // of another kind
        c.virtioQueueCount = 2 // control, cursor
        c.optionalFeatures.subset0 = 1 << GPU_F_EDID
        var cfg = Data(count: 20) // struct virtio_gpu_config: events, num_scanouts 1, num_capsets 0, blob alignment
        put32(&cfg, 8, 1)
        c.deviceSpecificConfiguration = VZVirtioDeviceSpecificConfiguration(configurationData: cfg)
        c.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return c
    }

    func customVirtioConfiguration(
        _ deviceConfiguration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice
    ) {
        self.device = device
        device.delegate = self
    }

    func customVirtioDeviceDidAcceptDriverOk(_ device: VZCustomVirtioDevice) {
        driverUp = true
    }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        while let element = queue.nextElement() {
            if queue.queueIndex == 0 {
                control(element)
            } else {
                element.returnToQueue() // the cursor queue: the compositor draws its own cursor
            }
        }
    }

    // One control command: its header peeked, the command read whole, the
    // response written, the element returned.
    func control(_ e: VZVirtioQueueElement) {
        defer { e.returnToQueue() }
        guard e.readBuffersByteCount >= HDR_SIZE, let head = try? e.peekIntoReadBuffers(withExactLength: HDR_SIZE)
        else {
            errors += 1
            return
        }
        let type = u32(head, 0)
        let flags = u32(head, 4)
        let fence = u64(head, 8)
        let ctx = u32(head, 16)
        var respType = RESP_OK_NODATA
        var payload = Data()
        switch type {
        case CMD_GET_DISPLAY_INFO:
            _ = try? e.readBytes(withExactLength: HDR_SIZE)
            respType = RESP_OK_DISPLAY_INFO
            payload = Data(count: 16 * 24)
            put32(&payload, 8, UInt32(width))
            put32(&payload, 12, UInt32(height))
            put32(&payload, 16, 1) // enabled
        case CMD_GET_EDID:
            _ = try? e.readBytes(withExactLength: HDR_SIZE + 8)
            respType = RESP_OK_EDID
            payload = Data(count: 8 + 1024)
            put32(&payload, 0, 128)
            payload.replaceSubrange(8..<136, with: makeEdid(width: width, height: height, hz: hz))
        case CMD_RESOURCE_CREATE_2D:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 16) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let id = u32(cmd, 24), format = u32(cmd, 28), w = Int(u32(cmd, 32)), h = Int(u32(cmd, 36))
            if id == 0 || resources[id] != nil || format < 1 || format > 4 || w == 0 || h == 0 || w > VZGPU_SIDE_MAX || h > VZGPU_SIDE_MAX {
                respType = RESP_ERR_INVALID_PARAMETER
            } else if resources.count == VZGPU_RESOURCES_MAX {
                respType = RESP_ERR_OUT_OF_MEMORY
            } else {
                resources[id] = Resource(id: id, width: w, height: h)
            }
        case CMD_RESOURCE_UNREF:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 8) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let id = u32(cmd, 24)
            if resources.removeValue(forKey: id) == nil { respType = RESP_ERR_INVALID_RESOURCE_ID }
            if scanout == id { scanout = 0 }
        case CMD_RESOURCE_ATTACH_BACKING:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 8) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let id = u32(cmd, 24), n = Int(u32(cmd, 28))
            guard let r = resources[id] else { respType = RESP_ERR_INVALID_RESOURCE_ID; break }
            guard n > 0, n <= VZGPU_BACKING_MAX, let entries = try? e.readBytes(withExactLength: n * 16), let dev = device
            else { respType = RESP_ERR_INVALID_PARAMETER; break }
            var pages: [(UnsafeMutableRawPointer, Int)] = []
            var maps: [VZGuestMemoryMapping] = []
            for i in 0..<n {
                let addr = u64(entries, i * 16), len = Int(u32(entries, i * 16 + 8))
                guard len > 0, let m = dev.guestMemoryMapping(atPhysicalAddress: addr, length: len) else {
                    respType = RESP_ERR_INVALID_PARAMETER
                    break
                }
                maps.append(m)
                pages.append((m.mutableBytes, len))
            }
            if respType == RESP_OK_NODATA {
                r.attach(pages, maps)
            } else {
                r.detach()
            }
        case CMD_RESOURCE_DETACH_BACKING:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 8) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            guard let r = resources[u32(cmd, 24)] else { respType = RESP_ERR_INVALID_RESOURCE_ID; break }
            r.detach()
        case CMD_SET_SCANOUT:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 24) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let scanoutId = u32(cmd, 40), id = u32(cmd, 44)
            if scanoutId != 0 { respType = RESP_ERR_INVALID_SCANOUT_ID; break }
            if id != 0 && resources[id] == nil { respType = RESP_ERR_INVALID_RESOURCE_ID; break }
            scanout = id
        case CMD_TRANSFER_TO_HOST_2D:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 32) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let x = Int(u32(cmd, 24)), y = Int(u32(cmd, 28)), w = Int(u32(cmd, 32)), h = Int(u32(cmd, 36))
            let offset = u64(cmd, 40), id = u32(cmd, 48)
            guard let r = resources[id] else { respType = RESP_ERR_INVALID_RESOURCE_ID; break }
            if w == 0 || h == 0 || x + w > r.width || y + h > r.height || offset > UInt64(r.width * r.height * 4) {
                respType = RESP_ERR_INVALID_PARAMETER
                break
            }
            let stride = r.width * 4
            var ok = true
            var cursor = 0
            for row in 0..<h where ok { // the rect's rows, each from the backing's linear bytes
                let src = Int(offset) + row * stride
                let dst = ((y + row) * r.width + x) * 4
                ok = r.copyFromGuest(from: src, count: w * 4, to: r.pixels + dst, cursor: &cursor)
            }
            if !ok { respType = RESP_ERR_INVALID_PARAMETER }
            transfers += 1
        case CMD_RESOURCE_FLUSH:
            guard let cmd = try? e.readBytes(withExactLength: HDR_SIZE + 24) else { respType = RESP_ERR_INVALID_PARAMETER; break }
            let id = u32(cmd, 40)
            guard let r = resources[id] else { respType = RESP_ERR_INVALID_RESOURCE_ID; break }
            if id == scanout && r.width == width && r.height == height {
                lock.lock()
                var i = latest // a frame the view has not taken yet: the newer one replaces it
                if i < 0 { i = slotState.firstIndex(of: 0) ?? -1 }
                if i < 0 {
                    dropped += 1
                } else {
                    slots[i].contents().copyMemory(from: r.pixels, byteCount: width * height * 4)
                    slotState[i] = 1
                    latest = i
                }
                lock.unlock()
            }
            flushes += 1
        default:
            respType = RESP_ERR_UNSPEC
            errors += 1
        }
        var resp = Data(count: HDR_SIZE)
        put32(&resp, 0, respType)
        put32(&resp, 4, flags & FLAG_FENCE)
        put64(&resp, 8, fence)
        put32(&resp, 16, ctx)
        resp.append(payload)
        if e.writeBuffersAvailableByteCount >= resp.count {
            try? e.write(resp)
        } else {
            errors += 1
        }
    }
}
