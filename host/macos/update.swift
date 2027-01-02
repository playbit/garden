// host/macos/update.swift: the person's disk brought to this Garden.app's root
// (docs/vzrun.md 9, "Another version on the same profile"). An update and the
// return to an earlier app are the same step: whichever app is opened makes
// its own root current.
//
// All of it happens on an APFS clone, in <profile>/update.<pid>, which is a
// profile of its own while it lasts. The bundled garden stages the root there,
// boots it and looks at what the person would see (host/macos/cli/update.swift).
// Only a clone that passed takes the disk's place, so the disk is not written
// before that and an update that fails or is cut short leaves it as it was.
import AppKit
import Foundation

struct UpdateError: Error { let message: String }

private func updateCheck(_ ok: Bool, _ what: String) throws {
    if !ok { throw UpdateError(message: "\(what): \(String(cString: strerror(errno)))") }
}

final class DiskUpdate {
    private let home: String, want: String, scratch: String
    private let trial = Process()
    private let lock = NSLock()
    private var canceled = false

    init(home: String, want: String) {
        self.home = home
        self.want = want
        scratch = home + "/update.\(getpid())"
    }

    // The clone made, staged and tried. It has the profile's build key, without
    // which its cached programs are another installation's. The device secret
    // stays with the profile: the trial's vault is locked.
    func prepare() throws {
        discard()
        try updateCheck(mkdir(scratch, 0o700) == 0, "cannot make \(scratch)")
        try updateCheck(clonefile(home + "/disk.img", scratch + "/disk.img", 0) == 0, "cannot clone \(home)/disk.img")
        if clonefile(home + "/build-cache.key", scratch + "/build-cache.key", 0) != 0 {
            try updateCheck(errno == ENOENT, "cannot clone \(home)/build-cache.key")
        }
        do { try (want + "\n").write(toFile: scratch + "/disk.version", atomically: true, encoding: .utf8) }
        catch { throw UpdateError(message: "cannot write \(scratch)/disk.version: \(error.localizedDescription)") }
        trial.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/garden")
        trial.arguments = ["try-update"]
        trial.environment = ProcessInfo.processInfo.environment.merging(["GARDEN_PROFILE": scratch]) { _, new in new }
        let says = Pipe()
        trial.standardError = says
        do {
            try lock.withLock {
                if canceled { throw UpdateError(message: "canceled") }
                try trial.run()
            }
        } catch let error as UpdateError { throw error }
        catch { throw UpdateError(message: "cannot start the bundled garden: \(error.localizedDescription)") }
        let said = String(decoding: says.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        trial.waitUntilExit()
        FileHandle.standardError.write(Data(said.utf8))
        // Kept for whoever asks why, past the scratch directory and the next start.
        rename(scratch + "/garden.console", home + "/update.console")
        if trial.terminationReason != .exit || trial.terminationStatus != 0 {
            let why = said.replacingOccurrences(of: "garden: ", with: "", options: .anchored).trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError(message: why.isEmpty ? "the trial ended early" : why)
        }
    }

    func cancel() {
        lock.withLock {
            canceled = true
            if trial.isRunning { trial.terminate() }
        }
    }

    // The clone in the disk's place. Between the two renames the profile has no
    // version, which no app takes for its own: a start cut short here leaves a
    // whole disk, the old or the new, and the next start does this again.
    func commit() throws {
        try updateCheck(unlink(home + "/disk.version") == 0 || errno == ENOENT, "cannot remove \(home)/disk.version")
        if access(home + "/build-cache.key", F_OK) != 0 { rename(scratch + "/build-cache.key", home + "/build-cache.key") }
        try updateCheck(rename(scratch + "/disk.img", home + "/disk.img") == 0, "cannot put the updated disk at \(home)/disk.img")
        try updateCheck(rename(scratch + "/disk.version", home + "/disk.version") == 0, "cannot write \(home)/disk.version")
        discard()
    }

    func discard() { try? FileManager.default.removeItem(atPath: scratch) }
}

// A commit that stops halfway left a whole disk, which the next start updates.
private func finish(_ update: DiskUpdate) {
    do { try update.commit() } catch {
        update.discard()
        standaloneFail("Your work is on the disk, but the update did not finish. Open Garden again to finish it. \((error as? UpdateError)?.message ?? "\(error)")")
    }
}

// The same without a dialog, for a test: GardenVM --update.
func updateDiskHeadless(home: String, want: String) {
    let update = DiskUpdate(home: home, want: want)
    do { try update.prepare() } catch {
        update.discard()
        standaloneFail("the disk was not updated, and is as it was: \((error as? UpdateError)?.message ?? "\(error)")")
    }
    finish(update)
}

// The person's word first, then the update behind a dialog that can cancel it.
// Returns why it failed, or nil when the disk is this app's.
func updateDisk(home: String, have: String?, want: String) -> String? {
    FileHandle.standardError.write(
        "vzrun: \(home)/disk.img is of version \(have ?? "unknown") and this Garden runs \(want): waiting for the person's word at a dialog\n"
            .data(using: .utf8)!)
    // The first call of shared makes the process's one application, of the
    // class it is called on. NSAlert() calls NSApplication's when there is
    // none, and the run that follows needs Application's sendEvent (main.swift).
    Application.shared.setActivationPolicy(.regular)
    let ask = NSAlert()
    ask.messageText = "Use your work with this version of Garden?"
    ask.informativeText =
        "Your disk was last used with version \(shortVersion(have)). This is version \(shortVersion(want)).\n\n"
        + "Garden first tries this version on a copy. Your disk changes only if that works. "
        + "Keep the other app. If it can do this too, opening it brings you back with your newer work, "
        + "unless this version stored something it cannot read. "
        + "If you run a desktop you built yourself, choose it again afterwards."
    ask.addButton(withTitle: "Continue")
    ask.addButton(withTitle: "Quit")
    Application.shared.activate(ignoringOtherApps: true)
    if ask.runModal() != .alertFirstButtonReturn { standaloneExit(0) }

    let update = DiskUpdate(home: home, want: want)
    let progress = NSAlert()
    progress.messageText = "Trying this version on a copy of your disk…"
    progress.informativeText = "This usually takes less than a minute."
    let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 230, height: 20))
    bar.isIndeterminate = true
    bar.startAnimation(nil)
    progress.accessoryView = bar
    progress.addButton(withTitle: "Cancel")
    var problem: String?
    let done = NSApplication.ModalResponse(rawValue: 1)
    DispatchQueue.global().async {
        var failed: String?
        do { try update.prepare() } catch { failed = (error as? UpdateError)?.message ?? "\(error)" }
        RunLoop.main.perform(inModes: [.modalPanel]) {
            problem = failed
            NSApp.stopModal(withCode: done)
        }
    }
    if progress.runModal() != done {
        update.cancel()
        update.discard()
        standaloneExit(0)
    }
    progress.window.orderOut(nil)
    if problem == nil { finish(update) } else { update.discard() }
    return problem
}
