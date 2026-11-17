// host/macos/main.swift: boots the Garden kernel and initramfs in a VM made
// by Virtualization.framework, with nested virtualization on so that the
// kernel's KVM can run cells. docs/m1.md section 1.3; the window, its
// input and the GPU's side are docs/vzrun.md.
//
//   vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus>
//         [share=<dir>] [disk=<image>] [incognito=1] [display=<W>x<H>|display=1] [background=1]
//         [fullscreen=1]
//         [agent=<socket>] [peer=<socket>] [gpu=1] [wgpu=null] [pid=<file>] [pause=<seconds>]
//   vzrun
//
// With no arguments, in a Garden.app that holds a disk: Garden by itself,
// the person's disk in ~/.garden booted in a window (standalone.swift;
// docs/vzrun.md 9).
//
// The virtio console is the terminal: the guest's hvc0 reads stdin and writes
// stdout. With share=<dir>, that directory is shared as virtio-fs tag
// "garden". With disk=<image>, that file is a virtio-blk device: the store
// (docs/m2.md 2), written through to the drive on every flush the guest asks
// for. With incognito=1 the device is an APFS clone of that image instead,
// made with clonefile and unlinked once the VM has started and holds it
// open: the run's writes never reach the image, the clone is gone with
// vzrun however it ends, and two runs can share one image (docs/m6.md 7).
// With display=, which needs gpu=1, a window of that size in points
// (1280x800 for display=1) is shown on the Mac, whose picture is what a
// stream of the GPU ring draws on its WebGPU surface (below), black while
// none has it, and the Mac's keyboard and pointer go to the guest over a
// console port (docs/vzrun.md), which window=1 on the kernel's line tells
// sv to read; vzrun is
// then an application with a window instead of a tool on a queue, and the
// run still ends when the guest powers off. The window comes to the front
// with the keyboard; with background=1 it is shown without activating the
// application, so the keyboard stays where it was and the window is behind
// the application that has it, in the Dock to bring forward. The window can
// be made fullscreen, by its green button or the system's shortcut, and
// with fullscreen=1 it is before the VM starts: the surface is then the
// screen's size (docs/vzrun.md 2). A virtio entropy device is
// always attached: sv's ids are random. Nothing else: no network, no
// balloon. With agent=<path>, a second port of the console device carries
// the agent's records (docs/m6.md 2), bridged to a Unix socket at that path
// which the Mac's garden connects to; the run then has no timeout but the
// start's (startSeconds), since the agent ends it with HALT. With
// pid=<file>, the process id is written
// there first thing, for a garden that launched vzrun through LaunchServices
// and is not its parent (docs/vzrun.md 2).
// With peer=<path>, a third port carries another Garden's bytes both ways
// (docs/kvts.md 5), bridged to a Unix socket at that path the same way;
// its bytes from the guest wait for a connection instead of being dropped.
// With gpu=1, a fourth port, the GPU port, for the GPU ring's knocks, a
// sixth, the ring port, which only sv holds, and a virtio device no driver
// in the guest claims (gpuport.swift): sv writes on the ring port where
// the ring is in the guest's memory, vzrun maps it through the device and
// serves it, and gives it back when sv asks, before sv executes itself
// (docs/m7.md 3, 4); with display= as well, the window has a WebGPU surface
// that a stream of the ring may take, a layer Dawn owns
// (SurfaceView below; docs/m7.md 6); with wgpu=null as well, every
// stream's adapter is Dawn's Null backend's, whatever the stream asks
// for (dawn.cc; docs/m7.md 6). Always, a fifth port: the time port (time.swift; docs/time.md), on
// which sv asks for the Mac's time and zone and vzrun answers, and says
// unasked when the Mac woke or its clock or zone changed; time=host on the
// kernel's line tells sv to use it. With pause=<seconds>, three seconds
// after the start the VM is paused for that long and resumed, which stops
// the guest's clocks as the Mac's sleep does: the test of the clock's
// correction.
//
// vzrun does not parse the console. Exit status: 0 when the guest powered
// off; 1 for a usage or setup error; 2 when the VM stopped with an error;
// 3 when the guest was still running after the timeout, or had not
// brought sv up ten seconds after the VM started.
//
// vzrun is the application of Garden.app, the bundle's executable, with
// garden (cli/) beside it. Its file in the bundle is GardenVM, so that a
// list of the Mac's processes says what it is; _build/vzrun links to it. The Makefile compiles host/macos/*.swift with
// swiftc into _build/Garden.app and signs the bundle ad hoc with
// host/macos/Garden.entitlements (com.apple.security.virtualization);
// host/macos/notarize.sh signs a copy for other Macs (docs/vzrun.md 2).
import AppKit
import Foundation
import Virtualization

// Long enough for tests/hello's million synchronous round trips (M0 measured
// 33 s nested); a guest that is still up after this has hung.
let timeoutSeconds = 120.0

// How long a guest has to bring sv up. sv asks for the time once it has
// the store and before any cell runs (sv/main.c, devices_open), and vzrun
// puts time=host on every line, so the first ask on the time port says
// that sv is up. A guest that has not asked after this long is not going
// to: its kernel hung on the way to init, as it does when Virtualization
// refuses the console's first bytes and never gives the buffer back
// (docs/vzrun.md 8), or it has no console to start sv on. It never ends
// by itself, so the run is ended for it, with agent= as well, which has
// no other clock. vzrun knows that sv is not up, not why.
let startSeconds = 10.0

// The clone of the disk image an incognito=1 run is on (below), named until
// the VM holds it open: a failure before that takes it along.
var clonePath: String? = nil

// Whether the guest runs: from the call that starts the VM to its stop,
// or to that call's failure. From the call, not from its completion, which
// the main queue serves later: the guest may be up by then, and sv counts
// its boot attempt on the disk within milliseconds. By itself, a failure
// while the guest does not run has nothing that writes the disk, and gives
// the profile up before its alert (fail); one while it does keeps the
// profile until the process ends.
var guestRuns = false

// The agent port's bridge, once there is one (below). Here, before the
// first thing that can fail: giving a profile up ends its connection.
var agent: PortBridge? = nil

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(("vzrun: " + message + "\n").data(using: .utf8)!)
    if let clone = clonePath { unlink(clone) }
    if standalone != nil { // by itself: to the person, who has no terminal
        if !guestRuns { standaloneRelease() }
        standaloneAlert("Garden stopped", message)
    }
    standaloneExit(status)
}

let usage =
    "usage: vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus> [share=<dir>] [disk=<image>] [incognito=1] [display=<W>x<H>|display=1] [background=1] [fullscreen=1] [agent=<socket>] [peer=<socket>] [gpu=1] [wgpu=null] [pid=<file>] [pause=<seconds>]"
// With no arguments in a Garden.app that holds a disk, the arguments are
// standalone.swift's: Garden by itself (docs/vzrun.md 9).
let standalone = CommandLine.arguments.count == 1 ? standaloneArguments() : nil
let args = standalone ?? CommandLine.arguments
if args.count < 6 || args.count > 18 {
    fail(usage)
}
let kernelURL = URL(fileURLWithPath: args[1])
let initrdURL = URL(fileURLWithPath: args[2])
guard let memoryMiB = UInt64(args[4]), memoryMiB > 0 else { fail("memory: not a positive number of MiB") }
guard let cpus = Int(args[5]), cpus > 0 else { fail("cpus: not a positive number") }
var shareDir: String? = nil
var diskPath: String? = nil
var incognito = false // the disk on a clone of the image that the run throws away
var displaySize: (width: Int, height: Int)? = nil
var background = false // the window without activation: the keyboard stays where it was
var fullscreen = false // the window fullscreen before the VM starts
var inputPipe: Pipe? = nil // the input port's pipe, made with the window (docs/vzrun.md 1)
var eventView: EventView? = nil // the window's events, for the run's numbers
var surfaceView: SurfaceView? = nil // the window's WebGPU surface, with display= and gpu=1 (docs/m7.md 6)
var agentPath: String? = nil // the agent port's socket (docs/m6.md 2)
var peerPath: String? = nil // the peer port's socket (docs/kvts.md 5)
var peer: PortBridge? = nil
var gpuPort: GPUPort? = nil // the GPU port and the ring's device, with gpu=1 (docs/m7.md 3)
var wgpuNull = false // wgpu=null: every stream of the ring on Dawn's Null backend (docs/m7.md 6)
var pauseSeconds: Double? = nil // pause=<seconds>: the VM paused that long, three seconds in
let timePort = TimePort() // the time port (docs/time.md)
for arg in args.dropFirst(6) {
    if arg.hasPrefix("share=") {
        shareDir = String(arg.dropFirst("share=".count))
    } else if arg.hasPrefix("disk=") {
        diskPath = String(arg.dropFirst("disk=".count))
    } else if arg.hasPrefix("agent=") {
        agentPath = String(arg.dropFirst("agent=".count))
    } else if arg.hasPrefix("peer=") {
        peerPath = String(arg.dropFirst("peer=".count))
    } else if arg == "gpu=1" {
        gpuPort = GPUPort()
    } else if arg == "wgpu=null" {
        wgpuNull = true
    } else if arg == "background=1" {
        background = true
    } else if arg == "fullscreen=1" {
        fullscreen = true
    } else if arg == "incognito=1" {
        incognito = true
    } else if arg.hasPrefix("pause=") {
        guard let seconds = Double(arg.dropFirst("pause=".count)), seconds > 0 else {
            fail("pause=: not a positive number of seconds")
        }
        pauseSeconds = seconds
    } else if arg.hasPrefix("pid=") {
        let path = String(arg.dropFirst("pid=".count))
        do {
            try "\(getpid())\n".write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            fail("pid=: cannot write \(path): \(error.localizedDescription)")
        }
    } else if arg.hasPrefix("display=") {
        let spec = String(arg.dropFirst("display=".count))
        if spec == "1" {
            displaySize = (1280, 800)
        } else {
            let parts = spec.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
                fail("display=: not <W>x<H>")
            }
            displaySize = (w, h)
        }
    } else {
        fail(usage)
    }
}
// The window shows what a stream of the GPU ring draws on its surface,
// and nothing else.
if displaySize != nil && gpuPort == nil { fail("display= needs gpu=1: a window shows what is drawn on its WebGPU surface") }
if background && displaySize == nil { fail("background=1 needs display=") }
if wgpuNull && gpuPort == nil { fail("wgpu=null needs gpu=1") }
// The window's surface is a Metal layer, which a device of the Null
// backend was never tried with: wgpu=null is for a run without a window.
if wgpuNull && displaySize != nil { fail("wgpu=null runs without a window: not with display=") }
if fullscreen && displaySize == nil { fail("fullscreen=1 needs display=") }
if fullscreen && background { fail("fullscreen=1 takes the screen and the keyboard, which background=1 leaves alone") }
if incognito && diskPath == nil { fail("incognito=1 needs disk=") }

for url in [kernelURL, initrdURL] where !FileManager.default.isReadableFile(atPath: url.path) {
    fail("cannot read \(url.path)")
}
if !VZGenericPlatformConfiguration.isNestedVirtualizationSupported {
    fail("nested virtualization is not supported on this machine (needs an M3 or later)")
}

// Two words of sv's that are vzrun's to say, which the kernel passes to
// sv's environment as it does every name=value word before "--". The
// guest has no clock that knows the time: time=host has sv take the time
// from the time port (docs/time.md). And with a window, window=1: its
// keyboard and pointer are on the input port (docs/vzrun.md 1).
let ourWords = "time=host" + (displaySize != nil ? " window=1" : "")
let commandLine: String
if let dashes = args[3].range(of: " -- ") {
    commandLine = args[3].replacingCharacters(in: dashes, with: " \(ourWords) -- ")
} else {
    commandLine = args[3] + " " + ourWords
}
let bootLoader = VZLinuxBootLoader(kernelURL: kernelURL)
bootLoader.initialRamdiskURL = initrdURL
bootLoader.commandLine = commandLine

// The application sends its window the release of a key while Command
// is held, which NSApplication does not: its sendEvent drops such an
// event. Without it the key of a Command chord, released before Command
// as a hand does, stays down for the guest (EventView). To the event's
// window, as a press goes.
final class Application: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyUp && event.modifierFlags.contains(.command) {
            event.window?.sendEvent(event)
        } else {
            super.sendEvent(event)
        }
    }
}

// The application first: the window's screen says the rate of its ticks,
// and the run loop is the application's.
// The first call of shared makes the one application, of this class.
let app = Application.shared
// In the Dock only with a window. With background=1 the application may
// not be activated while it launches: macOS activates a program that the
// application in front started, as run.sh from a terminal there does,
// whatever the program asks for, and a window that was to stay behind
// then has the keyboard. An accessory is activated all the same; one
// that is prohibited is not, and it becomes a regular application once
// the launch is over (below).
app.setActivationPolicy(displaySize == nil ? .accessory : background ? .prohibited : .regular)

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
if let image = diskPath {
    var path = image
    if incognito {
        // A copy-on-write clone of the image, APFS's: the run's writes go to
        // blocks of its own and the image keeps every one of its. The clone
        // has a name only until the VM has started and holds it open (the
        // start checks the path, so not before); then it lives as long as
        // vzrun does and nothing can be left behind, however vzrun ends.
        path = image + ".\(getpid())"
        if clonefile(image, path, 0) != 0 {
            fail("incognito=1: cannot clone \(image): \(String(cString: strerror(errno)))")
        }
        clonePath = path
    }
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
if let g = gpuPort {
    config.customVirtioDevices = [g.configuration()]
}
do {
    // One console device for our ports. Port 0, with the window: the
    // Mac's keyboard and pointer as evdev-shaped records from the view,
    // which sv reads as /dev/vport<n>p0 (docs/vzrun.md 1). Port 1, with
    // agent=: the agent's records both ways, /dev/vport<n>p1 (docs/m6.md 2).
    // Port 2, with peer=: another Garden's bytes both ways, /dev/vport<n>p2
    // (docs/kvts.md 5). Ports 3 and 5, with gpu=1: the GPU port and the
    // ring port (docs/m7.md 3). Port 4, always: the time port,
    // /dev/vport<n>p4 (docs/time.md).
    let consoleDevice = VZVirtioConsoleDeviceConfiguration()
    if displaySize != nil {
        let pipe = Pipe()
        inputPipe = pipe
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-input"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: pipe.fileHandleForReading, fileHandleForWriting: nil)
        consoleDevice.ports[0] = port
    }
    if let path = agentPath {
        let bridge = PortBridge(label: "agent", path: path, holds: false, records: true)
        agent = bridge
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-agent"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: bridge.toGuest.fileHandleForReading,
            fileHandleForWriting: bridge.fromGuest.fileHandleForWriting)
        consoleDevice.ports[1] = port
    }
    if let path = peerPath {
        let bridge = PortBridge(label: "peer", path: path, holds: true, records: false)
        peer = bridge
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-peer"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: bridge.toGuest.fileHandleForReading,
            fileHandleForWriting: bridge.fromGuest.fileHandleForWriting)
        consoleDevice.ports[2] = port
    }
    if let g = gpuPort {
        consoleDevice.ports[3] = g.port() // /dev/vport<n>p3 (docs/m7.md 3)
        consoleDevice.ports[5] = g.ringPort() // /dev/vport<n>p5, sv's alone
    }
    consoleDevice.ports[4] = timePort.port()
    config.consoleDevices = [consoleDevice]
}
do {
    try config.validate()
} catch {
    fail("configuration rejected: \(error.localizedDescription)")
}

// The input port's records: evdev's shape without its time, 8 bytes each
// (docs/vzrun.md 1); a report is some of them and an EV_SYN.
let EV_SYN: UInt16 = 0, EV_KEY: UInt16 = 1, EV_REL: UInt16 = 2, EV_ABS: UInt16 = 3
let BTN_LEFT: UInt16 = 0x110, BTN_RIGHT: UInt16 = 0x111, BTN_MIDDLE: UInt16 = 0x112
let REL_HWHEEL: UInt16 = 6, REL_WHEEL: UInt16 = 8
let ABS_X: UInt16 = 0, ABS_Y: UInt16 = 1
let axisMax = 32767.0

// The Mac's virtual key codes of a US keyboard to the kernel's KEY_* numbers.
let keyCodes: [UInt16: UInt16] = [
    0: 30, 1: 31, 2: 32, 3: 33, 4: 35, 5: 34, 6: 44, 7: 45, 8: 46, 9: 47, 11: 48, 12: 16, 13: 17,
    14: 18, 15: 19, 16: 21, 17: 20, 18: 2, 19: 3, 20: 4, 21: 5, 22: 7, 23: 6, 24: 13, 25: 10,
    26: 8, 27: 12, 28: 9, 29: 11, 30: 27, 31: 24, 32: 22, 33: 26, 34: 23, 35: 25, 36: 28, 37: 38,
    38: 36, 39: 40, 40: 37, 41: 39, 42: 43, 43: 51, 44: 53, 45: 49, 46: 50, 47: 52, 48: 15, 49: 57,
    50: 41, 51: 14, 53: 1, 54: 126, 55: 125, 56: 42, 57: 58, 58: 56, 59: 29, 60: 54, 61: 100,
    62: 97, 96: 63, 97: 64, 98: 65, 99: 61, 100: 66, 101: 67, 103: 87, 109: 68, 111: 88, 115: 102,
    116: 104, 117: 111, 118: 62, 119: 107, 120: 60, 121: 109, 122: 59, 123: 105, 124: 106,
    125: 108, 126: 103,
]

// A port's bridge (docs/m6.md 2, docs/kvts.md 5): a Unix socket the Mac's
// garden connects to, one connection at a time, and a pipe each way to the
// port. A thread accepts and copies the connection's bytes to the guest;
// another copies the guest's bytes to the connection. With no connection
// the agent port's bytes from the guest are dropped and counted, so that
// the guest never blocks on a missing agent; the peer port's (holds) wait
// in the thread's hands, then in the pipe and behind it in the guest's
// own buffer, until a link comes, since what a cell sends its peer must
// reach it; only bytes written to a connection as it closes are lost.
final class PortBridge {
    let toGuest = Pipe()
    let fromGuest = Pipe()
    let condition = NSCondition() // guards connection, and says when one came
    var connection: Int32 = -1
    var dropped = 0

    let label: String
    let records: Bool // the agent's records go to the guest whole (forward); the peer's bytes as they come
    let writing = NSLock() // a record to the guest is one holder's, a connection's or vzrun's own (send)
    var closing = false // the connection is being ended (halt, end): the guest's bytes go to nobody now
    var halting = false // vzrun's own HALT waits to be written (halt)
    var over = false // the run ended and nobody asked the guest for it (end): nothing reads the pipe
    var haltPassed = false // a connection's HALT went to the guest: the run's end is asked for
    var haltWasAsked: Bool {
        condition.lock()
        defer { condition.unlock() }
        return haltPassed
    }

    init(label: String, path: String, holds: Bool, records: Bool) {
        self.label = label
        self.records = records
        signal(SIGPIPE, SIG_IGN) // a connection gone is a write error, not the end of vzrun
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        if listener < 0 { fail("\(label)=: cannot make a socket") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        if bytes.count >= MemoryLayout.size(ofValue: addr.sun_path) { fail("\(label)=: the path is too long for a socket") }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        unlink(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound < 0 || listen(listener, 1) < 0 { fail("\(label)=: cannot listen on \(path)") }
        let toGuestFd = toGuest.fileHandleForWriting.fileDescriptor
        let fromGuestFd = fromGuest.fileHandleForReading.fileDescriptor
        Thread { [self] in
            while true { // Bound: the run; each turn is one connection
                let c = accept(listener, nil, nil)
                if c < 0 { continue }
                condition.lock()
                connection = c
                condition.broadcast()
                condition.unlock()
                if records { forward(c, to: toGuestFd) } else { copy(c, to: toGuestFd) }
                condition.lock()
                connection = -1
                condition.unlock()
                close(c)
            }
        }.start()
        Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true { // the guest's bytes to the connection, or dropped
                let n = read(fromGuestFd, &buf, buf.count)
                if n <= 0 { fail("the \(label) port's pipe is closed") }
                condition.lock()
                while holds && connection < 0 { condition.wait() } // the peer's bytes wait for a link
                if closing { // the answer to vzrun's own HALT, which nobody outside asked for
                    condition.unlock()
                    continue
                }
                let c = connection
                condition.unlock()
                if c < 0 || !PortBridge.writeAll(c, buf, n) {
                    condition.lock()
                    dropped += n
                    condition.unlock()
                }
            }
        }.start()
    }

    // The connection's bytes to the guest as they come, until it closes:
    // the peer port's, whose framing is the cells' own (docs/kvts.md 5).
    func copy(_ c: Int32, to guest: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true { // Bound: the connection's bytes
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            if !PortBridge.writeAll(guest, buf, n) { fail("the \(label) port's pipe is closed") }
        }
    }

    // The agent port's bytes to the guest, a whole record at a time (a
    // header of type and size, then size bytes, cell/agent.h), so that a
    // connection that ends inside a record leaves nothing of it in the
    // stream and the gateway never waits for a tail that will not come. A
    // record past the gateway's limit is not held: it passes through as it
    // comes, padded with zeros to its size if the connection ends inside it,
    // since the gateway skips its payload either way.
    // A record of vzrun's own goes between two of a connection's (send):
    // the lock is held for a whole record's write, and for an oversize
    // one's from its header to its last byte.
    func forward(_ c: Int32, to guest: Int32) {
        let recordMax = 0x100000 // AGENT_RECORD_MAX
        var buf = [UInt8](repeating: 0, count: 65536)
        var record: [UInt8] = [] // the record being gathered, header first
        var need = 8 // bytes until it is whole
        var passing = 0 // bytes of an oversize payload still to pass through
        while true { // Bound: the connection's bytes
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            var at = 0
            while at < n { // Bound: every turn takes a byte
                if passing > 0 {
                    let take = min(passing, n - at)
                    if !PortBridge.writeAll(guest, Array(buf[at..<at + take]), take) { fail("the \(label) port's pipe is closed") }
                    passing -= take
                    at += take
                    if passing == 0 { writing.unlock() }
                    continue
                }
                let take = min(need, n - at)
                record.append(contentsOf: buf[at..<at + take])
                need -= take
                at += take
                if need != 0 { continue }
                if record.count == 8 {
                    let size = Int(record[4]) | Int(record[5]) << 8 | Int(record[6]) << 16 | Int(record[7]) << 24
                    if size > recordMax {
                        passing = size
                    } else if size > 0 {
                        need = size
                        continue
                    }
                }
                if record == [8, 0, 0, 0, 0, 0, 0, 0] {
                    condition.lock()
                    haltPassed = true // AGENT_HALT with no payload (cell/agent.h): one with a size the gateway refuses
                    condition.unlock()
                }
                writing.lock()
                if !PortBridge.writeAll(guest, record, record.count) { fail("the \(label) port's pipe is closed") }
                if passing == 0 { writing.unlock() } // an oversize record's header: held until its payload's end
                record = []
                need = 8
            }
        }
        if passing > 0 {
            // The rest of an oversize record, as zeros, a piece at a time:
            // its size is a u32 of the client's, up to 4 GiB, and the port
            // takes some 40 MiB a second. While vzrun's own HALT waits
            // behind it (halt) that is time the ten seconds do not have
            // past a few MiB: the guest cannot be asked, and the run is
            // ended at once as a cut of the power ends it, with its reason.
            // Looked at before every piece: a Quit may come while a pad
            // that began before it is under way.
            let zeros = [UInt8](repeating: 0, count: 65536)
            while passing > 0 { // Bound: the record's size
                condition.lock()
                let ending = halting
                let done = over
                condition.unlock()
                if done { break } // the guest is gone: the zeros would be for nobody
                if ending && passing > PortBridge.padMax {
                    FileHandle.standardError.write(
                        "vzrun: \(label): a client left a record \(passing) bytes short as the run was ending: the guest cannot be asked to halt, and the run is ended as it is\n"
                            .data(using: .utf8)!)
                    standaloneExit(3)
                }
                let take = min(passing, zeros.count)
                if !PortBridge.writeAll(guest, zeros, take) { fail("the \(label) port's pipe is closed") }
                passing -= take
            }
            writing.unlock()
        }
        // a record the connection did not finish is dropped with it
    }
    static let padMax = 16 << 20 // what vzrun's HALT waits for behind an unfinished record: under half a second

    // A record of vzrun's own to the guest, whole, between a connection's.
    // It may wait for a connection's record that the guest is slow to take:
    // not for the main thread.
    func send(_ record: [UInt8]) {
        writing.lock()
        defer { writing.unlock() }
        if !PortBridge.writeAll(toGuest.fileHandleForWriting.fileDescriptor, record, record.count) {
            fail("the \(label) port's pipe is closed")
        }
    }

    // vzrun's own HALT (shutDown; cell/agent.h: a header of type 8 and size
    // 0). The run is ending, so the connection is ended first: a record it
    // left unfinished, an oversize one that holds the lock for its payload,
    // ends with it (forward pads up to padMax of it, and ends the run
    // itself past that), and a client that stalled cannot keep the run
    // from ending. From then on the guest's bytes go to nobody:
    // its DONE answers a record no client sent, and a client that took it
    // for its own request's would report work that was never done.
    // The shutdown is under the lock the accept thread clears connection
    // under before it closes the descriptor: the number is this
    // connection's while it is read here.
    func halt() {
        condition.lock()
        closing = true
        halting = true
        if connection >= 0 { shutdown(connection, SHUT_RDWR) }
        condition.unlock()
        send([8, 0, 0, 0, 0, 0, 0, 0])
    }

    // The run is over and nobody asked the guest for it (standaloneRelease):
    // a client that is connected hears the end now, and the guest's bytes,
    // if any are left, go to nobody.
    func end() {
        condition.lock()
        closing = true
        over = true
        if connection >= 0 { shutdown(connection, SHUT_RDWR) }
        condition.unlock()
    }

    static func writeAll(_ fd: Int32, _ buf: [UInt8], _ count: Int) -> Bool {
        var done = 0
        while done < count {
            let n = buf.withUnsafeBytes { write(fd, $0.baseAddress! + done, count - done) }
            if n <= 0 { return false }
            done += n
        }
        return true
    }
}

// The surface: a Metal layer that Dawn owns (dawn.cc), under the event
// view, hidden until a stream of the GPU ring takes the surface and again
// when that stream ends, when the window is its own black. vzrun draws
// nothing on it:
// the stream's wire server configures it and presents on it, on the
// ring's thread.
//
// The drawables are asked of the layer here, on a thread that does
// nothing else, since the layer makes the asker wait when none is free:
// when Dawn says one is wanted (dawn.cc's gWanted), the thread asks, hands
// what it gets to Dawn, and the frame the stream draws next is drawn on
// it. No display link of the layer's own: a CAMetalDisplayLink shows a
// frame when it has scheduled it, five refreshes after it handed the
// drawable over on the MacBook's display, whatever its latency is set to,
// and forbids the layer two drawables (docs/measurements/m7-b1-latency.md).
//
// The window's display link is the clock: at each of its calls the
// screen's refreshes are counted, by its own times and period and not by
// its calls, of which it skips some. Every refresh is told to the ring
// (gpuring.c), and with it the tick of the stream that has the surface,
// which is said when a drawable is there for the frame it will draw: a
// client told of a tick draws within a millisecond. When the drawable is
// not there at a refresh, that stream's tick waits for its hand-over, two
// refreshes at most: a layer that hands out nothing, as one that is not
// displayed, must not leave it waiting. Whether the drawable is there is
// said with the tick, and by the ring's thread when it tells the stream
// (gpuring.c, serve_tick): what is looked at here decides only when the
// tick is said. The other streams' ticks are the refreshes, whatever that
// stream does. A window's display link is documented not to call while
// the window is on no display, and does not while it is minimized: a
// stream that waits for a tick waits with it, and the one that has the
// surface is told that the display sleeps (shownChanged).
final class SurfaceView: NSView {
    let metal: CAMetalLayer
    var link: CADisplayLink? = nil
    var last = 0.0 // the time of the refresh the window's link last called for
    var count: UInt64 = 0 // the screen's refreshes so far
    var said: UInt64 = 0 // the last tick said for the stream that has the surface
    var owed = 0 // refreshes counted since that stream's tick was held back for its drawable
    let wanted = DispatchSemaphore(value: 0) // a drawable is wanted (dawn.cc)
    var size: (UInt32, UInt32) // the surface's size: the view's, in the screen's pixels
    var scale: UInt32 // the pixels to a point of the screen the window is on
    var sizeChanges = 0 // counted, to know the last of a run of them
    var asleep = true // the display sleeps: nothing of the window is shown (shownChanged)
    // How long the size has to stay as it is before the stream that has
    // the surface is told. A configure loses the two or so frames that
    // were on their way to the screen, and the client waits a tick after
    // it: told at each size of a window that is being dragged, a client
    // shows little that is new, or nothing, for as long as the drag lasts
    // (docs/measurements/m7-b1-surface-size.md). A size that changes
    // more slowly than this is said each time, ten times a second at most.
    static let settle = 0.1
    // The way to the glass of the frames of the stream that has the
    // surface, said when it ends: how many Core Animation gave a time on
    // the glass and how long after Dawn presented them, and how many it
    // gave none (glass). Written by Dawn's present, on the ring's thread,
    // and by the drawables' presented handlers, on any.
    let glassLock = NSLock()
    var presentedAt: [UnsafeMutableRawPointer: Double] = [:]
    var timed = 0, untimed = 0
    var toGlass = 0.0, toGlassLeast = Double.infinity, toGlassMost = 0.0

    init(frame: NSRect, layer: CAMetalLayer) {
        metal = layer
        // The main screen's scale until the view is in its window, which is
        // made on that screen.
        let factor = NSScreen.main?.backingScaleFactor ?? 1
        (size, scale) = SurfaceView.pixels(of: frame.size, at: factor)
        metal.contentsScale = factor
        super.init(frame: frame)
        wantsLayer = true // layer-backed, with the Metal layer from makeBackingLayer
        layerContentsRedrawPolicy = .never
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { metal }

    // A size in points as pixels of a screen, and that screen's pixels to
    // a point as the whole number a stream is told (cell/gpu.h, struct
    // gpu_surface): macOS has 1 and 2. Bounded, so that no size AppKit
    // may say is one the conversion traps on.
    static func pixels(of points: NSSize, at factor: CGFloat) -> ((UInt32, UInt32), UInt32) {
        let width = min(max(1, (points.width * factor).rounded()), 65535)
        let height = min(max(1, (points.height * factor).rounded()), 65535)
        return ((UInt32(width), UInt32(height)), UInt32(min(max(1, factor.rounded()), 16)))
    }

    // The surface is the view's size, in the pixels of the screen the
    // window is on: a drawable of that size is shown as it is, and one of
    // any other size the layer scales to the view. When the window is
    // resized, made fullscreen or moved to a screen of another scale and
    // the new size has stayed for `settle`, it is stored with the scale,
    // for the stream that takes the surface from then on, and the ring
    // is told, and through it the stream that has the surface, which
    // configures it anew (cell/gpu.h, GPU_SURFACE). Not stored sooner: a
    // frame that says the display's sleep says the size too, and would
    // say one on its way. Until that stream's first frame of the new
    // size, the layer scales the frames it is given to the view.
    //
    // The layer's contents scale is the screen's as well, at once: AppKit
    // leaves it at 1 for a layer the view makes itself. A drawable of
    // the surface's size is then what Core Animation takes it for, the
    // screen's pixels; at 1 it is a picture of twice the view's size on
    // a screen of two pixels a point, scaled to half and drawn at two
    // pixels a point, which comes to the same pixels on the glass, and
    // in six rounds on a Studio Display no run of it kept every tick
    // (docs/measurements/m7-b1-tick-drawable.md).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        measured()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        measured()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        measured()
    }
    func measured() {
        let factor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        metal.contentsScale = factor
        let now = SurfaceView.pixels(of: frame.size, at: factor)
        if now.0 == size && now.1 == scale {
            return
        }
        (size, scale) = now
        sizeChanges += 1
        let change = sizeChanges
        DispatchQueue.main.asyncAfter(deadline: .now() + SurfaceView.settle) { [self] in
            if change == sizeChanges { // no size came after this one
                garden_gpu_surface_size(size.0, size.1, scale)
                gpuring_surface_news()
            }
        }
    }

    // The window's link and not the view's, which would stop while the
    // view is hidden: a stream may ask for ticks before it draws. And the
    // thread that asks the layer for drawables.
    func startTicks(of window: NSWindow, hz: Int) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(shownChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification,
            object: window)
        garden_gpu_surface_asleep(1) // until the window is shown, which the notification says
        let l = window.displayLink(target: self, selector: #selector(tick(_:)))
        let rate = Float(hz)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        l.add(to: .main, forMode: .common)
        link = l
        let t = Thread { [self] in
            while true { // Bound: vzrun's life
                wanted.wait()
                // Asked only while one is still wanted: a signal may be an
                // old one. The layer answers at once, or when a drawable
                // comes free, or after about a second with one or none.
                // With none, as from a layer Dawn has not configured, it
                // is asked again when Dawn next says so, at a configure, a
                // frame's texture, a present or a tick told with no
                // drawable, and no sooner: nothing here spins. A pool for
                // each ask: this thread never returns to one, and a
                // drawable that is still referenced from here when Dawn
                // releases it without a present is one the layer never
                // gets back, of its two.
                var got = true
                while got && garden_gpu_drawable_state() == 1 {
                    got = autoreleasepool {
                        guard let d = metal.nextDrawable() else { return false }
                        d.addPresentedHandler { [self] p in glass(p) }
                        garden_gpu_drawable(Unmanaged<AnyObject>.passRetained(d).toOpaque())
                        return true
                    }
                    if got {
                        DispatchQueue.main.async { [self] in handedOver() }
                    }
                }
            }
        }
        t.name = "garden.vzrun.drawables"
        t.qualityOfService = .userInteractive
        t.start()
    }
    // A stream took the surface, or the surface is free again: the view
    // shows or hides, and what the stream's frames took to the glass is
    // said.
    func taken(_ by: Bool) {
        isHidden = !by
        for case let v as EventView in superview?.subviews ?? [] {
            v.pointerHidden = by // the stream draws its own pointer
        }
        glassLock.lock()
        if !by && timed + untimed != 0 {
            // Said when a drawable of the stream's has reported, with a
            // time or without: the times only when one had a time.
            let times = timed == 0 ? "" : String(
                format: ", %.1f ms after Dawn presented them (%.1f to %.1f)",
                toGlass / Double(timed) * 1000, toGlassLeast * 1000, toGlassMost * 1000)
            FileHandle.standardError.write(
                "vzrun: surface: \(timed) frames on the glass at a time\(times); \(untimed) with no time\n"
                    .data(using: .utf8)!)
        }
        presentedAt.removeAll()
        timed = 0; untimed = 0
        toGlass = 0; toGlassLeast = .infinity; toGlassMost = 0
        glassLock.unlock()
    }
    func say() {
        owed = 0
        said = count
        gpuring_tick(count, said)
    }
    // The display sleeps while nothing of the window is shown, which is
    // what the window's occlusion state says: it is minimized, ordered
    // out or wholly covered, and by macOS's word for that state also on
    // another desktop or under a screen that is off or locked. macOS
    // draws nothing of such a window, and its display link calls rarely
    // or not at all. The stream that has the surface is told, and when
    // the window is shown again (cell/gpu.h, struct gpu_surface): it has
    // no tick to wait for meanwhile, and would wait for one with nothing
    // said. A tick that waited for its drawable is not said after it.
    @objc func shownChanged(_ notification: Notification) {
        let now = !(window?.occlusionState.contains(.visible) ?? false)
        if now == asleep {
            return
        }
        asleep = now
        if now {
            owed = 0
        }
        garden_gpu_surface_asleep(now ? 1 : 0)
        gpuring_surface_news()
    }
    // The window's link: a refresh, counted as the time since its last
    // call in its own periods, which are those of the screen the window is
    // on; one for the first call, and never less than one.
    @objc func tick(_ link: CADisplayLink) {
        let periods = last == 0 || link.duration <= 0 ? 1 : ((link.targetTimestamp - last) / link.duration).rounded()
        last = link.targetTimestamp
        count += UInt64(max(1, min(periods, 1_000_000)))
        if asleep {
            gpuring_tick(count, said) // the screen's, for the other streams: none for the surface's
        } else if garden_gpu_drawable_state() == 1 && owed < 2 {
            owed += 1 // the surface's tick waits for the drawable (handedOver)
            gpuring_tick(count, said)
        } else {
            say()
        }
    }
    // A drawable was handed to Dawn: the tick that waited for it, unless
    // the display went to sleep meanwhile.
    func handedOver() {
        if owed != 0 && !asleep {
            say()
        }
    }
    // Dawn presented the drawable (dawn.cc, on the ring's thread).
    func presented(_ drawable: UnsafeMutableRawPointer) {
        glassLock.lock()
        presentedAt[drawable] = CACurrentMediaTime()
        glassLock.unlock()
    }
    // A drawable's end, with the time Core Animation says it reached the
    // glass, or 0, which says nothing of whether it was shown: Core
    // Animation gives no time with no glass, to a frame presented while
    // the display sleeps or dropped at a configure, and on the MacBook's
    // display under macOS 27 to the first frame after a pause of 1.5 s
    // or more and the next a refresh after it, which captures of the
    // window saw on the screen, and to one frame near the start of a run
    // of frames after a pause of a third of a second
    // (docs/measurements/m7-glass-count.md).
    func glass(_ d: any MTLDrawable) {
        let key = Unmanaged<AnyObject>.passUnretained(d as AnyObject).toOpaque()
        glassLock.lock()
        if let at = presentedAt.removeValue(forKey: key) {
            if d.presentedTime == 0 {
                untimed += 1
            } else {
                timed += 1
                toGlass += d.presentedTime - at
                toGlassLeast = min(toGlassLeast, d.presentedTime - at)
                toGlassMost = max(toGlassMost, d.presentedTime - at)
            }
        }
        glassLock.unlock()
    }
}

// For dawn.cc, on the ring's thread: Dawn has presented the drawable.
@_cdecl("garden_drawable_presented")
func gardenDrawablePresented(_ drawable: UnsafeMutableRawPointer) {
    surfaceView?.presented(drawable)
}

// For dawn.cc, on the ring's thread: is the drawable one of the layer as
// it is configured now? A stream may configure the surface anew at any
// time, and a drawable asked for before that has the old size, format or
// use, which Dawn would not know.
@_cdecl("garden_drawable_fits")
func gardenDrawableFits(_ layer: UnsafeMutableRawPointer, _ drawable: UnsafeMutableRawPointer) -> Int32 {
    let l = Unmanaged<CAMetalLayer>.fromOpaque(layer).takeUnretainedValue()
    guard let d = Unmanaged<AnyObject>.fromOpaque(drawable).takeUnretainedValue() as? CAMetalDrawable else {
        return 0
    }
    let t = d.texture
    let fits = t.width == Int(l.drawableSize.width) && t.height == Int(l.drawableSize.height)
        && t.pixelFormat == l.pixelFormat && t.isFramebufferOnly == l.framebufferOnly
    return fits ? 1 : 0
}

final class EventView: NSView {
    let writer: Int32
    var report = [UInt8]()
    var flags = NSEvent.ModifierFlags()
    // What the guest has down: the codes of the keys whose press it was
    // sent and whose release it was not yet, and for each modifier that
    // is down the code of the key that was said for it, the left one or
    // the right. Caps Lock is in neither: it is a state, not a held key.
    var held = Set<UInt16>()
    var modifierKey = [UInt: UInt16]()
    var wheelRest = 0.0 // of a line, from a trackpad's fractions
    var hwheelRest = 0.0
    var unmapped = 0

    init(frame: NSRect, writer: Int32) {
        self.writer = writer
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    // While a stream has the window's surface (SurfaceView.taken), the
    // Mac's pointer is hidden over the view: the cell that draws there
    // draws its own, in the frame of what it drags, and the Mac's
    // beside it would be some frames ahead of both. It is hidden for the
    // application (NSCursor.hide), which one unhide undoes, and the Mac
    // itself while another application is in front: whenever the pointer
    // is reported from inside the view it is hidden, and when a stream
    // takes the surface or the window gets the keyboard back with the
    // pointer standing inside the view and over this window, which
    // reports nothing until it moves (hideIfInside); it is shown again when it
    // leaves the view, when a button comes up outside it, when the
    // window loses the keyboard and when the stream gives the surface
    // up. Only while the window has the keyboard: a drag goes on
    // reporting after the window lost it, and a right click reaches a
    // window of an application that is not in front, and a hide made
    // then would have nothing to undo it, since every way back above
    // comes to the key window alone.
    var pointerHidden = false {
        didSet {
            if pointerHidden {
                hideIfInside()
            } else {
                hide(false)
            }
        }
    }
    // Inside the view, and over this window and not another that covers
    // it there, as the Dock may: a pointer hidden over another window
    // would be nobody's, since the cell is told nothing of where it is.
    func hideIfInside() {
        guard pointerHidden, let w = window else { return }
        let inside = bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
        let over = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == w.windowNumber
        if inside && over {
            hide(true)
        }
    }
    var hiddenNow = false
    var hides = 0 // said at the run's end, with the pointer's reports
    func hide(_ wanted: Bool) {
        let want = wanted && window?.isKeyWindow == true
        if want == hiddenNow { return }
        hiddenNow = want
        if want {
            hides += 1
            NSCursor.hide()
        } else {
            NSCursor.unhide()
        }
    }
    override func mouseEntered(with event: NSEvent) { hide(pointerHidden) }
    override func mouseExited(with event: NSEvent) { hide(false) }

    func record(_ type: UInt16, _ code: UInt16, _ value: Int32) {
        withUnsafeBytes(of: type.littleEndian) { report.append(contentsOf: $0) }
        withUnsafeBytes(of: code.littleEndian) { report.append(contentsOf: $0) }
        withUnsafeBytes(of: value.littleEndian) { report.append(contentsOf: $0) }
    }
    // The report, with its EV_SYN, to the port in one write.
    func syn() {
        record(EV_SYN, 0, 0)
        report.withUnsafeBytes { buf in
            var done = 0
            while done < buf.count {
                let n = write(writer, buf.baseAddress! + done, buf.count - done)
                if n <= 0 { fail("the input port's pipe is closed") }
                done += n
            }
        }
        report.removeAll(keepingCapacity: true)
    }
    // The pointer's reports, how many came in their busiest second, and
    // the same of those with a button held, said at the run's end: a
    // guest that draws the pointer itself shows it no more often.
    var pointerReports = 0, pointerMost = 0
    var pointerSecond = 0.0, pointerInSecond = 0
    var dragReports = 0, dragMost = 0, dragInSecond = 0
    func pointer(_ event: NSEvent) {
        let now = CACurrentMediaTime().rounded(.down)
        if now != pointerSecond {
            pointerSecond = now
            pointerInSecond = 0
            dragInSecond = 0
        }
        pointerReports += 1
        pointerInSecond += 1
        pointerMost = max(pointerMost, pointerInSecond)
        if event.type == .leftMouseDragged || event.type == .rightMouseDragged || event.type == .otherMouseDragged {
            dragReports += 1
            dragInSecond += 1
            dragMost = max(dragMost, dragInSecond)
        }
        let p = convert(event.locationInWindow, from: nil)
        // Inside the view, or dragged out of it with a button held: the
        // cell's pointer stands for the Mac's. A button that comes up
        // outside ends that.
        let up = event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp
        hide(pointerHidden && !(up && !bounds.contains(p)))
        let x = min(max(p.x / bounds.width, 0), 1)
        let y = min(max(1 - p.y / bounds.height, 0), 1) // AppKit's y is up, the axis's down
        record(EV_ABS, ABS_X, Int32((x * axisMax).rounded()))
        record(EV_ABS, ABS_Y, Int32((y * axisMax).rounded()))
        syn()
    }
    func button(_ code: UInt16, _ down: Bool) {
        record(EV_KEY, code, down ? 1 : 0)
        syn()
    }
    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func otherMouseDragged(with event: NSEvent) { pointer(event) }
    override func mouseDown(with event: NSEvent) { pointer(event); button(BTN_LEFT, true) }
    override func mouseUp(with event: NSEvent) { pointer(event); button(BTN_LEFT, false) }
    override func rightMouseDown(with event: NSEvent) { pointer(event); button(BTN_RIGHT, true) }
    override func rightMouseUp(with event: NSEvent) { pointer(event); button(BTN_RIGHT, false) }
    override func otherMouseDown(with event: NSEvent) { pointer(event); button(BTN_MIDDLE, true) }
    override func otherMouseUp(with event: NSEvent) { pointer(event); button(BTN_MIDDLE, false) }
    // A line per step, in the kernel's sense: positive away from the hand, scrolling up.
    override func scrollWheel(with event: NSEvent) {
        wheelRest += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
        hwheelRest += event.hasPreciseScrollingDeltas ? event.scrollingDeltaX / 10 : event.scrollingDeltaX
        let steps = wheelRest.rounded(.towardZero)
        let hsteps = hwheelRest.rounded(.towardZero)
        wheelRest -= steps
        hwheelRest -= hsteps
        if steps == 0 && hsteps == 0 { return }
        if steps != 0 { record(EV_REL, REL_WHEEL, Int32(steps)) }
        if hsteps != 0 { record(EV_REL, REL_HWHEEL, Int32(hsteps)) }
        syn()
    }
    func key(_ event: NSEvent, _ down: Bool) {
        if down && event.isARepeat { return } // the Mac's repeats are not said
        guard let code = keyCodes[event.keyCode] else {
            unmapped += 1
            return
        }
        // A press is always said. A release is said only of what the
        // guest has down: one whose press it never saw, as the menu's
        // shortcut's, or that was released for it already (released), is
        // nothing to it.
        if down {
            // The modifiers as the event has them, first: one that was
            // held while the window had lost the keyboard is up for the
            // guest, and is held for this key.
            modifiers(event.modifierFlags, key: event.keyCode)
            held.insert(code)
        } else if held.remove(code) == nil {
            return
        }
        record(EV_KEY, code, down ? 1 : 0)
        syn()
    }
    override func keyDown(with event: NSEvent) { key(event, true) }
    override func keyUp(with event: NSEvent) { key(event, false) }
    // The Mac's keys of each modifier, the left one first, which is said
    // when the event's own key is not one of them.
    static let modifiers: [(NSEvent.ModifierFlags, [UInt16])] = [
        (.shift, [56, 60]), (.control, [59, 62]), (.option, [58, 61]), (.command, [55, 54]),
        (.capsLock, [57]),
    ]
    // A modifier's own key: down when its flag appears, up when it goes,
    // and then the key that was said down, whichever of the two the
    // event names. key is the Mac's key of the event, which is a
    // modifier's own at a change of the modifiers and not at a press.
    override func flagsChanged(with event: NSEvent) {
        modifiers(event.modifierFlags, key: event.keyCode)
    }
    func modifiers(_ now: NSEvent.ModifierFlags, key: UInt16) {
        for (mask, keys) in EventView.modifiers where flags.contains(mask) != now.contains(mask) {
            let down = now.contains(mask)
            let mac = keys.contains(key) ? key : keys[0]
            let code = down ? keyCodes[mac]! : modifierKey[mask.rawValue] ?? keyCodes[mac]!
            modifierKey[mask.rawValue] = down && mask != .capsLock ? code : nil
            record(EV_KEY, code, down ? 1 : 0)
            syn()
        }
        flags = now
    }
    // The window lost the keyboard, to another window or another
    // application: the releases of what is held now go there and not
    // here, so the guest is told them at once, the keys and the
    // modifiers. Without this a Command held for Command-Tab stays down
    // in the guest until it is pressed and released here again. Caps
    // Lock stays as it is. A modifier still held when the window has the
    // keyboard again is up for the guest until the modifiers next change
    // or a key is pressed, and is then said down first, since it is.
    override func viewDidMoveToWindow() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let w = window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(released(_:)), name: NSWindow.didResignKeyNotification, object: w)
            NotificationCenter.default.addObserver(
                self, selector: #selector(regained(_:)), name: NSWindow.didBecomeKeyNotification, object: w)
        }
    }
    // The keyboard back, with the pointer perhaps standing over the view.
    @objc func regained(_ notification: Notification) {
        hideIfInside()
    }
    @objc func released(_ notification: Notification) {
        hide(false) // the Mac's pointer is the person's again
        for code in (Array(held) + Array(modifierKey.values)).sorted() { // Bound: the keys of a keyboard
            record(EV_KEY, code, 0)
            syn()
        }
        held.removeAll()
        modifierKey.removeAll()
        flags.formIntersection(.capsLock)
    }
}

// With fullscreen=1 the VM starts when the window is fullscreen, once: the
// person may leave fullscreen and enter it again.
final class WindowDelegate: NSObject, NSWindowDelegate {
    var started = !fullscreen
    var refusals = 0
    // No menu bar and no Dock over the fullscreen window, which would
    // come down at the pointer's touch of the screen's edge: while macOS
    // draws anything over the window, the window server composites it,
    // 23 ms to the glass where it hands a drawable to the display in 7,
    // and the change between the two loses most ticks for a while
    // (docs/measurements/m7-fullscreen-chrome.md). Control-Command-F and
    // Globe-F, the menu's item's keys, still leave fullscreen.
    func window(
        _ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .hideDock, .hideMenuBar]
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        quitItem?.keyEquivalent = ""
        if !started {
            started = true
            startVM()
        }
    }
    // macOS refuses while another fullscreen window is closing, as that of
    // a run that has just ended: asked again, a few times.
    // By itself, the window is Garden: closing it asks the guest to halt,
    // and the window stays until the guest has (shutDown). A run that was
    // given its arguments ends when the guest does, and its window with it.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if standalone == nil { return true }
        shutDown()
        return false
    }
    // Command-Q is the menu's Quit while Garden is a window among the
    // Mac's. Fullscreen, Garden has the keyboard as a game would: the key
    // is the guest's like any other, and what the Mac does not let an
    // application take, with the menu's fullscreen keys to come back by,
    // is all that is not.
    func windowDidExitFullScreen(_ notification: Notification) {
        quitItem?.keyEquivalent = "q"
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if started {
            return // the person's own try, which the system refused
        }
        refusals += 1
        if refusals == 5 { fail("fullscreen=1: the window could not be made fullscreen, asked five times") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { window.toggleFullScreen(nil) }
    }
}
let windowDelegate = WindowDelegate()

// The application's menu, of one item: the window made fullscreen and
// back. The system's shortcuts for that, Control-Command-F and Globe-F,
// are the item's: without it they are keys like any other, and every
// other key is the guest's (EventView). By itself, a second: Quit, with
// Command-Q while the window is not fullscreen (WindowDelegate), which
// ends the run as closing the window does, by asking the guest to halt
// (Terminator).
var quitItem: NSMenuItem? = nil
func fullscreenMenu() -> NSMenu {
    let items = NSMenu()
    let item = items.addItem(
        withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    item.keyEquivalentModifierMask = [.control, .command]
    if standalone != nil {
        quitItem = items.addItem(withTitle: "Quit Garden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    let first = NSMenuItem()
    first.submenu = items
    let menu = NSMenu()
    menu.addItem(first)
    return menu
}

// Garden by itself is ended by asking the guest to halt: a HALT on the
// agent port, the record garden halt sends (PortBridge.halt), which the
// gateway passes to init and sv ends the run on, its stores as a halt
// leaves them. vzrun exits when the guest has stopped
// (Delegate), and the window is there until then. A guest that has not
// stopped in ten seconds is not going to, its gateway gone or stuck: the
// run is ended then as a cut of the power ends it, which the store is made
// for, and the console says so. Asked twice, it is asked once.
let haltSeconds = 10.0
var shuttingDown = false
func shutDown() {
    if shuttingDown { return }
    shuttingDown = true
    guard let bridge = agent else { standaloneExit(0) } // no agent port: nobody to ask
    DispatchQueue.global().async { bridge.halt() }
    DispatchQueue.main.asyncAfter(deadline: .now() + haltSeconds) {
        FileHandle.standardError.write(
            "vzrun: the guest did not halt within \(Int(haltSeconds)) s of being asked: the run is ended as it is\n".data(using: .utf8)!)
        standaloneExit(3)
    }
}

// The application's end, by the menu's Quit, the Dock's or the Mac's own at
// a logout: later, when the guest has halted.
final class Terminator: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shutDown()
        return .terminateLater
    }
}
let terminator = Terminator()

// The VM is created on, and must be driven from, the main queue; the delegate
// and the timeout fire there too.
final class Delegate: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ vm: VZVirtualMachine) {
        guestRuns = false
        // What the GPU's side still has to say, before the exit below ends
        // every thread. The ring's thread may not have come to the cell's
        // last frames yet, a stream's close among them, and the surface's
        // line is said by a block that thread puts on this queue, behind
        // this call: so the thread is waited for, and the line said here.
        if gpuPort != nil && gpuring_finish() == 0 {
            FileHandle.standardError.write(
                "vzrun: gpu: the ring's thread did not end its streams in a second: the lines it owes are not said\n"
                    .data(using: .utf8)!)
        }
        surfaceView?.taken(false)
        if let e = eventView, e.pointerReports != 0 || e.hides != 0 {
            FileHandle.standardError.write(
                "vzrun: input: \(e.pointerReports) reports of the pointer, \(e.pointerMost) in their busiest second; \(e.dragReports) of them with a button held, \(e.dragMost) in their busiest second; the Mac's pointer hidden \(e.hides) times\n"
                    .data(using: .utf8)!)
        }
        if let a = agent, a.dropped != 0 {
            FileHandle.standardError.write(
                "vzrun: agent: \(a.dropped) bytes from the guest dropped with no connection\n".data(using: .utf8)!)
        }
        if let p = peer, p.dropped != 0 {
            FileHandle.standardError.write(
                "vzrun: peer: \(p.dropped) bytes from the guest dropped as the link closed\n".data(using: .utf8)!)
        }
        // By itself, a run that nobody asked to end is one the system
        // ended: sv refused something or init is gone. The person has no
        // terminal, and the next start begins the console anew.
        if standalone != nil && !shuttingDown && !(agent?.haltWasAsked ?? false) { standaloneStopped() }
        standaloneExit(0) // exit, and by itself the pid file with it
    }
    func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) {
        guestRuns = false
        fail("the VM stopped with an error: \(error.localizedDescription)", status: 2)
    }
}
let delegate = Delegate()
let vm = VZVirtualMachine(configuration: config)
// The window's surface, when there is a window: the layer
// and the view that shows it are made here, before the ring is served,
// since Dawn speaks to the view from the ring's thread: when a stream
// took the surface and when it is free again, when a drawable is wanted
// and when one was presented. The view is put in the window below.
let screenHz = NSScreen.main?.maximumFramesPerSecond ?? 60
if let size = displaySize {
    let layer = CAMetalLayer()
    // Two drawables and not the layer's three: a frame that is presented
    // waits behind fewer, 23 ms to the glass where three give 32
    // (docs/measurements/m7-b1-latency.md; engine's makeBackingLayer),
    // and in a fullscreen window one refresh, 7 ms, which three do not
    // hold (docs/measurements/m7-b1-fullscreen.md).
    layer.maximumDrawableCount = 2
    surfaceView = SurfaceView(
        frame: NSRect(x: 0, y: 0, width: size.width, height: size.height), layer: layer)
    garden_gpu_display(
        Unmanaged.passUnretained(layer).toOpaque(), surfaceView!.size.0, surfaceView!.size.1, surfaceView!.scale,
        UInt32(1_000_000_000 / screenHz),
        { taken in DispatchQueue.main.async { surfaceView?.taken(taken != 0) } },
        { surfaceView?.wanted.signal() })
}
if wgpuNull { garden_gpu_null() }
gpuPort?.start()
timePort.start()
vm.delegate = delegate
// The VM's start: at once, or with fullscreen=1 when the window is
// fullscreen (WindowDelegate), so that nothing of the run is shown in the
// window or in the change from it.
func startVM() {
    guestRuns = true
    vm.start { result in
        if case .failure(let error) = result {
            guestRuns = false
            fail("cannot start the VM: \(error.localizedDescription)")
        }
        if let clone = clonePath { // the VM holds the file now
            unlink(clone)
            clonePath = nil
        }
        // The guest's time to bring sv up (startSeconds), which a pause=
        // takes its seconds out of: those are added.
        let limit = startSeconds + (pauseSeconds ?? 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
            if !timePort.hasAsked() {
                // By itself the reader is a person at an alert, who has
                // no docs/vzrun.md: what to do is said in its place.
                fail(
                    "sv has not asked for the time \(String(format: "%g", limit)) s after the VM started: the guest stalled before sv was up, and the run is ended"
                        + (standalone != nil ? ". Open Garden again" : " (docs/vzrun.md 8)"),
                    status: 3)
            }
        }
    }
    if let seconds = pauseSeconds {
        // The guest's counter stops while the VM is paused, as it does while
        // the Mac sleeps, and its wall clock is behind by the pause from then
        // on; the notice at the resume is the one a wake sends (time.swift).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            vm.pause { result in
                if case .failure(let error) = result { fail("pause=: \(error.localizedDescription)") }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3 + seconds) {
            vm.resume { result in
                if case .failure(let error) = result { fail("pause=: \(error.localizedDescription)") }
                timePort.notice()
            }
        }
    }
}
if !fullscreen {
    startVM()
}
DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
    if !windowDelegate.started {
        fail("fullscreen=1: the window is not fullscreen after \(Int(timeoutSeconds)) s, and the VM was not started")
    }
    if agentPath == nil { // with an agent the run ends by HALT, not by a clock
        fail("the guest is still running after \(Int(timeoutSeconds)) s", status: 3)
    }
}
if let size = displaySize {
    // A window with the surface's view and, over it, the event view,
    // each over all of the window whatever its size: the surface is the
    // window's size, and the stream that has it is told when that has
    // changed and settled (SurfaceView.measured), and the pointer is where
    // that stream draws it. The application's run loop in place of the
    // plain queue: the main queue is served either way, so the delegate
    // and the timeout above still fire.
    let frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
    let container = NSView(frame: frame)
    let surface = surfaceView!
    surface.autoresizingMask = [.width, .height]
    container.addSubview(surface)
    // The events are ours: a view that draws nothing and turns what the
    // hand does into records on the input port.
    let events = EventView(frame: frame, writer: inputPipe!.fileHandleForWriting.fileDescriptor)
    events.autoresizingMask = [.width, .height]
    container.addSubview(events)
    eventView = events
    // AppKit puts moves of the pointer that wait together, as when the
    // main thread is busy, and a guest that draws the pointer shows it
    // only as often as it is told: that is off. With it off the reports
    // came at the screen's rate, 117 to 120 a second; what it would be
    // with it on was not counted.
    NSEvent.isMouseCoalescingEnabled = false
    // Resizable: the surface is the window's size, whatever that becomes,
    // fullscreen as well.
    let window = NSWindow(
        contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false)
    window.title = "Garden"
    window.contentView = container
    // Fullscreen by the window's green button and by the menu's item,
    // which has the system's shortcuts. The window's black is what shows
    // while no stream has the surface.
    window.collectionBehavior = [.fullScreenPrimary]
    window.backgroundColor = .black
    // Never resized to nothing, where a pointer's place in the picture is
    // no number (EventView.pointer).
    window.contentMinSize = NSSize(width: 64, height: 64)
    window.delegate = windowDelegate
    app.mainMenu = fullscreenMenu()
    if standalone != nil { app.delegate = terminator }
    window.setFrameOrigin(NSPoint(x: 40, y: 40))
    if background {
        // Shown, not activated: an inactive application's orderFront keeps
        // the window behind the active application's, and the keyboard
        // stays there until the person brings vzrun forward. Which they
        // can once the launch is over: the application is made a regular
        // one then, in the Dock, and a click on its window activates it.
        // Not sooner: made regular at the run loop's first turn, it is
        // activated as if it had been regular from the start. The window
        // is shown a turn after that. Ordered in sooner, before the run
        // loop or with the change of policy, it was not on the screen
        // afterwards in most runs, and why is not known: so a window
        // that is not on the screen after this either is said.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: app, queue: nil
        ) { _ in
            app.setActivationPolicy(.regular)
            DispatchQueue.main.async {
                window.orderFront(nil)
                if !window.isVisible {
                    FileHandle.standardError.write(
                        "vzrun: background=1: the window was ordered in and is not on the screen\n".data(using: .utf8)!)
                }
            }
        }
    } else {
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
    }
    window.makeFirstResponder(events)
    surface.startTicks(of: window, hz: screenHz)
    if fullscreen {
        // Asked for once the application's run loop turns, and the VM
        // starts when the window is fullscreen (WindowDelegate). Not asked
        // for here, before the application has launched: the window is
        // fullscreen then as well, and for as long as it stays so its
        // frames take a window's three refreshes to the glass, not one
        // (docs/measurements/m7-b1-fullscreen.md).
        DispatchQueue.main.async { window.toggleFullScreen(nil) }
    }
    app.run()
}
// Without a window, the main run loop, which serves the main queue as
// dispatchMain would and also delivers the notifications the time port
// listens for (time.swift).
while true { RunLoop.main.run() }
