// host/macos/main.swift: boots the Linux kernel and initramfs in a VM made
// by Virtualization.framework. Linux runs Garden cells as EL0 tasks. docs/m1.md section 1.3; the window, its
// input and the GPU's side are docs/vzrun.md.
//
//   vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus>
//         [share=<dir>] [disk=<image>] [incognito=1] [display=<W>x<H>|display=1] [background=1]
//         [fullscreen=1] [timeout=<seconds>]
//         [agent=<socket> [service=1]] [peer=<socket>] [vault=<socket>] [network=1 [mac=<address>]] [gpu=1] [wgpu=null] [pid=<file>] [pause=<seconds>]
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
// Bedrock to read; vzrun is
// then an application with a window instead of a tool on a queue, and the
// run still ends when the guest powers off. The window comes to the front
// with the keyboard; with background=1 it is shown without activating the
// application, so the keyboard stays where it was and the window is behind
// the application that has it, in the Dock to bring forward. The window can
// be made fullscreen, by its green button or the system's shortcut, and
// with fullscreen=1 it is before the VM starts: the surface is then the
// screen's size (docs/vzrun.md 2). A virtio entropy device is
// always attached: Bedrock's ids are random. With network=1 a virtio NIC
// uses NAT. A guest with a QUIC role acquires its address in the background.
// With agent=<path>, a second port of the console device carries
// the agent's records (docs/m6.md 2), bridged to a Unix socket at that path
// which any number of the Mac's garden processes connect to at once, their
// requests taking turns (agentport.swift). With a window or an agent port
// the run has no time limit unless timeout= sets one. With
// service=1 as well, Garden.app's agent service, garden agent, runs beside
// it for as long as vzrun does (docs/vzrun.md 9). With
// pid=<file>, the process id is written
// there first thing, for a garden that launched vzrun through LaunchServices
// and is not its parent (docs/vzrun.md 2).
// With peer=<path>, a third port carries another Garden's bytes both ways
// (docs/kvts.md 5), bridged to a Unix socket at that path the same way;
// its bytes from the guest wait for a connection instead of being dropped.
// With gpu=1, a fourth port, the GPU port, for the GPU ring's knocks, a
// sixth, the ring port, which only Bedrock holds, and a virtio device no driver
// in the guest claims (gpuport.swift): Bedrock writes on the ring port where
// the ring is in the guest's memory, vzrun maps it through the device and
// serves it, and gives it back when Bedrock asks, before Bedrock executes itself
// (docs/m7.md 3, 4); with display= as well, the window has a WebGPU surface
// that a stream of the ring may take, a layer Dawn owns
// (SurfaceView below; docs/m7.md 6); with wgpu=null as well, every
// stream's adapter is Dawn's Null backend's, whatever the stream asks
// for (dawn.cc; docs/m7.md 6). Always, a fifth port: the time port (time.swift; docs/time.md), on
// which Bedrock asks for the Mac's time and zone and vzrun answers, and says
// unasked when the Mac woke or its clock or zone changed; time=host on the
// kernel's line tells Bedrock to use it. With pause=<seconds>, three seconds
// after the start the VM is paused for that long and resumed, which stops
// the guest's clocks as the Mac's sleep does: the test of the clock's
// correction.
//
// vzrun does not parse the console. Status 0 means the guest powered off
// and console output drained. Status 1 covers usage, setup and console
// failures, including a ten-second drain timeout. Status 2 means the VM
// stopped with an error. Status 3 means the guest exceeded its timeout
// or had not brought Bedrock up ten seconds after the VM started.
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

// How long a guest has to bring Bedrock up. Bedrock asks for the time once it has
// the store and before any cell runs (bedrock/main.c, devices_open), and vzrun
// puts time=host on every line, so the first ask on the time port says
// that Bedrock is up. A guest that has not asked after this long is not going
// to: its kernel hung on the way to init, as it does when Virtualization
// refuses the console's first bytes and never gives the buffer back
// (docs/vzrun.md 8), or it has no console to start Bedrock on. It never ends
// by itself, so the run is ended for it even on an untimed run.
// vzrun knows that Bedrock is not up, not why.
let startSeconds = 10.0

// The clone of the disk image an incognito=1 run is on (below), named until
// the VM holds it open: a failure before that takes it along.
let runLock = NSLock() // clonePath and guestRuns are shared by VM callbacks and failure paths
var clonePath: String? = nil
func unlinkClone() {
    runLock.withLock {
        if let path = clonePath {
            unlink(path)
            clonePath = nil
        }
    }
}

// Whether the guest runs: from the call that starts the VM to its stop,
// or to that call's failure. From the call, not from its completion, which
// the VM queue serves later: the guest may be up by then, and Bedrock counts
// its boot attempt on the disk within milliseconds. By itself, a failure
// while the guest does not run has nothing that writes the disk, and gives
// the profile up before its alert (fail); one while it does keeps the
// profile until the process ends.
var guestRuns = false

// The agent port's bridge, once there is one (agentport.swift). Here,
// before the first thing that can fail: giving a profile up ends its
// connections.
var agent: AgentPort? = nil

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(("vzrun: " + message + "\n").data(using: .utf8)!)
    unlinkClone()
    if standalone != nil && CommandLine.arguments.count == 1 { // by itself: to the person, who has no terminal
        if !runLock.withLock({ guestRuns }) { standaloneRelease() }
        standaloneAlert("Garden stopped", message)
    }
    standaloneExit(status)
}

let usage =
    "usage: vzrun <Image> <initramfs.cpio> <command line> <memory MiB> <cpus> [share=<dir>] [disk=<image>] [incognito=1] [display=<W>x<H>|display=1] [background=1] [fullscreen=1] [agent=<socket> [service=1]] [peer=<socket>] [vault=<socket>] [network=1 [mac=<address>]] [gpu=1] [wgpu=null] [pid=<file>] [pause=<seconds>] [timeout=<seconds>]"
// With no arguments in a Garden.app that holds a disk, the arguments are
// standalone.swift's: Garden by itself (docs/vzrun.md 9).
let standalone = standaloneArguments()
let args = standalone?.arguments ?? CommandLine.arguments
if args.count < 6 || args.count > 22 {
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
var caretPipe: Pipe? // the input port’s fixed-size caret replies
var eventView: EventView? = nil // the window's events, for the run's numbers
var surfaceView: SurfaceView? = nil // the window's WebGPU surface, with display= and gpu=1 (docs/m7.md 6)
var agentPath: String? = nil // the agent port's socket (docs/m6.md 2)
var agentService = false // service=1: Garden.app's agent service beside the port (agentport.swift)
var network = false
var networkMAC: VZMACAddress?
var peerPath: String? = nil // the peer port's socket (docs/kvts.md 5)
var peer: PortBridge? = nil
var vaultPath: String? = nil // the vault port's socket: the device secret in, the vault's answers out (docs/vault.md)
var clipboard: ClipboardPort? // belongs to this window and instance
var gpuPort: GPUPort? = nil // the GPU port and the ring's device, with gpu=1 (docs/m7.md 3)
var wgpuNull = false // wgpu=null: every stream of the ring on Dawn's Null backend (docs/m7.md 6)
var pauseSeconds: Double? = nil // pause=<seconds>: the VM paused that long, three seconds in
var timeoutSeconds: UInt32?
let timePort = TimePort() // the time port (docs/time.md)
for arg in args.dropFirst(6) {
    if arg.hasPrefix("share=") {
        shareDir = String(arg.dropFirst("share=".count))
    } else if arg.hasPrefix("disk=") {
        diskPath = String(arg.dropFirst("disk=".count))
    } else if arg.hasPrefix("agent=") {
        agentPath = String(arg.dropFirst("agent=".count))
    } else if arg == "service=1" {
        agentService = true
    } else if arg == "network=1" {
        network = true
    } else if arg.hasPrefix("mac=") {
        guard networkMAC == nil, let mac = VZMACAddress(string: String(arg.dropFirst(4))),
              mac.isLocallyAdministeredAddress && mac.isUnicastAddress else {
            fail("mac= needs one locally administered unicast Ethernet address")
        }
        networkMAC = mac
    } else if arg.hasPrefix("peer=") {
        peerPath = String(arg.dropFirst("peer=".count))
    } else if arg.hasPrefix("vault=") {
        vaultPath = String(arg.dropFirst("vault=".count))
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
    } else if arg.hasPrefix("timeout=") {
        guard timeoutSeconds == nil, let seconds = UInt32(arg.dropFirst("timeout=".count)), seconds > 0 else {
            fail("timeout= needs one positive whole number of seconds")
        }
        timeoutSeconds = seconds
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
if let vaultPath, vaultPath == peerPath { fail("vault= needs a socket of its own") }
if incognito && diskPath == nil { fail("incognito=1 needs disk=") }
if networkMAC != nil && !network { fail("mac= needs network=1") }
if agentService && agentPath == nil { fail("service=1 needs agent=: the agent service speaks to the agent port") }

for url in [kernelURL, initrdURL] where !FileManager.default.isReadableFile(atPath: url.path) {
    fail("cannot read \(url.path)")
}

// Different checkouts can point at the same profile. Resolve the named
// instance link once, then hold the same disk lock as a packaged launch.
let developmentProfile: Bool = {
    guard standalone == nil, !incognito, let path = diskPath, path.hasSuffix(".store.img") else { return false }
    let disk = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard disk.lastPathComponent == "disk.img" else { return false }
    lockProfileDisk(disk.deletingLastPathComponent().path)
    diskPath = disk.path
    return true
}()

// A foreground CLI boot owns this VM. Watch its parent before starting the
// guest. If the CLI ended during setup, release the private SDK and profile.
let bootParentWatch: DispatchSourceProcess? = {
    guard let word = ProcessInfo.processInfo.environment["GARDEN_BOOT_PARENT"] else { return nil }
    func end() -> Never { unlinkClone(); standaloneExit(1) }
    guard let pid = pid_t(word), pid > 1, pid == getppid() else { end() }
    // Setup owns the SDK directory and disk clone on the main thread.
    // Finish that handoff before cleanup, even if the CLI exits mid-copy.
    let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    watch.setEventHandler { end() }
    watch.setRegistrationHandler { if getppid() != pid { end() } }
    watch.activate()
    return watch
}()
// A preparation timeout sends SIGTERM while the CLI is still alive. Retire
// the same SDK and disk on the setup thread, including a signal mid-copy.
let preparationStop: DispatchSourceSignal? = {
    guard bootParentWatch != nil && agentPath != nil else { return nil }
    signal(SIGTERM, { _ in })
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler { unlinkClone(); standaloneExit(1) }
    stop.activate()
    return stop
}()
// Put runner-owned words before the guest binary arguments. The build
// marker is first, and the complete trusted line (including its NUL) must
// fit the arm64 Linux UAPI's COMMAND_LINE_SIZE (asm/setup.h).
let reportBoot = bootParentWatch != nil && !args[3].split(separator: " ").contains("--")
let guestOptions = "time=host" + (displaySize != nil ? " window=1" : "") + (network ? " dhcp=1" : "")
    + (reportBoot ? " bootreport=1" : "")
let ordinaryLine: String
if let dashes = args[3].range(of: " -- ") {
    ordinaryLine = args[3].replacingCharacters(in: dashes, with: " \(guestOptions) -- ")
} else {
    ordinaryLine = args[3] + " " + guestOptions
}
guard ordinaryLine.utf8.count < 2048 else { fail("guest command line exceeds 2047 bytes") }
let trustedLine = "buildworker=1 " + ordinaryLine
let allowBuild = agentPath != nil && trustedLine.utf8.count < 2048
    && ProcessInfo.processInfo.environment["GARDEN_BUILD_PORT"] != "0"
let compilerBoot = allowBuild ? CompilerBoot.prepare(kernel: kernelURL, initrd: initrdURL, line: args[3]) : nil
let commandLine = compilerBoot == nil ? ordinaryLine : trustedLine
let bootLoader = VZLinuxBootLoader(kernelURL: compilerBoot?.kernel ?? kernelURL)
bootLoader.initialRamdiskURL = compilerBoot?.initrd ?? initrdURL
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

let platform = VZGenericPlatformConfiguration()

// Linux waits for hvc0's transmit buffer with interrupts disabled
// (virtio_console.c, __send_to_port). Let the VM service return it as soon
// as the bytes fit in a local socket, even when stdout has stopped reading.
final class ConsoleOutput {
    let guest: FileHandle
    private let drained = DispatchSemaphore(value: 0)

    init() {
        var fds = [Int32](repeating: -1, count: 2)
        if socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) != 0 { fail("cannot create the console socket") }
        for fd in fds {
            if fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 { fail("cannot protect the console descriptor") }
        }
        guest = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let reader = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        Thread { [drained] in
            var bytes = [UInt8](repeating: 0, count: 16384)
            while true { // Bound: the guest's output, through shutdown below
                let n = read(reader.fileDescriptor, &bytes, bytes.count)
                if n == 0 { break }
                if n < 0 && errno == EINTR { continue }
                if n < 0 || !PortBridge.writeAll(STDOUT_FILENO, bytes, n) {
                    fail("cannot forward the guest console")
                }
            }
            drained.signal()
        }.start()
    }

    // VZ can retain its copy of the descriptor after power-off. End the
    // stream after the last accepted byte, then wait for it to reach stdout.
    func finish() {
        // stderr can be the same full pipe. Even a diagnostic could block forever.
        if shutdown(guest.fileDescriptor, SHUT_WR) != 0 || drained.wait(timeout: .now() + 10) != .success {
            standaloneExit(1)
        }
    }
}

let consoleOutput = ConsoleOutput()
let console = VZVirtioConsoleDeviceSerialPortConfiguration()
console.attachment = VZFileHandleSerialPortAttachment(
    fileHandleForReading: FileHandle.standardInput,
    fileHandleForWriting: consoleOutput.guest)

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
        runLock.withLock { clonePath = path }
    }
    // Synchronization .full: a flush from the guest (Bedrock's fsync) reaches the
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
if network {
    let nic = VZVirtioNetworkDeviceConfiguration()
    if let mac = networkMAC { nic.macAddress = mac }
    nic.attachment = VZNATNetworkDeviceAttachment()
    config.networkDevices = [nic]
}
if let g = gpuPort {
    config.customVirtioDevices = [g.configuration()]
}
do {
    // One console device for our ports. Port 0, with the window: the
    // Mac's keyboard and pointer as evdev-shaped records from the view,
    // which Bedrock reads as /dev/vport<n>p0 (docs/vzrun.md 1). Port 1, with
    // agent=: the agent's records both ways, /dev/vport<n>p1 (docs/m6.md 2).
    // Port 2, with peer=: another Garden's bytes both ways, /dev/vport<n>p2
    // (docs/kvts.md 5). Ports 3 and 5, with gpu=1: the GPU port and the
    // ring port (docs/m7.md 3). Port 4, always: the time port,
    // /dev/vport<n>p4 (docs/time.md). Port 9, with vault= or by itself: the
    // vault port, the device secret's records to the vault's cell and its
    // answers back, /dev/vport<n>p9 (docs/vault.md).
    let consoleDevice = VZVirtioConsoleDeviceConfiguration()
    if displaySize != nil {
        let pipe = Pipe()
        inputPipe = pipe
        let feedback = Pipe()
        caretPipe = feedback
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-input"
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: pipe.fileHandleForReading, fileHandleForWriting: feedback.fileHandleForWriting)
        consoleDevice.ports[0] = port
    }
    if let path = agentPath {
        let bridge = AgentPort(path: path)
        agent = bridge
        if agentService { AgentPort.startService(socket: path, incognito: incognito) }
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-agent"
        port.attachment = bridge.stream.attachment
        consoleDevice.ports[1] = port
    }
    if let path = peerPath {
        let bridge = PortBridge(label: "peer", path: path)
        peer = bridge
        consoleDevice.ports[2] = bridge.port("garden-peer")
    }
    if let standalone, standalone.unlock {
        // The vault's answers have no reader here. They go to /dev/null
        // opened as a file, since the attachment refuses
        // FileHandle.nullDevice, which has no descriptor.
        let unlock = VZVirtioConsolePortConfiguration()
        unlock.name = "garden-vault"
        let secret = Pipe()
        unlock.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: secret.fileHandleForReading,
                                                             fileHandleForWriting: FileHandle(forWritingAtPath: "/dev/null"))
        consoleDevice.ports[9] = unlock
        startVaultUnlock(secret.fileHandleForWriting, account: standalone.vaultAccount)
    } else if let path = vaultPath {
        let bridge = PortBridge(label: "vault", path: path)
        consoleDevice.ports[9] = bridge.port("garden-vault")
    }
    if displaySize != nil {
        #if GARDEN_CLIPBOARD_TEST
        let board = testClipboardBoard()
        #else
        let board = NSPasteboard.general
        #endif
        let bridge = ClipboardPort(pasteboard: board)
        clipboard = bridge
        consoleDevice.ports[7] = bridge.port()
    }
    if let g = gpuPort {
        consoleDevice.ports[3] = g.port() // /dev/vport<n>p3 (docs/m7.md 3)
        consoleDevice.ports[5] = g.ringPort() // /dev/vport<n>p5, Bedrock's alone
    }
    if reportBoot {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-boot-report"
        port.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: FileHandle.standardError,
                                                          fileHandleForWriting: FileHandle.standardError)
        consoleDevice.ports[11] = port
    }
    if let compilerBoot {
        let port = VZVirtioConsolePortConfiguration()
        port.name = "garden-cache-key"
        port.attachment = compilerBoot.attachment
        consoleDevice.ports[8] = port
    }
    consoleDevice.ports[4] = timePort.port()
    config.consoleDevices = [consoleDevice]
}
do {
    try config.validate()
} catch {
    fail("configuration rejected: \(error.localizedDescription)")
}

// An input record starts with an 8-byte evdev header. PORT_KEY adds 44 bytes
// of ticket, logical key and counted text. EV_SYN ends the report (docs/vzrun.md 1).
let EV_SYN: UInt16 = 0, EV_KEY: UInt16 = 1, EV_REL: UInt16 = 2, EV_ABS: UInt16 = 3
let PORT_KEY: UInt16 = 0x8001 // bedrock/input.c, struct port_key
let BTN_LEFT: UInt16 = 0x110, BTN_RIGHT: UInt16 = 0x111, BTN_MIDDLE: UInt16 = 0x112
let REL_HWHEEL: UInt16 = 6, REL_WHEEL: UInt16 = 8
let ABS_X: UInt16 = 0, ABS_Y: UInt16 = 1
let axisMax = 32767.0

// The peer port's bridge (docs/kvts.md 5): a Unix socket that garden link
// connects to, one connection at a time, and a pipe each way to the port.
// A thread accepts and copies the connection's bytes to the guest as they
// come; another copies the guest's bytes to the connection. The guest's
// bytes wait in the thread's hands, then in the pipe and behind it in the
// guest's own buffer, until a link comes, since what a cell sends its peer
// must reach it; only bytes written to a connection as it closes are lost.
// The agent port's bridge, which takes many connections, is AgentPort
// (agentport.swift).
final class PortBridge {
    let toGuest = Pipe()
    let fromGuest = Pipe()
    let condition = NSCondition() // guards connection, and says when one came
    var connection: Int32 = -1
    var dropped = 0
    let label: String

    func port(_ name: String) -> VZVirtioConsolePortConfiguration {
        let port = VZVirtioConsolePortConfiguration()
        port.name = name
        port.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: toGuest.fileHandleForReading,
                                                           fileHandleForWriting: fromGuest.fileHandleForWriting)
        return port
    }

    init(label: String, path: String) {
        self.label = label
        signal(SIGPIPE, SIG_IGN) // a connection gone is a write error, not the end of vzrun
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        if listener < 0 { fail("\(label)=: cannot make a socket") }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC) // not the agent service's, which vzrun spawns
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
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                condition.lock()
                connection = c
                condition.broadcast()
                condition.unlock()
                copy(c, to: toGuestFd)
                condition.lock()
                connection = -1
                condition.unlock()
                close(c)
            }
        }.start()
        Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true { // the guest's bytes to the connection, once there is one
                let n = read(fromGuestFd, &buf, buf.count)
                if n <= 0 { fail("the \(label) port's pipe is closed") }
                condition.lock()
                while connection < 0 { condition.wait() } // the peer's bytes wait for a link
                let c = dup(connection)
                condition.unlock()
                if c < 0 { fail("cannot retain the \(label) connection") }
                defer { close(c) }
                if !PortBridge.writeAll(c, buf, n) {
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

    static func writeAll(_ fd: Int32, _ buf: [UInt8], _ count: Int) -> Bool {
        var done = 0
        while done < count {
            let n = buf.withUnsafeBytes { write(fd, $0.baseAddress! + done, count - done) }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno == EAGAIN && fd == STDOUT_FILENO {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&p, 1, -1) > 0 || errno == EINTR { continue }
                return false
            }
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
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(screenChanged(_:)),
                           name: NSWindow.didChangeScreenNotification, object: window)
        center.addObserver(self, selector: #selector(screenChanged(_:)),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        updateHeadroom()
        center.addObserver(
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
                while true {
                    let request = garden_gpu_drawable_request()
                    if request == 0 { break }
                    let handed = autoreleasepool {
                        guard let d = metal.nextDrawable() else { return false }
                        d.addPresentedHandler { [self] p in glass(p) }
                        return garden_gpu_drawable(request, Unmanaged<AnyObject>.passRetained(d).toOpaque()) != 0
                    }
                    if !handed { break }
                    DispatchQueue.main.async { [self] in handedOver() }
                }
            }
        }
        t.name = "garden.vzrun.drawables"
        t.qualityOfService = .userInteractive
        t.start()
    }

    // AppKit posts the screen-parameters notification when current EDR
    // headroom changes, including brightness changes on the same screen.
    static func headroom(of screen: NSScreen?) -> Float {
        let value = Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        return value.isFinite && value >= 1 ? value : 1
    }
    @objc func screenChanged(_ notification: Notification) {
        updateHeadroom()
    }
    private func updateHeadroom() {
        if garden_gpu_surface_headroom(Self.headroom(of: window?.screen)) != 0 {
            gpuring_surface_news()
        }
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
        } else if garden_gpu_drawable_request() != 0 && owed < 2 {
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

// The Metal swapchain sets pixelFormat when it installs a configuration.
// Dawn's void surfaceConfigure also returns on validation errors. In
// that case the layer still has the format from the previous swapchain.
final class SurfaceLayer: CAMetalLayer {
    var installedFormat = false
    override var pixelFormat: MTLPixelFormat {
        didSet { installedFormat = true }
    }
}

// Runs on the ring's thread before a drawable is requested.
@_cdecl("garden_surface_color")
func gardenSurfaceColor(_ layer: UnsafeMutableRawPointer, _ afterConfigure: Int32, _ encoded: Int32) -> Int32 {
    let metal = Unmanaged<SurfaceLayer>.fromOpaque(layer).takeUnretainedValue()
    let configured = afterConfigure != 0 && metal.installedFormat
    metal.installedFormat = false
    let edr = configured && metal.pixelFormat == .rgba16Float
    let p3 = encoded != 0 ? CGColorSpace.extendedDisplayP3 : CGColorSpace.extendedLinearDisplayP3
    metal.colorspace = CGColorSpace(name: edr ? p3 : CGColorSpace.sRGB)!
    metal.wantsExtendedDynamicRangeContent = edr
    // The ring thread has no run loop to commit these layer changes.
    CATransaction.flush()
    return configured ? 1 : 0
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

final class EventView: NSView, NSTextInputClient {
    var composition = NativeComposition()
    var interpreting: NSEvent?
    var imeAnswered = false
    var forwardCommand = false
    var discarding = false
    var rejectedMark = false
    let writer: Int32
    var report = [UInt8]()
    var keys = GuestKeys()
    var modifiers = GuestModifiers()
    var wheelRest = 0.0 // of a pixel, from a trackpad's fractions
    var hwheelRest = 0.0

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
        // Hit-test the displayed mark before cancelling it.
        if down { discardComposition(notify: true) }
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
    // The distance the content is to move, in pixels of the screen,
    // positive away from the hand, scrolling up, as a window of the Mac's
    // would move it (cell/sys.h, SYS_INPUT_WHEEL): a device with precise
    // deltas, a trackpad or a Magic Mouse, says points, its momentum
    // included, since that comes as events; a notched wheel says lines,
    // and the event's point delta is what macOS makes of them. Points
    // are the screen's pixels to a point times as many pixels; what is
    // less than a pixel waits for the next event.
    override func scrollWheel(with event: NSEvent) {
        let factor = window?.backingScaleFactor ?? 1
        var dy = event.scrollingDeltaY
        var dx = event.scrollingDeltaX
        if !event.hasPreciseScrollingDeltas, let cg = event.cgEvent {
            dy = Double(cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            dx = Double(cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        }
        wheelRest += dy * factor
        hwheelRest += dx * factor
        let pixels = wheelRest.rounded(.towardZero)
        let hpixels = hwheelRest.rounded(.towardZero)
        wheelRest -= pixels
        hwheelRest -= hpixels
        if pixels == 0 && hpixels == 0 { return }
        if pixels != 0 { record(EV_REL, REL_WHEEL, Int32(pixels)) }
        if hpixels != 0 { record(EV_REL, REL_HWHEEL, Int32(hpixels)) }
        syn()
    }
    func recordKey(_ key: GuestKey, ticket: UInt32 = 0) {
        record(PORT_KEY, key.code, key.value)
        for word in [ticket, key.logical, UInt32(key.text.count)] {
            withUnsafeBytes(of: word.littleEndian) { report.append(contentsOf: $0) }
        }
        report.append(contentsOf: key.text)
        report.append(contentsOf: repeatElement(UInt8(0), count: 32 - key.text.count))
    }

    func key(_ event: NSEvent, pasteIn window: NSWindow? = nil) {
        guard let key = keys.update(event, paste: window != nil) else { return }
        if key.value == 1 { sendModifiers(event.modifierFlags) }
        if event.type == .keyDown && composition.accepts {
            if hasMarkedText() || key.text.isEmpty { discardComposition(notify: true) }
            if !key.text.isEmpty { composition.remember(String(decoding: key.text, as: UTF8.self)) }
        }
        var ticket: UInt32 = 0
        if key.value == 1, let window, let clipboard { ticket = clipboard.arm(in: window) }
        recordKey(key, ticket: ticket)
        syn()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if clipboard != nil, let window, window.isKeyWindow, GuestKeys.isPaste(event) {
            key(event, pasteIn: window)
            return true
        }
        // Input methods can consume editing equivalents before keyDown.
        // A focused Garden field owns these commands even during composition.
        if composition.accepts, window?.isKeyWindow == true,
           event.modifierFlags.intersection([.command, .control, .option]) == .command,
           let shortcut = event.charactersIgnoringModifiers?.lowercased(),
           ["a", "c", "x", "z"].contains(shortcut) {
            key(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override var inputContext: NSTextInputContext? {
        composition.accepts ? super.inputContext : nil
    }
    func sendMark(_ record: [UInt8]?) {
        guard let record else { return }
        report.append(contentsOf: record)
        syn()
    }
    func discardComposition(notify: Bool) {
        let context = inputContext
        if notify { sendMark(composition.cancel()) }
        composition.reset()
        rejectedMark = false
        discarding = true
        context?.discardMarkedText()
        discarding = false
    }
    // Only the main thread touches AppKit. One fixed-size record is outstanding
    // on this reader, including when the window thread is busy.
    func readCaret(_ handle: FileHandle) {
        DispatchQueue.global(qos: .userInitiated).async {
            var bytes = [UInt8](repeating: 0, count: 24)
            var have = 0
            while true {
                let n = bytes.withUnsafeMutableBytes { read(handle.fileDescriptor, $0.baseAddress! + have, 24 - have) }
                if n == -1 && errno == EINTR { continue }
                if n <= 0 { return }
                have += n
                if have != 24 { continue }
                let words = bytes.withUnsafeBytes { buf in
                    (0..<6).map { UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
                }
                DispatchQueue.main.sync {
                    let rect = NSRect(x: CGFloat(Float(bitPattern: words[2])), y: CGFloat(Float(bitPattern: words[3])),
                                      width: CGFloat(Float(bitPattern: words[4])), height: CGFloat(Float(bitPattern: words[5])))
                    let valid = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy { $0.isFinite }
                        && rect.size.width >= 0 && rect.size.height >= 0
                    let field = valid && words[1] <= 3 ? words[1] : 0
                    let changed = words[0] != self.composition.generation || field != self.composition.field
                    if changed {
                        let old = self.inputContext
                        self.discardComposition(notify: false)
                        if let old, NSTextInputContext.current === old {
                            self.discarding = true
                            old.deactivate()
                            self.discarding = false
                        }
                    }
                    self.composition.generation = words[0]
                    self.composition.field = field
                    self.composition.caret = valid ? rect : .zero
                    // The native responder stays the same when the guest changes fields.
                    if changed && self.canCompose { self.inputContext?.activate() }
                    self.inputContext?.invalidateCharacterCoordinates()
                }
                have = 0
            }
        }
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        discardComposition(notify: true)
        return true
    }
    var canCompose: Bool {
        composition.accepts && !discarding && window?.isKeyWindow == true && window?.firstResponder === self
    }
    func hasMarkedText() -> Bool { !composition.mark.isEmpty }
    func markedRange() -> NSRange { composition.markedRange }
    func selectedRange() -> NSRange { composition.selectedRange }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        actualRange?.pointee = NativeComposition.missing
        return nil
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard composition.accepts, let window else {
            actualRange?.pointee = NativeComposition.missing
            return .zero
        }
        actualRange?.pointee = NSRange(location: NSMaxRange(selectedRange()), length: 0)
        let c = composition.caret
        let box = NSRect(x: bounds.minX + c.minX * bounds.width, y: bounds.maxY - c.maxY * bounds.height,
                         width: c.width * bounds.width, height: c.height * bounds.height)
        return window.convertToScreen(convert(box, to: nil))
    }
    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard canCompose else { return }
        imeAnswered = true
        guard let text = (value as? NSAttributedString)?.string ?? value as? String else { return }
        let range = selectedRange.location == NSNotFound ? NSRange(location: text.utf16.count, length: 0) : selectedRange
        let packet = composition.replace(text, selected: range, range: replacementRange, decide: false)
        rejectedMark = packet == nil && hasMarkedText()
        sendMark(packet)
    }
    func insertText(_ value: Any, replacementRange: NSRange) {
        guard canCompose else { return }
        let alreadyAnswered = imeAnswered
        imeAnswered = true
        guard let text = (value as? NSAttributedString)?.string ?? value as? String else { return }
        if let event = interpreting, !alreadyAnswered, !hasMarkedText(),
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           text.utf8.count <= 32, let chars = event.characters, text.utf8.elementsEqual(chars.utf8) {
            key(event)
            return
        }
        let packet = composition.replace(text, selected: NSRange(location: text.utf16.count, length: 0),
                                         range: replacementRange, decide: true)
        rejectedMark = packet == nil && hasMarkedText()
        sendMark(packet)
    }
    func unmarkText() {
        guard !discarding, hasMarkedText() else { return }
        // An unmark after an unrepresentable update cannot decide the old bytes.
        if rejectedMark { discardComposition(notify: true) }
        else { insertText(composition.mark, replacementRange: NativeComposition.missing) }
    }
    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) && hasMarkedText() {
            imeAnswered = true
            discardComposition(notify: true)
        } else if interpreting != nil {
            forwardCommand = true
        } else {
            super.doCommand(by: selector)
        }
    }
    override func keyDown(with event: NSEvent) {
        if !event.isARepeat { sendModifiers(event.modifierFlags) }
        if hasMarkedText(), event.charactersIgnoringModifiers == "\u{1b}" {
            discardComposition(notify: true)
            return
        }
        guard event.modifierFlags.intersection([.command, .control]).isEmpty, let context = inputContext else {
            key(event)
            return
        }
        imeAnswered = false
        forwardCommand = false
        interpreting = event
        let handled = context.handleEvent(event)
        interpreting = nil
        // Candidate navigation may consume a key without any text callback.
        if !imeAnswered && (!handled || forwardCommand) { key(event) }
    }
    override func keyUp(with event: NSEvent) { key(event) }
    override func flagsChanged(with event: NSEvent) {
        sendModifiers(event.modifierFlags, changed: event.keyCode)
    }
    func sendModifiers(_ flags: NSEvent.ModifierFlags, changed: UInt16? = nil) {
        for (code, down) in modifiers.update(flags, changed: changed) {
            record(EV_KEY, code, down ? 1 : 0)
            syn()
        }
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
        discardComposition(notify: true)
        hide(false) // the Mac's pointer is the person's again
        clipboard?.disarm()
        for key in keys.releaseAll() { recordKey(key) }
        for code in modifiers.releaseAll() {
            record(EV_KEY, code, 0)
        }
        if !report.isEmpty { syn() }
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
        if !started {
            started = true
            startVM()
        }
    }
    // macOS refuses while another fullscreen window is closing, as that of
    // a run that has just ended: asked again, a few times.
    // A foreground system has no gateway. Closing its only window
    // interrupts the CLI run. Standalone normally asks its gateway to halt.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if standalone == nil && !developmentProfile && !reportBoot { return true }
        shutDown()
        return false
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

// App Shortcuts can assign a key equivalent even when the item has none.
// Keep these actions in the menu so those keys reach the guest too.
final class MenuOnlyItem: NSMenuItem {
    override var userKeyEquivalent: String { "" }
}

func applicationMenu() -> NSMenu {
    let items = NSMenu()
    let item = items.addItem(
        withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    item.keyEquivalentModifierMask = [.control, .command]
    items.addItem(.separator())
    items.addItem(MenuOnlyItem(title: "Hide Garden", action: #selector(NSApplication.hide(_:)), keyEquivalent: ""))
    items.addItem(MenuOnlyItem(
        title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: ""))
    items.addItem(.separator())
    items.addItem(MenuOnlyItem(title: "Quit Garden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    let first = NSMenuItem()
    first.submenu = items
    let menu = NSMenu()
    menu.addItem(first)
    return menu
}

// Garden by itself is ended by asking the guest to halt: a HALT on the
// agent port, the record garden halt sends (PortBridge.halt), which the
// gateway passes to init and Bedrock ends the run on, its stores as a halt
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
    guard let bridge = agent else {
        // Like Ctrl-C, this is an interruption, never a successful guest exit.
        unlinkClone()
        standaloneExit(reportBoot ? 130 : 0)
    }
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

// Virtualization delivers its delegate calls on the VM queue. Window state,
// alerts and the end of a run belong to the main queue.
final class Delegate: NSObject, VZVirtualMachineDelegate, VZVirtioConsoleDeviceDelegate {
    func consoleDevice(_ consoleDevice: VZVirtioConsoleDevice, didOpen port: VZVirtioConsolePort) {
        if port.name == "garden-agent" { agent?.guestPort(open: true) }
        if port.name == "garden-cache-key" { compilerBoot?.provision() }
    }
    func consoleDevice(_ consoleDevice: VZVirtioConsoleDevice, didClose port: VZVirtioConsolePort) {
        if port.name == "garden-agent", let agent {
            agent.guestPort(open: false)
            port.attachment = agent.stream.attachment
        }
        if port.name == "garden-clipboard" { clipboard?.reset() }
    }

    func guestDidStop(_ vm: VZVirtualMachine) {
        runLock.withLock { guestRuns = false }
        DispatchQueue.main.async { self.stopped() }
    }

    private func stopped() {
        consoleOutput.finish()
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
        // ended: Bedrock refused something or init is gone. The person has no
        // terminal, and the next start begins the console anew.
        if standalone != nil && CommandLine.arguments.count == 1 && !shuttingDown && !(agent?.haltWasAsked ?? false) { standaloneStopped() }
        standaloneExit(0) // exit, and by itself the pid file with it
    }
    func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) {
        runLock.withLock { guestRuns = false }
        DispatchQueue.main.async {
            fail("the VM stopped with an error: \(error.localizedDescription)", status: 2)
        }
    }
}
let delegate = Delegate()
let vmQueue = DispatchQueue(label: "garden.vzrun.vm")
let vm = vmQueue.sync {
    let machine = VZVirtualMachine(configuration: config, queue: vmQueue)
    if agent != nil || clipboard != nil {
        (machine.consoleDevices.first as? VZVirtioConsoleDevice)?.delegate = delegate
    }
    machine.delegate = delegate
    return machine
}
// The VM's start: at once, or with fullscreen=1 when the window is
// fullscreen (WindowDelegate), so that nothing of the run is shown in the
// window or in the change from it.
func startVM() {
    if let owner = bootParentWatch, pid_t(owner.handle) != getppid() {
        unlinkClone()
        standaloneExit(1)
    }
    runLock.withLock { guestRuns = true }
    vmQueue.async {
        vm.start(completionHandler: didStart)
    }
    if let seconds = pauseSeconds {
        // The guest's counter stops while the VM is paused, as it does while
        // the Mac sleeps, and its wall clock is behind by the pause from then
        // on; the notice at the resume is the one a wake sends (time.swift).
        vmQueue.asyncAfter(deadline: .now() + 3) {
            vm.pause { result in
                if case .failure(let error) = result {
                    DispatchQueue.main.async { fail("pause=: \(error.localizedDescription)") }
                }
            }
        }
        vmQueue.asyncAfter(deadline: .now() + 3 + seconds) {
            vm.resume { result in
                if case .failure(let error) = result {
                    DispatchQueue.main.async { fail("pause=: \(error.localizedDescription)") }
                    return
                }
                timePort.notice()
            }
        }
    }
}

func didStart(_ result: Result<Void, Error>) {
    let start = DispatchTime.now()
    unlinkClone() // the VM holds the file, or the start failed
    if case .failure(let error) = result {
        runLock.withLock { guestRuns = false }
        DispatchQueue.global().async { fail("cannot start the VM: \(error.localizedDescription)") }
        return
    }
    // Bedrock may ask for its ring back before AppKit has a surface.
    gpuPort?.start()
    // The guest's time to bring Bedrock up (startSeconds), which a pause=
    // takes its seconds out of: those are added.
    let limit = startSeconds + (pauseSeconds ?? 0)
    DispatchQueue.global().asyncAfter(deadline: start + limit) {
        if !timePort.hasAsked() && runLock.withLock({ guestRuns }) {
            // By itself the reader is a person at an alert, who has
            // no docs/vzrun.md: what to do is said in its place.
            fail(
                "Bedrock has not asked for the time \(String(format: "%g", limit)) s after the VM started: the guest stalled before Bedrock was up, and the run is ended"
                    + (standalone != nil ? ". Open Garden again" : " (docs/vzrun.md 8)"),
                status: 3)
        }
    }
}

// Ordinary runs are timed from the VM start request. Fullscreen runs share
// one deadline for entering fullscreen and running, starting at window setup.
func armRunTimeout() {
    // Only headless tests have a default run limit. Even an untimed
    // fullscreen run has a deadline for entering fullscreen.
    let timedRun = timeoutSeconds != nil || (displaySize == nil && agentPath == nil && !reportBoot)
    if !fullscreen && !timedRun { return }
    let seconds = timeoutSeconds ?? 120
    let queue = fullscreen ? DispatchQueue.main : DispatchQueue.global()
    queue.asyncAfter(deadline: .now() + .seconds(Int(seconds))) {
        if fullscreen && !windowDelegate.started {
            fail("fullscreen=1: the window is not fullscreen after \(seconds) s, and the VM was not started")
        }
        if timedRun && runLock.withLock({ guestRuns }) {
            fail("the guest is still running after \(seconds) s", status: 3)
        }
    }
}

// Bedrock gives its first clock request one second, even if AppKit is still starting.
timePort.startReader()
if !fullscreen {
    startVM()
    armRunTimeout()
}
// The first call of shared makes the one application, of this class.
let app = Application.shared
// In the Dock only with a window. With background=1 the application may
// not be activated while it launches: macOS activates a program that the
// application in front started, as run.sh from a terminal there does,
// whatever the program asks for, and a window that was to stay behind
// then has the keyboard. An accessory is activated all the same; one
// that is prohibited is not, and it becomes a regular application once
// the launch is over (below).
app.setActivationPolicy(displaySize == nil || background ? .prohibited : .regular)
timePort.observeClockChanges()

// The window's surface, when there is a window: the layer
// and the view that shows it are made here, before the ring is served,
// since Dawn speaks to the view from the ring's thread: when a stream
// took the surface and when it is free again, when a drawable is wanted
// and when one was presented. The view is put in the window below.
let screenHz = NSScreen.main?.maximumFramesPerSecond ?? 60
if let size = displaySize {
    let layer = SurfaceLayer()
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
        UInt32(1_000_000_000 / screenHz), SurfaceView.headroom(of: NSScreen.main),
        { taken in DispatchQueue.main.async { surfaceView?.taken(taken != 0) } },
        { surfaceView?.wanted.signal() })
}
if wgpuNull { garden_gpu_null() }
gpuPort?.didConfigureBackend()
if fullscreen { armRunTimeout() }
if let size = displaySize {
    // A window with the surface's view and, over it, the event view,
    // each over all of the window whatever its size: the surface is the
    // window's size, and the stream that has it is told when that has
    // changed and settled (SurfaceView.measured), and the pointer is where
    // that stream draws it. The application's run loop in place of the
    // plain queue: the main queue is served either way, so the delegate
    // and the fullscreen timeout still fire.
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
    events.readCaret(caretPipe!.fileHandleForReading)
    // AppKit puts moves of the pointer that wait together, as when the
    // main thread is busy, and a guest that draws the pointer shows it
    // only as often as it is told: that is off. With it off the reports
    // came at the screen's rate, 117 to 120 a second; what it would be
    // with it on was not counted.
    NSEvent.isMouseCoalescingEnabled = false
    // Resizable: the surface is the window's size, whatever that becomes,
    // fullscreen as well.
    #if GARDEN_CLIPBOARD_TEST
    typealias Window = ClipboardTestWindow
    #else
    typealias Window = NSWindow
    #endif
    let window = Window(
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
    app.mainMenu = applicationMenu()
    if standalone != nil || developmentProfile || reportBoot { app.delegate = terminator }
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
    #if GARDEN_CLIPBOARD_TEST
    testClipboardKeyboard(window)
    #endif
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
