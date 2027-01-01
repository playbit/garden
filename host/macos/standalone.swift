// host/macos/standalone.swift: Garden.app by itself (docs/vzrun.md 9). A
// Garden.app that host/macos/package.sh made holds, beside its programs,
// what vzrun is otherwise given by a repository: in Contents/Resources the
// kernel (Image), the loader and source bootstrap (initramfs.cpio), the first disk
// (disk.tar.xz, a tar of one sparse file, disk.img, a store with a root in
// its boot space) and that disk's version (disk.version). Started with no
// arguments, as a double click starts it, vzrun in such a bundle boots the
// person's disk in a window. The disk and the run's files are the
// profile, a directory: the one GARDEN_PROFILE names in the environment, for
// a test, or the one the signed bundle names, or ~/.garden:
//
//   disk.img        the disk, unpacked from the bundle's when there is none
//   disk.version    the version of the app that unpacked it
//   garden.console  the console, new at every start
//   garden.sock     the agent port's socket, which garden connects to
//   garden.pid      the process, while it runs
//   garden.lock     locked by that process for as long as it lives
//
// A profile is one vzrun's at a time, from its first look at the disk to
// its end: a record lock of fcntl's on garden.lock, which the kernel
// drops when the process ends, however it ends, and which garden asks
// about without taking it (host/macos/cli/port.swift, alive). The pid
// file alone would not do: it outlives a vzrun that was killed, its
// number may be another process's by then, and a vzrun that waits for
// the person at a dialog has not come to its arguments, where pid= is
// written.
//
// A disk is the app's to boot when its version is the bundle's. The
// version is the hash of the root the bundle's disk holds (package.sh):
// its Bedrock, its init and the binaries of its roles. A disk an earlier app
// unpacked holds that app's, and nothing brings a disk's root to a newer
// one yet, so what an app brings, its kernel, its loader, vzrun, garden,
// lang and the SDK, is only known to go with the root it was made beside,
// and a person has the app's system only on the app's disk. A disk of
// another version is not touched without the person's word: a dialog
// offers to quit, or to set it aside under another name and unpack the
// bundle's.
import AppKit
import Foundation

// The kernel's words: run.sh's, which says what each is for. No share and
// no binary: Bedrock boots the root the disk's boot space holds as current.
let standaloneLine = "console=hvc0 driver_async_probe=virtio-pci"

// What cannot go on, said where a person who double-clicked sees it: they
// have no terminal, and the console is a file they have not been told of.
// On the main thread, which is where an alert may run: a failure on
// another thread, the bridge's or a port's, waits for it there.
func standaloneAlert(_ title: String, _ message: String) {
    let show = {
        // Before NSAlert, which would make a plain NSApplication (replaceDisk).
        Application.shared.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Quit")
        Application.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    if Thread.isMainThread { show() } else { DispatchQueue.main.sync(execute: show) }
}

// What the alert for a run the guest ended quotes of its console: its
// last thirteen lines, without what stands in the way of reading them.
//
// A run that Bedrock ends in order, at a halt, at init's end or when its cells
// have all ended, ends in Bedrock's counts of the run, a dozen lines or more,
// and then Bedrock's last word. The counts end with the count of objects,
// always (bedrock/main.c, reports), and are Bedrock's and of no cell: the lines
// that are so and end at the last line of that count are taken out. A
// line of Bedrock's own directly before its counts goes with
// them. Only the last counts in the console are taken out: after a
// restart those are the last life's, with an earlier life's far above
// unless the last life was a few lines, or the earlier life's when the
// last printed none. A line that is not Bedrock's among the counts keeps
// those above it. A console with no count of objects, as of a run that
// Bedrock ends in words of its own for why, has no counts taken out. The
// registers of a fault record, indented lines of names and their values,
// are left out of any.
//
// What is left ends in Bedrock's last word, with before it what the cells and
// Bedrock said as the run ended, in their order and whatever their form: the
// failure that ended the run with what followed from it, and what was
// printed before it when that is less. The lines are quoted, not judged:
// nothing here knows which of them is the cause, and when more followed
// from it than fit, the cause is further up in the file.
let consoleQuoted = 13
func consoleEnd(_ lines: [Substring]) -> [Substring] {
    var end = lines
    if let objects = lines.lastIndex(where: { $0.hasPrefix("bedrock: objects: ") }) {
        var counts = objects // where Bedrock's counts begin
        while counts > 0 && lines[counts - 1].hasPrefix("bedrock: ") && !lines[counts - 1].hasPrefix("bedrock: cell ") {
            counts -= 1
        }
        end.removeSubrange(counts...objects)
    }
    return Array(end.filter { !($0.hasPrefix(" ") && ($0.contains("=0x") || $0.contains("=?"))) }.suffix(consoleQuoted))
}

// A run the guest ended that nobody asked to end (main.swift, Delegate):
// the system does that when something in it fails, and the alert says so,
// with the end of the console (consoleEnd), or that it has no line to
// quote. Either names the file, which holds the whole console and
// vzrun's own lines until the next start replaces it. The bytes are read
// as they are: a cell may have printed what is no UTF-8.
//
// vzrun's lines are taken out first, each from its "vzrun: " to the end
// of its line, wherever it begins. The file has two writers: vzrun, a
// whole line at a write, and the console thread, which copies the guest's
// byte stream from the socket. As a run ends both have much
// to say, the one of the stream that closed and the other its counts, so
// a line of vzrun's lands inside a line of Bedrock's, and taken out by where
// it begins and ends, it leaves Bedrock's line whole. No cell and no Bedrock
// prints "vzrun: ".
//
// A line is quoted to its 120th character: thirteen lines of 200 made an
// alert taller than a laptop's screen.
//
// The run is over, so the profile is given up before the alert waits for
// the person: a garden that asks sees no Garden running, and can start
// one. Said whoever gave the profile up: a thread that failed as the
// guest stopped may have been first.
func standaloneStopped() {
    guard let home = standaloneHome else { return }
    let file = home + "/garden.console"
    let bytes = FileManager.default.contents(atPath: file) ?? Data()
    let guest = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        .replacingOccurrences(of: "vzrun: [^\n]*(\n|$)", with: "", options: .regularExpression)
    let end = consoleEnd(guest.split(separator: "\n")).map { String($0.prefix(120)) }.joined(separator: "\n")
    let says = end.isEmpty
        ? "Its console, \(file), has no line of the system's to quote, and is kept until Garden is started again."
        : "Its console ends:\n\n\(end)\n\nThe whole console is \(file), until Garden is started again."
    FileHandle.standardError.write("vzrun: the guest ended the run and nobody asked it to\n".data(using: .utf8)!)
    standaloneRelease()
    standaloneAlert(
        "Garden stopped unexpectedly",
        "Garden's system ended its run without being asked to, which it does when something in it fails. " + says)
}

// The same before vzrun has its arguments, and in the console's file when
// that is open already.
func standaloneFail(_ message: String) -> Never {
    FileHandle.standardError.write(("vzrun: " + message + "\n").data(using: .utf8)!)
    standaloneRelease() // no VM was started
    if CommandLine.arguments.count == 1 { standaloneAlert("Garden cannot start", message) }
    exit(1)
}

// The profile this process holds the lock of, once it does, and the lock's
// descriptor; its end, with which the pid file goes; and the giving up of
// the profile before that, by a process that is done with the disk and
// only waits for a person at an alert: the pid file and the socket's name
// removed, a connected garden told by its connection's end, and the lock
// dropped, after which the profile is not this process's to touch,
// another start's files among it. The console is one of them: this
// process's output goes nowhere from here, since the next start begins
// the file anew and a line written at this process's place in it would
// land in the middle of that start's.
// Once, whichever thread comes first: a port's thread may fail while the
// main one handles the guest's stop.
var standaloneHome: String? = nil // the profile's directory from the lock on, for what is said of it
var standaloneProfile: String? = nil // the same while this process holds it
var standaloneLock: Int32 = -1
let standaloneGuard = NSLock()
func standaloneRelease() {
    standaloneGuard.lock()
    defer { standaloneGuard.unlock() }
    guard let home = standaloneProfile else { return }
    unlink(home + "/garden.pid")
    unlink(home + "/garden.sock")
    agent?.end()
    let null = open("/dev/null", O_WRONLY)
    if null >= 0 {
        dup2(null, 1)
        dup2(null, 2)
        close(null)
    }
    close(standaloneLock)
    standaloneLock = -1
    standaloneProfile = nil
}
func standaloneExit(_ status: Int32) -> Never {
    compilerBoot?.stop()
    standaloneGuard.lock()
    if let home = standaloneProfile { unlink(home + "/garden.pid") }
    standaloneGuard.unlock()
    exit(status)
}

// The profile's lock, taken or the start refused: another vzrun has it,
// running or still at its dialog, which is what F_SETLK's EAGAIN and
// EACCES say; any other failure is the file's or the file system's, and is
// said as that. Then the pid file, at once, so that a garden boot that
// waits sees a process; and what the last holder left that is no longer
// true is removed, which only the lock's holder may do: the socket of a
// run that is over, which a garden would take for one that does not
// answer, and what an unpack that was cut short left behind.
func lockProfileDisk(_ home: String) {
    let path = home + "/garden.lock"
    let fd = open(path, O_RDWR | O_CREAT, 0o644)
    if fd < 0 { standaloneFail("cannot open \(path): \(String(cString: strerror(errno)))") }
    var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    if fcntl(fd, F_SETLK, &lock) != 0 {
        if errno == EAGAIN || errno == EACCES {
            standaloneFail("Garden is running already, or starting, on the profile \(home): one at a time")
        }
        standaloneFail("cannot lock \(path): \(String(cString: strerror(errno)))")
    }
    standaloneLock = fd // Hold through VM exit or standaloneRelease.
}

func lockProfile(_ home: String) {
    lockProfileDisk(home)
    standaloneHome = home
    standaloneProfile = home
    do {
        try "\(getpid())\n".write(toFile: home + "/garden.pid", atomically: true, encoding: .utf8)
    } catch {
        standaloneFail("cannot write \(home)/garden.pid: \(error.localizedDescription)")
    }
    unlink(home + "/garden.sock")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? [] where name.hasPrefix("unpack.") {
        try? FileManager.default.removeItem(atPath: home + "/" + name)
    }
}

// A version file's word, nil when there is no such file.
func diskVersion(_ path: String) -> String? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

// A version as a person is told it: a root's hash by its first twelve
// digits, which is the whole of a version from before it was a hash.
func shortVersion(_ version: String?) -> String {
    version.map { String($0.prefix(12)) } ?? "unknown"
}

// The profile's directory: GARDEN_PROFILE's, made whole from where this
// process was started, else the bundle's GardenProfile (host/macos/sign.sh),
// made whole from the home folder, or ~/.garden. A start from the Dock has no
// environment of the person's, so an app with a profile of its own carries its
// name. host/macos/cli/port.swift has the same.
func profileDirectory() -> String {
    if let home = standaloneHome { return home } // selected once when this standalone app locked its profile
    if let named = ProcessInfo.processInfo.environment["GARDEN_PROFILE"], !named.isEmpty {
        return URL(fileURLWithPath: named).standardizedFileURL.path
    }
    let named = Bundle.main.object(forInfoDictionaryKey: "GardenProfile") as? String
    return URL(fileURLWithPath: named ?? ".garden", relativeTo: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        .standardizedFileURL.path
}

// The bundle's disk into the profile: the tar unpacked beside its place by
// the Mac's tar, which reads xz and makes the file's holes again, then the
// version written and the file renamed into place, in that order: a start
// cut short leaves a version without a disk, which is unpacked again, and
// never a disk without its version.
func unpackDisk(resources: String, home: String, version: String) {
    let scratch = home + "/unpack.\(getpid())"
    try? FileManager.default.removeItem(atPath: scratch)
    do {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: false)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xJf", resources + "/disk.tar.xz", "-C", scratch]
        try tar.run()
        tar.waitUntilExit()
        if tar.terminationStatus != 0 { standaloneFail("tar could not unpack the disk in \(resources): status \(tar.terminationStatus)") }
        try (version + "\n").write(toFile: home + "/disk.version", atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(atPath: scratch + "/disk.img", toPath: home + "/disk.img")
        try FileManager.default.removeItem(atPath: scratch)
    } catch {
        standaloneFail("cannot unpack the disk into \(home): \(error.localizedDescription)")
    }
}

// The person's word on a disk of another version: quit, the default, which
// leaves the disk as it is, or the disk and its version set aside under a
// name with the time in it, for the bundle's to be unpacked. The console
// says that the start waits, for a garden boot that waits for it.
func replaceDisk(home: String, have: String?, want: String) {
    FileHandle.standardError.write(
        "vzrun: \(home)/disk.img is of version \(have ?? "unknown") and this Garden runs \(want): waiting for the person's word at a dialog\n"
            .data(using: .utf8)!)
    // The first call of shared makes the process's one application, of the
    // class it is called on. NSAlert() calls NSApplication's when there is
    // none, and the run that follows a replaced disk needs Application's
    // sendEvent (main.swift).
    Application.shared.setActivationPolicy(.regular)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "This disk is from another version of Garden"
    alert.informativeText =
        "\(home)/disk.img is of version \(shortVersion(have)), and this Garden runs version \(shortVersion(want)). "
        + "Quit to leave it as it is, or back it up under another name beside it and start with a new disk."
    alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "Backup & Replace")
    Application.shared.activate(ignoringOtherApps: true)
    if alert.runModal() != .alertSecondButtonReturn { standaloneExit(0) }
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "yyyyMMdd-HHmmss"
    let aside = home + "/disk-backup-" + stamp.string(from: Date())
    do {
        try FileManager.default.moveItem(atPath: home + "/disk.img", toPath: aside + ".img")
        if have != nil { try FileManager.default.moveItem(atPath: home + "/disk.version", toPath: aside + ".version") }
    } catch {
        standaloneFail("cannot set \(home)/disk.img aside as \(aside).img: \(error.localizedDescription)")
    }
}

// vzrun's arguments for a start with none, or nil in a bundle that holds no
// disk, which is a repository's and is given its arguments. Before it
// returns: the profile is there and this process's, the console's file is
// this process's output, and disk.img is a disk of the bundle's version.
// The console as soon as the profile is this process's: what a start says
// before it has a disk, tar's lines among it, is this start's to read, by
// a garden boot that waits for it too. A start that fails before that,
// with no profile or no lock, has no console: its alert says why, and the
// file is the last run's still.
func standaloneArguments() -> (arguments: [String], vaultAccount: String?, unlock: Bool)? {
    let args = CommandLine.arguments
    let selecting = args.count >= 3 && args[1] == "--boot-source"
    let preparing = args.count == 3 && args[1] == "--prepare-source"
    guard args.count == 1 || selecting || preparing else { return nil }
    guard let resources = Bundle.main.resourcePath, FileManager.default.fileExists(atPath: resources + "/disk.tar.xz") else {
        return nil
    }
    let requested = URL(fileURLWithPath: profileDirectory(), isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: requested, withIntermediateDirectories: true)
    } catch {
        standaloneFail("cannot make \(requested.path): \(error.localizedDescription)")
    }
    // Resolve a profile symlink once. Its target can change during launch.
    let directory = requested.resolvingSymlinksInPath()
    let home = directory.path
    let reservation: Int32
    do { reservation = try reserveProfileBoot(home, selecting || preparing ? .child : .ordinary) }
    catch { standaloneFail("cannot reserve profile \(home) for boot: \(error.localizedDescription)") }
    defer { close(reservation) }
    lockProfile(home)
    let ids = try? directory.resourceValues(forKeys: [.fileIdentifierKey, .volumeUUIDStringKey,
                                                      .volumeSupportsPersistentIDsKey])
    let vaultAccount: String?
    if ids?.volumeSupportsPersistentIDs == true, let volume = ids?.volumeUUIDString, let inode = ids?.fileIdentifier {
        vaultAccount = "\(volume)/\(inode)"
    } else {
        vaultAccount = nil
    }
    // The console: the guest's and vzrun's own lines, where garden console
    // and the person find them, since a double click gives a process no
    // terminal.
    if !selecting {
        let console = open(home + "/garden.console", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        let null = open("/dev/null", O_RDONLY)
        if console < 0 || null < 0 || dup2(console, 1) < 0 || dup2(console, 2) < 0 || dup2(null, 0) < 0 {
            standaloneFail("cannot open \(home)/garden.console: \(String(cString: strerror(errno)))")
        }
        close(console)
        close(null)
    }
    guard let want = diskVersion(resources + "/disk.version"), !want.isEmpty else {
        standaloneFail("\(resources)/disk.version is missing or empty: this Garden.app is not whole")
    }
    if FileManager.default.fileExists(atPath: home + "/disk.img") {
        let have = diskVersion(home + "/disk.version")
        if have != want {
            if selecting || preparing { standaloneFail("profile disk version differs from the installed bootstrap") }
            replaceDisk(home: home, have: have, want: want)
            unpackDisk(resources: resources, home: home, version: want)
        }
    } else {
        unpackDisk(resources: resources, home: home, version: want)
    }
    let vm = [args[0], resources + "/Image", resources + "/initramfs.cpio"]
    let machine = ["2048", "4", "disk=" + home + "/disk.img", "pid=" + home + "/garden.pid"]
    if selecting {
        let hash = args[2]
        guard hash.utf8.count == 64 && hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            standaloneFail("expected a full lowercase source hash")
        }
        let graphics = args.dropFirst(3)
        guard graphics.allSatisfy({ $0 == "gpu=1" || $0 == "background=1" || $0.hasPrefix("display=") }) else {
            standaloneFail("invalid source display options")
        }
        return (vm + [standaloneLine + " system=" + hash] + machine + graphics, nil, false)
    }
    if preparing {
        // Only these embedded binaries can receive this profile's device
        // secret. The selected G root receives its G4 readiness grant.
        var roles = " gateway=0 source=1"
        var apps = ["gateway.g.bin", "source.bin"]
        var devices = ["agent=" + home + "/garden.sock"]
        switch args[2] {
        case "local", "direct":
            roles += " fs=2"
            apps.append("fs.g.bin")
            if args[2] == "direct" {
                roles += " peer=1"
                devices.append("peer=" + home + "/garden.peer.sock")
            }
        case "ap":
            roles += " quic=2 gardenap=3 vault=4 fs=5"
            apps += ["quicprovider.g.bin", "gardenap.g.bin", "vault.g.bin", "fs.g.bin"]
            devices.append("network=1")
        default: standaloneFail("unknown source preparation transport")
        }
        let line = standaloneLine + roles + " first=\(apps.count) -- "
            + (apps + ["init.bin"]).map { "/garden/_build/apps/" + $0 }.joined(separator: " ")
        return (vm + [line] + machine + devices, vaultAccount, args[2] == "ap")
    }
    return (vm + [standaloneLine] + machine + ["network=1", "display=1", "gpu=1",
            "agent=" + home + "/garden.sock", "service=1"], vaultAccount, true)
}
