// host/macos/cli/mcp.swift: garden mcp, the Model Context Protocol over stdio
// (docs/m6.md 7): JSON-RPC 2.0, one message per line, Foundation's JSON and
// nothing else. The subcommands are tools, each with an instance, and the
// one-app build is one without; the console's tail and the
// compositor's tree are resources; a cell's end is a logging notification.
// MCP's schemas and its protocol version live in this file and nowhere in
// Garden (docs/m6.md decision 1).
//
// One thread. The loop polls stdin and the connection held to every
// instance it has spoken to: a line on stdin is a request, served whole
// before the next, and a record on a connection between requests is an
// EXITED, or the connection's end. vzrun takes one connection at a time,
// so a subcommand run beside a serving garden mcp waits until it exits.
// The server ends when its client closes stdin or the host sends SIGTERM,
// SIGHUP or SIGINT, and the instances it booted end with it, halted as
// garden_halt would: an agent's instances go with the agent. An instance
// the person booted with garden boot and the agent only drove stays up.
import Foundation

let MCP_PROTOCOL_VERSION = "2025-06-18"

struct RPCError: Error {
    let code: Int
    let message: String
    init(_ code: Int, _ message: String) {
        self.code = code
        self.message = message
    }
}

var held: [String: Connection] = [:] // by the instance's name
var booted: Set<String> = [] // the instances this server booted: halted when it ends
var ending: sig_atomic_t = 0 // set by the host's signal; the loop ends the server
let logLevels = ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]
var minimumLevel = "debug"

// ---- Output ----------------------------------------------------------------

func emit(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes, .sortedKeys]) else {
        FileHandle.standardError.write("garden: a message that is not JSON\n".data(using: .utf8)!)
        return
    }
    let bytes = [UInt8](data) + [10]
    var done = 0
    while done < bytes.count {
        let n = bytes.withUnsafeBytes { write(1, $0.baseAddress! + done, bytes.count - done) }
        if n <= 0 { exit(0) } // the client is gone
        done += n
    }
}

func reply(_ id: Any, _ result: [String: Any]) {
    emit(["jsonrpc": "2.0", "id": id, "result": result])
}

func replyError(_ id: Any?, _ code: Int, _ message: String) {
    emit(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
}

func notify(_ method: String, _ params: [String: Any]) {
    emit(["jsonrpc": "2.0", "method": method, "params": params])
}

// A logging notification, when the client's level lets it through.
func log(_ level: String, _ data: [String: Any]) {
    if logLevels.firstIndex(of: level)! < logLevels.firstIndex(of: minimumLevel)! { return }
    notify("notifications/message", ["level": level, "logger": "garden", "data": data])
}

func noteExited(_ instance: Instance, _ x: Exited) {
    let level = x.fault ? "error" : x.code == 0 || x.code == EXIT_STOPPED ? "info" : "warning"
    log(level, ["instance": instance.name, "cell": Int(x.cell), "name": x.name, "how": x.how, "code": Int(x.code),
                "fault": x.fault, "start": x.start, "text": "\(instance.name): " + x.line])
}

// ---- The connections ---------------------------------------------------------

func connection(_ name: String) throws -> Connection {
    if let c = held[name] { return c }
    let c = try connect(try Instance(name))
    held[name] = c
    return c
}

func drop(_ name: String, _ why: String) {
    guard let c = held.removeValue(forKey: name) else { return }
    close(c.fd)
    log("warning", ["instance": name, "text": "\(name): \(why)"])
}

// A record on a held connection between requests: an EXITED, or the end.
func unsolicited(_ c: Connection) {
    var peek: UInt8 = 0
    if recv(c.fd, &peek, 1, MSG_PEEK) <= 0 {
        drop(c.instance.name, "the connection closed; vzrun ended?")
        return
    }
    do {
        guard let r = try recvRecord(c, timeoutMs: 2000) else {
            drop(c.instance.name, "an unfinished record on the connection")
            return
        }
        if r.type == AGENT_EXITED {
            noteExited(c.instance, try parseExited(r.payload))
        } else {
            log("warning", ["instance": c.instance.name, "text": "\(c.instance.name): a record of type \(r.type) unasked"])
        }
    } catch let e as Failure {
        drop(c.instance.name, e.message)
    } catch {}
}

// ---- The tools ---------------------------------------------------------------

struct Tool {
    let name: String
    let description: String
    let properties: [String: Any] // besides instance
    let required: [String]
    let readOnly: Bool
}

func prop(_ type: String, _ description: String) -> [String: Any] {
    return ["type": type, "description": description]
}

func strings(_ description: String) -> [String: Any] {
    return ["type": "array", "items": ["type": "string"], "description": description]
}

let instanceProperty = prop("string", "the instance, \"garden\" by default; another name is another vzrun, its own console and socket")

// What a path in a tool's arguments is read against: the repository, which
// garden enters at its start, or by itself the directory garden mcp was
// started in, since there is none (main.swift).
let pathsAre = standalone ? "relative to the directory garden mcp was started in, or whole" : "relative to the repository"

let tools: [Tool] = [
    Tool(name: "garden_boot",
         description: (standalone
                 ? "This Garden.app runs by itself: call this with no arguments, and the app is opened as a double click opens it, on the disk of its profile; binaries and options are refused. What follows is a repository's. "
                 : "")
             + "Boot an instance of Garden through vzrun and wait for its gateway's first pong. binaries are the cells, "
             + "by index from 0, as paths relative to the repository (_build/apps/<name>.bin or _build/tests/<name>.bin, built by make); gateway is "
             + "the index of the cell that serves this port, compositor the index of the one that holds the Display, gpu the "
             + "index of the GPU's cell, with which the compositor draws. The desktop: binaries "
             + "[\"_build/apps/compositor.g.bin\",\"_build/apps/gateway.bin\",\"_build/apps/gpu.bin\"], compositor 0, gateway 1, "
             + "gpu 2; garden "
             + "adds init, _build/apps/init.bin, as the last cell, which holds every root capability and wires the roles. The VM "
             + "is shown in a window on the Mac, in the foreground, for the person watching: background true leaves the "
             + "keyboard where it is, offscreen true runs without a window, for a run nobody watches. The result has the pid, "
             + "the boot's time and the console's tail. Instances share the store image, so run one at a time, unless incognito: "
             + "then the instance runs on a copy-on-write clone of the image that is thrown away with it, nothing it commits "
             + "reaches the image, and instances can run side by side; pair it with offscreen for a test. With no binaries "
             + "the instance boots the root that its boot space holds as current (garden_stage, garden_activate), or the one "
             + "system names; without gateway, compositor and gpu, which then come from the root.",
         properties: ["binaries": strings("the binaries, in cell order; none boots the boot space"),
                      "system": prop("string", "with no binaries: the root to boot, 64 hexadecimal digits, from whichever slot holds it"),
                      "gateway": prop("integer", "the cell that serves this port"),
                      "compositor": prop("integer", "the cell that holds the Display"),
                      "gpu": prop("integer", "the GPU's cell, _build/apps/gpu.bin, which a line with a compositor needs"),
                      "frames": prop("integer", "write the first n presented frames to _build/frames/<n>.png"),
                      "input": prop("string", "an input script, replayed from sv's start at its times"),
                      "offscreen": prop("boolean", "no window: the compositor's frames go to sv's Display, in memory; false by default"),
                      "background": prop("boolean", "the window without the keyboard: vzrun is not activated; false by default"),
                      "incognito": prop("boolean", "the store on a clone of _build/store.img that the run throws away; false by default")],
         required: [], readOnly: false),
    Tool(name: "garden_halt",
         description: "End an instance: HALT to its gateway, the VM powers off, vzrun exits. The result has the console's tail.",
         properties: [:], required: [], readOnly: false),
    Tool(name: "garden_apps",
         description: standalone
             ? "The apps at the head of main in the instance's source graph, one line each, from its app index: a constant of "
             + "App names each, the record (docs/source.md 11). The program, apps.<name>.main or tests.<name>.main, its name and "
             + "what it is, the record and its program's hash, and the binary garden_build writes for it under the profile, "
             + "with its size when it is built. Every app listed is a client of the compositor: garden_load it with client true. "
             + "Read this before writing an app: the one asked for may exist."
             : "The apps in the repository, one line each: the source (a program of the source tree src/ in the app "
             + "language, apps.<name>.main or tests.<name>.main, whose file is src/apps/<name>.g or src/tests/<name>.g; "
             + "apps/<name>.c or tests/<name>.c in C), what its header says it is, and its binary under _build/apps or "
             + "_build/tests with its size when it is built. Under apps are the cells the system runs and the apps people use, "
             + "under tests the tests, benchmarks and demos. An app whose "
             + "line calls it a client of the compositor has a GUI: garden_load it with client true. Read this before writing "
             + "an app: the one asked for may exist.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_instances",
         description: "Every instance with a pid file: whether its vzrun runs and whether its gateway answers a ping.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_input",
         description: "Live input to the instance, in the words of an input= script: \"move X Y\" puts the pointer at X,Y in display "
             + "pixels (the display is 1280x800), \"down left|middle|right\" and \"up ...\" press and release a button, "
             + "\"wheel DX DY\" with one of them nonzero is a wheel step, \"key CODE down|up|repeat\" a key by its Linux code "
             + "(30 is A). events go in one batch, in order, 64 at most; a click is [\"move 420 220\",\"down left\",\"up left\"]. "
             + "file instead replays a script, \"<ms> <event>\" per line, at its times. sv refuses a batch with a pointer "
             + "outside the display or a bad event, and takes none of it.",
         properties: ["events": strings("the events, in order"), "file": prop("string", "a script to replay, " + pathsAre)],
         required: [], readOnly: false),
    Tool(name: "garden_build",
         description: standalone
             ? "Build one program of the instance's source graph and nothing else: the tree at the head of main written into "
             + "the profile's src, then the program apps.<name>.main, the function main of the namespace apps.<name> and what it "
             + "reaches, built from it into the profile's _build/apps/<name>.g.bin, a test's tests.<name>.main into _build/tests, "
             + "with the bundle's lang and this Mac's LLVM, which a person installs with brew install llvm lld when the build says "
             + "it is missing. The result text names the binary; a build that failed is an error result with the compiler's and "
             + "the linker's lines. Then garden_load that binary: no reboot. Commit a change with garden_src first: the build "
             + "reads main's head."
             : "Build one app and nothing else: tools/build-app.sh, which writes _build/apps/<name>.bin from "
             + "apps/<name>.c, or <name>.g.bin from the program apps.<name>.main in the app language, which is the function "
             + "main of src/apps/<name>.g and what it reaches in src/, and a test's under _build/tests from tests/<name>.c "
             + "or tests.<name>.main the same way, with the whole build's flags and link, in a tenth "
             + "to a third of a second, touching no instance, nor sv, the initramfs, vzrun or garden: safe while instances "
             + "run and beside other builds of an app, of this one too. The result text names the binary; a build that failed is an error result "
             + "with the compiler's and the linker's lines. Then garden_load the binary, which is read from _build on "
             + "the Mac: no reboot. It builds nothing but the binary: not the compiler, not the cell runtime. When the "
             + "Makefile or a source under cell/, lib/ or lang/ changed since the whole build, make, it refuses and says "
             + "to run make, which is for work on Garden itself and builds every binary.",
         properties: ["app": prop("string", standalone ? "apps.<name>.main or tests.<name>.main, a program of the source graph"
                                  : "apps/<name>.c or tests/<name>.c, a C source relative to the repository, or "
                                  + "apps.<name>.main or tests.<name>.main, a program of src/")],
         required: ["app"], readOnly: false),
    Tool(name: "garden_load",
         description: "Start a cell from a binary without a reboot: a garden_push of the binary into the instance's binary cache and a "
             + "garden_start of its hash under the label /garden/<path>, so that a reloaded program finds the heap its earlier runs "
             + "made. client true makes it a client of the compositor, with a tile to draw in, and the result then also names the "
             + "first frame that drew it, so that garden_input and garden_tree after it see the cell. The result is the cell's index. "
             + "wait is seconds to wait for the cell's end, which is then in the result; otherwise the end comes later as a "
             + "notification. A loaded cell runs until it exits or garden_stop ends it; the test apps that end on their own are "
             + "named in the instructions. discard true is a development start, for a program whose persistent roots' types "
             + "changed in a way their stored values cannot be read by: each such root starts as its zero value. Damage still "
             + "ends the cell. A program with persistent roots is its store's one writer: a load of it while a cell of it still "
             + "runs under the same label is refused with -7, and the instance's console names that cell, which garden_stop ends "
             + "first.",
         properties: ["binary": prop("string", "the binary, " + pathsAre), "client": prop("boolean", "a client of the compositor; false by default"),
                      "discard": prop("boolean", "a development start: a persistent root whose stored value is of another form it cannot read is its zero value, with a warning in the log, where damage still ends the cell (docs/lang.md 3); false by default"),
                      "ram": prop("number", "the share of memory of the cell's slot in MiB, for the cell and the cells spawned under it, a multiple of 2: their RAM, the Memory objects they make and their capability tables together; the default, without it, is an eighth of the machine's memory, at which a program that runs away is ended and past which a Memory object is refused, so a program with a large stack or a large object needs it; the machine's memory is asked all the same"),
                      "wait": prop("number", "seconds to wait for the cell's end; 0 by default")],
         required: ["binary"], readOnly: false),
    Tool(name: "garden_push",
         description: "Put a binary into the instance's binary cache, which init keeps in its store across boots, named by the "
             + "SHA-256 of its bytes: the result is the hash, 64 hexadecimal digits, and whether it was stored or the cache held it "
             + "already. A binary of more than 1,048,560 bytes is refused.",
         properties: ["binary": prop("string", "the binary, " + pathsAre)], required: ["binary"], readOnly: false),
    Tool(name: "garden_start",
         description: "Start a cell from a binary in the cache by its hash, under a label: the label names the cell, its heap and its "
             + "default store, so that two starts under one label share them, but for a program with persistent roots, whose "
             + "start is refused with -7 while a cell under the label holds its store; it pins nothing, and a running cell keeps "
             + "its binary. "
             + "client true makes it a client of the compositor and the result names its first frame. A hash the cache does not hold "
             + "is refused, and so is a label with # or one a system cell runs under (init, the compositor, the gateway, the "
             + "replicator, the peer cell).",
         properties: ["hash": prop("string", "64 hexadecimal digits, from garden_push or garden_binaries"),
                      "label": prop("string", "the cell's name, 1 to 231 bytes"),
                      "client": prop("boolean", "a client of the compositor; false by default"),
                      "discard": prop("boolean", "a development start: a persistent root whose stored value is of another form it cannot read is its zero value, with a warning in the log, where damage still ends the cell (docs/lang.md 3); false by default"),
                      "ram": prop("number", "the share of memory of the cell's slot in MiB, for the cell and the cells spawned under it, a multiple of 2: their RAM, the Memory objects they make and their capability tables together; the default, without it, is an eighth of the machine's memory, at which a program that runs away is ended and past which a Memory object is refused, so a program with a large stack or a large object needs it; the machine's memory is asked all the same"),
                      "wait": prop("number", "seconds to wait for the cell's end; 0 by default")],
         required: ["hash", "label"], readOnly: false),
    Tool(name: "garden_binaries",
         description: "The binary cache: each binary's hash, size, the pins that name it and how many running cells were started from "
             + "it, then each pin's name and hash.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_pin",
         description: "Pin a hash under a name, 1 to 240 bytes, so that a collection keeps the binary; the hash need not be cached. "
             + "Pins are made only here, 64 at most; a binary no pin names and no cell runs is what a collection deletes.",
         properties: ["name": prop("string", "the pin's name"), "hash": prop("string", "64 hexadecimal digits")],
         required: ["name", "hash"], readOnly: false),
    Tool(name: "garden_unpin",
         description: "Delete a pin by its name; the binary stays until a collection finds nothing else keeps it.",
         properties: ["name": prop("string", "the pin's name")], required: ["name"], readOnly: false),
    Tool(name: "garden_collect",
         description: "Collect the binary cache: every binary that no pin names, no running cell was started from and no root of the boot space names is deleted and "
             + "the store compacted. The result is how many were deleted.",
         properties: [:], required: [], readOnly: false),
    Tool(name: "garden_stop",
         description: "Stop a cell by its index: it ends as if it had exited, and the compositor forgets its tile. The compositor and "
             + "the gateway cannot be stopped. The result says how it ended.",
         properties: ["cell": prop("integer", "the cell's index")], required: ["cell"], readOnly: false),
    Tool(name: "garden_stage",
         description: "Stage a root in the instance's boot space, its trial slot: the sv it requires, the init that wires it, and "
             + "the compositor, the gateway (required), the replicator, the source cell, the GPU cell and the home it starts, each a hash in "
             + "the binary cache or a binary path, pushed first; the compositor, _build/apps/compositor.g.bin, draws with the "
             + "GPU cell, _build/apps/gpu.bin, so a root with a compositor names both and one without the GPU cell is "
             + "refused; the home, _build/apps/home.g.bin, is the compositor's client that is on screen when nothing else is. "
             + "The result is the root's hash; the staged root runs only once "
             + "garden_try or garden_activate boots it.",
         properties: ["sv": prop("string", "the sv: _build/sv, or a hash"), "init": prop("string", "init: _build/apps/init.bin, or a hash"),
                      "compositor": prop("string", "the compositor's binary or hash"), "gateway": prop("string", "the gateway's binary or hash"),
                      "replicator": prop("string", "the replicator's binary or hash"),
                      "source": prop("string", "the source cell's binary or hash"),
                      "gpu": prop("string", "the GPU cell's binary or hash"),
                      "home": prop("string", "the home's binary or hash; it needs a compositor")],
         required: ["sv", "init", "gateway"], readOnly: false),
    Tool(name: "garden_src",
         description: "An operation on the instance's source graph, which its source cell holds (docs/source.md 6): lang graph's, "
             + "with the instance's graph in place of a store file. args are the words after the operation, as garden src "
             + "takes them: " + sourceForms.map { ($0.op + " " + $0.words).trimmingCharacters(in: .whitespaces) }.joined(separator: "; ")
             + ". A where is a session, a ref or a commit's 64 digits. text is the definitions a put or a replace brings. "
             + "import and export are the mirror (docs/source.md 7): import commits a directory's .g files to main through the "
             + "session mirror and exports main back into it; export writes the tree at where, main by default, into a "
             + "directory, with its commit in .base; apps lists the apps at a ref's head from its app index, a line an App "
             + "constant: its full name, its program's hash, its name and what it is (docs/source.md 11). "
             + "The result is the output, then the diagnostics, then the status: 0, 1 "
             + "when the language reports what is wrong, 2 for a refusal, which is an error result, and 3 for a merge "
             + "session made, whose conflicts wait to be resolved.",
         properties: ["operation": ["type": "string", "enum": sourceForms.map { $0.op }, "description": "the operation"],
                      "args": strings("the operation's words after it; a directory " + pathsAre),
                      "text": prop("string", "a put's or a replace's definitions, as a file of the namespace holds them")],
         required: ["operation"], readOnly: false),
    Tool(name: "garden_roots",
         description: "The instance's boot space: the roots in current, good and trial, each with its sv, init, line and attempts, and "
             + "which one the instance was booted from (none: a test run, booted from binaries).",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_try",
         description: "Boot a staged root beside the instance without changing it: a second instance, <instance>-try, incognito on a "
             + "clone of the instance's store image, booted from the boot space with system set to the root. End it with "
             + "garden_halt of <instance>-try.",
         properties: ["root": prop("string", "the root's hash"), "offscreen": prop("boolean", "no window; false by default"),
                      "background": prop("boolean", "the window without the keyboard; false by default")],
         required: ["root"], readOnly: false),
    Tool(name: "garden_activate",
         description: "Make a root current and restart the instance into it, without a reboot of the VM: its cells end, the store is "
             + "flushed, sv executes the root's sv, which starts the root's init. The result comes once the restarted instance "
             + "answers: the root then declared good, or, when it failed twice and the instance fell back to good's root, an "
             + "error naming both.",
         properties: ["root": prop("string", "the root's hash, from garden_stage or garden_roots")], required: ["root"], readOnly: false),
    Tool(name: "garden_good",
         description: "Declare the root the instance was booted from, current, good: the root a failed root falls back to.",
         properties: [:], required: [], readOnly: false),
    Tool(name: "garden_cells",
         description: "The cells: index, name, state (runnable, waiting, done, free), vCPU exits, what each holds (the Display and "
             + "the Input, the gateway, a client of the compositor) and the exit code of one that ended.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_caps",
         description: "A cell's capability table: each slot's kind (Memory, Channel, Space, Display, Input, System, Cell), rights, "
             + "object, size and, for a Channel, peer_object, the object of its other end: a capability whose object is that "
             + "one, in whichever cell's table, is to the other end; for a Cell, the cell it ends when dropped. Two "
             + "capabilities with one object, in any two tables, are to one thing, and holds is how many capabilities "
             + "name the object in all: every table's, those inside messages, and sv's own, one for every cell that runs "
             + "from a binary's Memory object.",
         properties: ["cell": prop("integer", "the cell's index")], required: ["cell"], readOnly: true),
    Tool(name: "garden_spaces",
         description: "The store's spaces: index, id, blocks, generation, the owner's id (none for a space sv made: a heap, a "
             + "default store, the boot space), whether it is new (made and not yet named by a commit) or being deleted, and, "
             + "while a capability names the space, its object and how many capabilities name it, in every cell's table and "
             + "inside messages. A cell holds the space when a slot of its table has that object (garden_caps).",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_tree",
         description: "What is on screen, as the compositor's scene of its last frame: the first thing to read, since it says what "
             + "is there and exactly where, a line a node, and a picture does not. A header line (the frame, the display's "
             + "size, tiles, clients, the pointer and the node under it, the focus, the grab, buttons, modifiers), then a line per "
             + "node in drawing order, indented by depth: cell/<cell>/node/<id>, its kind (group, rect, image, text), its origin on "
             + "the display, its size, the part the clip leaves visible, a rect's or text's color as aarrggbb, a text's string, "
             + "and its flags (animate, input, scroll). A node is as its client put it; the positions are the compositor's.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_screenshot",
         description: "The display as a picture, to look at: the frame the Display's holder presented last, or a rectangle of it; when the "
             + "compositor draws on the window's WebGPU surface, the picture of the desktop it takes when the scene comes to rest, "
             + "waited for half a second at most, so a desktop in motion, or whose window is minimized or covered, is the picture "
             + "of its last rest, which latest past frame says. What another cell draws on that surface is in no picture. "
             + "Use it when how something looks is the question, which garden_tree cannot say: layout by eye, a drawing, an "
             + "image's content, whether text is cut off. It is not for what garden_tree answers (what is there, where, a "
             + "text's string, a rect's colour and size), and a picture cannot be read to the pixel: for the exact colours and "
             + "sizes of a small part, find the part here and then take garden_pixels of it. With save, the picture is also "
             + "written to \(shots)/<save>.png at scale 1, for a tool that compares two pictures: a PNG of the display's "
             + "own values, 8 bits a channel, with no colour profile, so such a tool reads its bytes as they are.",
         properties: ["x": prop("integer", "the rectangle's left, in the display's pixels; with y, w and h, or none of the four for the whole display"),
                      "y": prop("integer", "its top"), "w": prop("integer", "its width"), "h": prop("integer", "its height"),
                      "scale": prop("integer", "each pixel as scale by scale pixels of the picture, 1 to 8, 1 by default, for a small "
                                    + "rectangle, which is easier to look at larger; the picture is then at most 2000 a side"),
                      "save": prop("string", "a name of letters, digits, \".\", \"_\" and \"-\": the picture is also written to "
                                   + "\(shots)/<save>.png, replacing a file of that name")],
         required: [], readOnly: false),
    Tool(name: "garden_pixels",
         description: "A small rectangle of the display as text, one character a pixel, with a legend of each character's colour "
             + "as RRGGBB: \"_\" is white, \"#\" black, a letter or digit each other colour. A row begins with its y; above the "
             + "rows a ruler marks every x that is a multiple of ten. Only for exact values that neither garden_tree nor a "
             + "picture gives: the pixels of what was drawn and is no node's own figure, such as an image's content, a "
             + "glyph, an edge where nodes overlap or a clip cuts, when a drawing is matched to a reference pixel for pixel. "
             + "A rect's colour and size are in garden_tree. It costs about a token a pixel, so it is refused beyond "
             + "\(textShotW) wide, \(textShotH) high or \(textShotPixels) pixels, and for more than \(textShotMarks.count) colours besides "
             + "white and black (a photograph, a gradient, smoothed text). Read garden_tree first, look with "
             + "garden_screenshot second, and take this of the part still in doubt.",
         properties: ["x": prop("integer", "the rectangle's left, in the display's pixels"), "y": prop("integer", "its top"),
                      "w": prop("integer", "its width"), "h": prop("integer", "its height")],
         required: ["x", "y", "w", "h"], readOnly: true),
    Tool(name: "garden_console",
         description: "The last lines of the instance's console, a file on the Mac: the kernel's, sv's and the cells' lines.",
         properties: ["lines": prop("integer", "how many lines; 50 by default")], required: [], readOnly: true),
]

func toolJSON(_ t: Tool) -> [String: Any] {
    var properties = t.properties
    if t.name != "garden_instances" && t.name != "garden_build" { properties["instance"] = instanceProperty }
    var schema: [String: Any] = ["type": "object", "properties": properties]
    if !t.required.isEmpty { schema["required"] = t.required }
    var out: [String: Any] = ["name": t.name, "description": t.description, "inputSchema": schema]
    if t.readOnly { out["annotations"] = ["readOnlyHint": true] }
    return out
}

// A tool's arguments, each checked for its type.
struct Arguments {
    let values: [String: Any]
    func string(_ key: String) throws -> String? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let s = v as? String else { throw RPCError(-32602, "\(key) is a string") }
        return s
    }
    func int(_ key: String) throws -> Int? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        if let s = v as? String, let n = Int(s) { return n }
        guard let n = v as? Int else { throw RPCError(-32602, "\(key) is an integer") }
        return n
    }
    func double(_ key: String) throws -> Double? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let n = v as? Double else { throw RPCError(-32602, "\(key) is a number") }
        return n
    }
    func bool(_ key: String) throws -> Bool? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let b = v as? Bool else { throw RPCError(-32602, "\(key) is a boolean") }
        return b
    }
    func strings(_ key: String) throws -> [String]? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let a = v as? [String] else { throw RPCError(-32602, "\(key) is an array of strings") }
        return a
    }
    var instance: String { get throws { try string("instance") ?? "garden" } }
}

// A load's or a start's ram: the share of memory in MiB, 0 for the default.
func ramMiB(_ a: Arguments) throws -> UInt32 {
    guard let n = try a.int("ram") else { return 0 }
    guard n > 0, n <= Int(UInt32.max), ramShareValid(UInt32(n)) else { throw RPCError(-32602, "ram: \(ramShareRule)") }
    return UInt32(n)
}

struct ToolResult {
    var lines: [String]
    var structured: [String: Any]? = nil
    var png: [UInt8]? = nil // a picture, after the text
    var isError = false // a result that is an error with its output, garden_src's status 2
}

// ---- The one-app build -------------------------------------------------------

// tools/build-app.sh <app>, the one-app build (AGENTS.md section 4), run as
// a child in the repository with its stdout and stderr on one pipe, in
// order. An app is its C source, apps/<name>.c or tests/<name>.c, or a
// program of the source tree, apps.<name>.main or tests.<name>.main: the
// script's words, and it is the script that
// says what is neither. It prints the path of the binary it wrote and, when
// it wrote none, why: what it has to say itself, or the compilers' and the
// linker's lines. A build that failed is a Failure whose message is those
// lines, so that they are the tool's error text; one that passed names the
// binary and its size.
//
// By itself (docs/vzrun.md 9) the profile stands in for the repository and
// the script is the bundle's SDK's: the source is <profile>/src, the tree
// at main's head in the instance's graph, which the mirror's export writes
// into a directory of its own first, put in place of the last build's
// whole, and the binary goes under
// <profile>/_build/apps or _build/tests, where a repository has it, so that
// it is loaded under a repository's name (port.swift, repoPath). A program
// only, since there is no C source. The export and the build that reads it
// do not overlap another's: the instance takes one connection at a time,
// which this server holds, and it runs one tool call at a time.
let buildApp = "tools/build-app.sh"
let sdkBuildApp = bundle + "/Contents/Resources/sdk/build-app.sh"

struct BuildResult {
    let lines: [String]
    let binary: String
    let bytes: Int
    let ms: UInt64
    var line: String { "built \(binary), \(bytes) bytes, in \(ms) ms" }
}

func build(app: String) throws -> BuildResult {
    return try runBuild(buildApp, [try repoPath(app)], app: app, in: repo, said: buildApp)
}

func buildByItself(_ c: Connection, app: String) throws -> BuildResult {
    guard let top = ["apps", "tests"].first(where: { app.hasPrefix($0 + ".") }) else {
        throw Failure("\(app): by itself an app is a program of the instance's source graph, apps.<name>.main or tests.<name>.main")
    }
    let start = DispatchTime.now().uptimeNanoseconds
    let src = home + "/src"
    let part = home + "/src.part"
    var said: [UInt8] = []
    var wrong: [UInt8] = []
    // The export goes to a new directory, which then takes the last one's
    // place whole: the mirror's export writes a file through a link at its
    // place, and the last build's directory may hold one a person put
    // there, whose target is theirs. removeItem takes a link for itself,
    // its target left alone; a src.part a build cut short left goes first.
    try? FileManager.default.removeItem(atPath: part)
    let status = try mirrorExport(c, at: "main", dir: part, out: { said += $0 }, err: { wrong += $0 })
    if status != 0 {
        throw Failure("the export of main's head into \(part) ended with status \(status):\n" + String(decoding: wrong, as: UTF8.self))
    }
    try? FileManager.default.removeItem(atPath: src)
    do { try FileManager.default.moveItem(atPath: part, toPath: src) } catch {
        throw Failure("cannot put the export of main's head at \(src): \(error.localizedDescription)")
    }
    let r = try runBuild(sdkBuildApp, [app, src, home + "/_build/" + top], app: app, in: home, said: "the SDK's build-app.sh")
    // the export's line names the directory it wrote, which is src now
    let exported = String(decoding: said, as: UTF8.self).split(separator: "\n")
        .map { $0.replacingOccurrences(of: "garden: " + part + " is", with: "garden: " + src + " is") }
    return BuildResult(lines: exported + r.lines, binary: r.binary, bytes: r.bytes,
                       ms: (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
}

// The script with its words, as a child in the directory; said is its name in a failure.
func runBuild(_ script: String, _ arguments: [String], app: String, in directory: String, said: String) throws -> BuildResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [script] + arguments
    p.currentDirectoryURL = URL(fileURLWithPath: directory)
    let pipe = Pipe()
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = pipe
    p.standardError = pipe
    let start = DispatchTime.now().uptimeNanoseconds
    // The end comes through the termination handler, which fires within
    // microseconds of the exit; waitUntilExit noticed it 65 ms late, a
    // third again of the build (docs/measurements/m6-step-5-one-app-build.md).
    let ended = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in ended.signal() }
    do { try p.run() } catch { throw Failure("cannot run /bin/sh \(script): \(error)") }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    ended.wait()
    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
    if p.terminationStatus != 0 {
        throw Failure((["\(said) \(app) exited \(p.terminationStatus):"] + lines).joined(separator: "\n"))
    }
    guard let binary = lines.last,
          let bytes = (try? FileManager.default.attributesOfItem(atPath: binary.hasPrefix("/") ? binary : directory + "/" + binary))?[.size] as? Int else {
        throw Failure((["\(said) \(app) exited 0 and its last line names no binary:"] + lines).joined(separator: "\n"))
    }
    return BuildResult(lines: Array(lines.dropLast()), binary: binary, bytes: bytes, ms: ms)
}

func cellJSON(_ c: CellInfo) -> [String: Any] {
    return ["index": Int(c.index), "name": c.name, "state": c.stateName, "exits": Int(c.exits), "holds": c.holds, "code": Int(c.code)]
}

func capJSON(_ c: CapInfo) -> [String: Any] {
    var out: [String: Any] = ["slot": Int(c.slot), "kind": c.kindName, "rights": rightsName(c.rights), "object": Int(c.object), "holds": Int(c.holds)]
    switch c.kind {
    case 1:
        out["bytes"] = Int(c.size)
        if c.mapped != 0 { out["mapped_at"] = "0x" + hex(c.mapped) }
    case 2:
        out["waiting"] = Int(c.size)
        out["peer_object"] = Int(c.peer)
    case 3: out["blocks"] = Int(c.size)
    case 7: out["cell"] = Int(c.size)
    default: break
    }
    return out
}

func spaceJSON(_ s: SpaceInfo) -> [String: Any] {
    var out: [String: Any] = ["index": s.index, "id": s.id, "blocks": Int(s.blocks), "generation": Int(s.generation), "flags": Int(s.flags),
                              "new": s.new, "deleting": s.deleting, "holds": Int(s.holds)]
    if let object = s.object { out["object"] = Int(object) }
    if let owner = s.owner { out["owner"] = owner }
    return out
}

func treeHeaderJSON(_ h: TreeHeader) -> [String: Any] {
    func ref(_ cell: UInt32, _ node: UInt32) -> Any { node == 0 ? NSNull() : "cell/\(cell)/node/\(node)" }
    return ["frame": Int(h.frame), "nodes": Int(h.count), "truncated": h.truncated, "display": "\(h.w)x\(h.h)", "tiles": Int(h.tiles),
            "clients": Int(h.clients), "pointer": [Int(h.pointerX), Int(h.pointerY)], "cursor_shown": h.cursorShown,
            "under": ref(h.underCell, h.underNode), "focus": ref(h.focusCell, h.focusNode), "grab": ref(h.grabCell, h.grabNode),
            "buttons": Int(h.buttons), "modifiers": Int(h.modifiers), "write_us": Int(h.writeUs)]
}

func rootJSON(_ r: RootInfo) -> [String: Any] {
    var out: [String: Any] = ["slot": r.name, "booted": r.booted, "root": r.isRoot]
    if let v = r.otherVersion { out["version"] = Int(v) } // a slot this sv does not boot
    if r.isRoot {
        out["hash"] = r.root
        out["attempts"] = Int(r.attempts)
        out["sv"] = r.sv
        out["init"] = r.initBinary
        out["line"] = r.words
    }
    return out
}

func instanceJSON(_ i: InstanceInfo) -> [String: Any] {
    var out: [String: Any] = ["name": i.name, "pid": Int(i.pid), "running": i.running]
    if let us = i.pongUs { out["pong_us"] = Int(us) }
    return out
}

// ---- The apps ----------------------------------------------------------------

// An app in the repository: apps/<name>.c, or the program apps.<name>.main
// of the source tree, whose namespace is the file src/apps/<name>.g, and a
// test the same under tests; what the comment at its top says it is (the
// first sentence, the "apps/<name>.c:" or "tests.<name>:" opener dropped),
// which in a namespace's file is the namespace's comment; and its binary,
// _build/apps/<name>.bin or <name>.g.bin, or the same under _build/tests.
struct AppInfo {
    let source: String
    let binary: String
    let bytes: Int? // nil when the binary is not built
    let description: String
    var record: String? = nil // by itself: the constant of App that lists it
    var hash: String? = nil // by itself: its program's hash, as the record holds it
}

// Whether a line begins the definition of main: "fn", space, "main" and
// no more of a word, however it is spaced, as the Makefile's list of apps
// finds it, since neither waits for the formatter.
func beginsMain(_ line: Substring) -> Bool {
    let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).prefix(2)
    guard words.count == 2, words[0] == "fn", words[1].hasPrefix("main") else { return false }
    guard let next = words[1].dropFirst(4).first else { return true }
    return !(next.isLetter || next.isNumber || next == "_")
}

// Whether a namespace's file defines main, and so is an app.
func hasMain(_ path: String) -> Bool {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
    // any line end: "\r\n" is one Character to Swift and no "\n"
    return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).contains(where: beginsMain)
}

// The namespace's comment of a file of the source tree, as the compiler
// takes it (docs/lang.md 2): the comment lines at the top when an empty
// line ends them, or when nothing follows them. "" for a file without
// one, whose top is a definition or the first definition's comment.
func namespaceComment(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return "" }
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
    let count = lines.prefix(while: { $0.hasPrefix("--") }).count
    if count == 0 || !lines[count...].prefix(1).allSatisfy({ $0.isEmpty }) { return "" }
    return lines[..<count].joined(separator: "\n")
}

func appDescription(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return "" }
    return appDescription(text: text)
}

func appDescription(text: String) -> String {
    var words = ""
    for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(12) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        for opener in ["/*", "--", "*"] where line.hasPrefix(opener) {
            line = String(line.dropFirst(opener.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if let colon = line.range(of: ": "), ["apps/", "apps.", "tests/", "tests."].contains(where: line.hasPrefix), words.isEmpty {
            line = String(line[colon.upperBound...])
        }
        words += (words.isEmpty ? "" : " ") + line
        if let end = words.range(of: ". ") ?? (words.hasSuffix(".") ? words.index(before: words.endIndex)..<words.endIndex : nil) {
            return String(words[..<end.upperBound]).trimmingCharacters(in: .whitespaces)
        }
    }
    return String(words.prefix(240))
}

// The apps first, then the tests.
func apps() -> [AppInfo] {
    var list: [AppInfo] = []
    func size(_ binary: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: repo + "/" + binary))?[.size] as? Int
    }
    for top in ["apps", "tests"] {
        let dir = repo + "/" + top
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where n.hasSuffix(".c") {
            let binary = "_build/\(top)/" + String(n.dropLast(2)) + ".bin"
            list.append(AppInfo(source: top + "/" + n, binary: binary, bytes: size(binary), description: appDescription(dir + "/" + n)))
        }
        let tree = repo + "/src/" + top
        for file in ((try? FileManager.default.contentsOfDirectory(atPath: tree)) ?? []).sorted() where file.hasSuffix(".g") {
            if !hasMain(tree + "/" + file) { continue }
            let n = String(file.dropLast(2))
            let binary = "_build/\(top)/" + n + ".g.bin"
            list.append(AppInfo(source: "\(top).\(n).main", binary: binary, bytes: size(binary),
                                description: appDescription(text: namespaceComment(tree + "/" + file))))
        }
    }
    return list
}

// By itself (docs/vzrun.md 9) the apps are the instance's graph's: the app
// index of main's head, which the source cell answers (docs/source.md 11),
// a line a constant of App: its full name, its program's hash, its name and
// its about. The program is the namespace's main when that main's code hash
// is the record's, which the source cell's hash says, and its binary is
// where garden_build puts the binary of that program, apps.<name>.main or
// tests.<name>.main. A record that names another function, or one of a
// namespace deeper than that, has no binary here; an entry of another App
// than the prelude's is listed by its schema (lang/apps.c).
func graphApps(_ c: Connection) throws -> [AppInfo] {
    func ask(_ q: SourceRequest) throws -> (status: Int64, lines: [String], err: String) {
        var out: [UInt8] = []
        var err: [UInt8] = []
        let status = try sourceRequest(c, q, out: { out += $0 }, err: { err += $0 })
        return (status, String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init), String(decoding: err, as: UTF8.self))
    }
    let index = try ask(SourceRequest(kind: SOURCE_APPS, at: "main"))
    if index.status != 0 { throw Failure("the app index of main's head: status \(index.status)\n" + index.err) }
    var list: [AppInfo] = []
    for line in index.lines {
        let w = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard w.count == 3 else { continue }
        let words = w[0].split(separator: ".").map(String.init)
        if w[1] == "-" {
            list.append(AppInfo(source: w[0], binary: "", bytes: nil, description: "an entry of another App than the prelude's, \(w[2])", record: w[0]))
            continue
        }
        let program = words.dropLast().joined(separator: ".") + ".main"
        let named = try ask(SourceRequest(kind: SOURCE_HASH, at: "main", name: program))
        let code = named.status == 0 ? named.lines.first?.split(separator: " ").dropFirst().first.map(String.init) : nil
        let about = w[2].range(of: " -- ").map { w[2].replacingCharacters(in: $0, with: ": ") } ?? w[2]
        guard code == w[1], words.count == 3, words[0] == "apps" || words[0] == "tests" else {
            list.append(AppInfo(source: w[0], binary: "", bytes: nil,
                                description: "\(about). Its program, \(w[1]), is not one garden_build builds, apps.<name>.main or tests.<name>.main",
                                record: w[0], hash: w[1]))
            continue
        }
        let binary = "\(home)/_build/\(words[0])/\(words[1]).g.bin"
        list.append(AppInfo(source: program, binary: binary, bytes: (try? FileManager.default.attributesOfItem(atPath: binary))?[.size] as? Int,
                            description: "\(about), the record \(w[0]), its program's hash \(w[1]).", record: w[0], hash: w[1]))
    }
    return list
}

// A started cell's first frame, for a client, and its end within wait
// seconds, added to the start's result.
func followStart(_ c: Connection, cell: UInt32, client: Bool, wait: Double, lines: [String], structured: [String: Any]) throws -> ToolResult {
    var lines = lines
    var structured = structured
    if client {
        if let f = try firstFrame(c, seconds: 2, cell: cell) {
            lines.append(f.line)
            structured["first_frame"] = Int(f.frame)
            structured["first_frame_us"] = Int(f.us)
        } else {
            lines.append("no frame with cell \(cell) in it within 2 s")
        }
    }
    if wait > 0 {
        if let x = try watchExited(c, seconds: wait, cell: cell) {
            lines.append(x.line)
            structured["how"] = x.how
            structured["code"] = Int(x.code)
            structured["start"] = x.start
        } else {
            lines.append("cell \(cell) is still running after \(wait) s")
        }
    }
    return ToolResult(lines: lines, structured: structured)
}

func runTool(_ name: String, _ a: Arguments) throws -> ToolResult {
    switch name {
    case "garden_boot":
        let instance = try Instance(try a.instance)
        let binaries = try a.strings("binaries") ?? []
        var spec = BootSpec()
        spec.binaries = binaries
        let gateway = try a.int("gateway")
        if !binaries.isEmpty && gateway == nil { throw RPCError(-32602, "gateway: the cell that serves this port") }
        if let root = try a.string("system") { spec.options.append("system=" + root) }
        for key in ["gateway", "compositor", "gpu", "frames"] {
            guard let n = try a.int(key) else { continue }
            if n < 0 { throw RPCError(-32602, "\(key) is not negative") }
            spec.options.append("\(key)=\(n)")
        }
        if let file = try a.string("input") { spec.options.append("input=" + (try repoPath(file))) }
        spec.offscreen = try a.bool("offscreen") ?? false
        spec.background = try a.bool("background") ?? false
        spec.incognito = try a.bool("incognito") ?? false
        let r = try boot(instance, spec)
        if let old = held.removeValue(forKey: instance.name) { close(old.fd) } // to a vzrun that is gone
        held[instance.name] = r.connection
        booted.insert(instance.name)
        return ToolResult(lines: (r.created.map { ["created \($0), the instance's own store, sparse"] } ?? [])
                              + ["\(instance.name) is up as pid \(r.pid) after \(r.ms) ms; pong in \(r.us) us", "console:"]
                              + consoleTail(instance, 20).map { "  " + $0 },
                          structured: ["instance": instance.name, "pid": Int(r.pid), "boot_ms": Int(r.ms), "pong_us": Int(r.us)])
    case "garden_halt":
        let name = try a.instance
        let c = try connection(name)
        held.removeValue(forKey: name) // halt closes it, whatever happens
        booted.remove(name)
        try halt(c)
        return ToolResult(lines: ["\(name) halted", "console:"] + consoleTail(c.instance, 20).map { "  " + $0 })
    case "garden_apps":
        let list = standalone ? try graphApps(try connection("garden")) : apps()
        if list.isEmpty && standalone { return ToolResult(lines: ["no apps at main's head: no constant of App in its tree"], structured: ["apps": []]) }
        return ToolResult(lines: list.map { "\($0.source): \($0.description)" + ($0.binary.isEmpty ? "" : " Binary \($0.binary), " + ($0.bytes.map { "\($0) bytes." } ?? "not built.")) },
                          structured: ["apps": list.map { a -> [String: Any] in
                              var o: [String: Any] = ["source": a.source, "binary": a.binary, "built": a.bytes != nil, "bytes": a.bytes ?? 0, "description": a.description]
                              if let r = a.record { o["record"] = r }
                              if let h = a.hash { o["hash"] = h }
                              return o
                          }])
    case "garden_instances":
        let list = try instances(held: held)
        return ToolResult(lines: list.isEmpty ? ["no instances: no pid file under \(home)"] : list.map { $0.line },
                          structured: ["instances": list.map(instanceJSON)])
    case "garden_input":
        let c = try connection(try a.instance)
        if let file = try a.string("file") {
            return ToolResult(lines: [(try replay(c, file: standalone ? file : try repoPath(file))).line])
        }
        guard let events = try a.strings("events"), !events.isEmpty else { throw RPCError(-32602, "events or file") }
        let us = try input(c, events: events)
        return ToolResult(lines: ["\(events.count) records taken in \(us) us"], structured: ["records": events.count, "us": Int(us)])
    case "garden_build":
        guard let app = try a.string("app") else { throw RPCError(-32602, "app: apps/<name>.c, tests/<name>.c, apps.<name>.main or tests.<name>.main") }
        let r = standalone ? try buildByItself(try connection("garden"), app: app) : try build(app: app)
        return ToolResult(lines: r.lines + [r.line], structured: ["binary": r.binary, "bytes": r.bytes, "ms": Int(r.ms)])
    case "garden_load":
        let c = try connection(try a.instance)
        guard let binary = try a.string("binary") else { throw RPCError(-32602, "binary: the path") }
        let client = try a.bool("client") ?? false
        let r = try load(c, binary: binary, client: client, discard: try a.bool("discard") ?? false, ramMiB: try ramMiB(a))
        return try followStart(c, cell: r.cell, client: client, wait: try a.double("wait") ?? 0, lines: [r.line],
                               structured: ["cell": Int(r.cell), "name": r.name, "bytes": r.bytes, "us": Int(r.us)])
    case "garden_push":
        guard let binary = try a.string("binary") else { throw RPCError(-32602, "binary: the path") }
        let r = try push(try connection(try a.instance), binary: binary)
        return ToolResult(lines: [r.line], structured: ["hash": r.hash, "bytes": r.bytes, "stored": r.stored, "us": Int(r.us)])
    case "garden_start":
        let c = try connection(try a.instance)
        guard let hash = try a.string("hash") else { throw RPCError(-32602, "hash: 64 hexadecimal digits") }
        guard let label = try a.string("label") else { throw RPCError(-32602, "label: the cell's name") }
        let client = try a.bool("client") ?? false
        let r = try start(c, hash: hash, label: label, client: client, discard: try a.bool("discard") ?? false, ramMiB: try ramMiB(a))
        return try followStart(c, cell: r.cell, client: client, wait: try a.double("wait") ?? 0, lines: [r.line],
                               structured: ["cell": Int(r.cell), "label": r.label, "us": Int(r.us)])
    case "garden_binaries":
        let l = try binaries(try connection(try a.instance))
        return ToolResult(lines: l.lines + ["\(l.binaries.count) binaries, \(l.pins.count) pins"],
                          structured: ["binaries": l.binaries.map { ["hash": $0.hash, "bytes": Int($0.size), "pins": Int($0.pins), "cells": Int($0.cells)] },
                                       "pins": l.pins.map { ["name": $0.name, "hash": $0.hash] }])
    case "garden_pin":
        guard let name = try a.string("name"), let hash = try a.string("hash") else { throw RPCError(-32602, "name and hash") }
        try pin(try connection(try a.instance), name: name, hash: hash)
        return ToolResult(lines: ["\(name) pins \(hash)"])
    case "garden_unpin":
        guard let name = try a.string("name") else { throw RPCError(-32602, "name: the pin's") }
        try unpin(try connection(try a.instance), name: name)
        return ToolResult(lines: ["\(name) unpinned"])
    case "garden_collect":
        let r = try collect(try connection(try a.instance))
        return ToolResult(lines: ["\(r.deleted) binaries deleted in \(r.us) us"], structured: ["deleted": Int(r.deleted), "us": Int(r.us)])
    case "garden_stop":
        let c = try connection(try a.instance)
        guard let cell = try a.int("cell"), cell >= 0 else { throw RPCError(-32602, "cell: the index") }
        try stop(c, cell: UInt32(cell))
        if let x = try watchExited(c, seconds: 2, cell: UInt32(cell)) {
            return ToolResult(lines: [x.line], structured: ["cell": cell, "how": x.how, "code": Int(x.code), "start": x.start])
        }
        return ToolResult(lines: ["cell \(cell) was told to stop; its end did not come within 2 s"])
    case "garden_stage":
        let gateway = try a.string("gateway")
        guard let sv = try a.string("sv"), let initBinary = try a.string("init"), gateway != nil else {
            throw RPCError(-32602, "sv, init and gateway")
        }
        var roles: [(key: String, binary: String)] = []
        for k in ["compositor", "gateway", "replicator", "source", "gpu", "home"] { if let x = try a.string(k) { roles.append((key: k, binary: x)) } }
        let r = try stage(try connection(try a.instance), sv: sv, initBinary: initBinary, roles: roles)
        return ToolResult(lines: r.trial.lines + ["staged the root \(r.trial.root) in \(r.us) us"], structured: ["root": r.trial.root])
    case "garden_src":
        // garden src's words, its output and its diagnostics, which come back
        // whole; the status, an error for 2 or a refusal below 0.
        guard let op = try a.string("operation"), sourceForms.contains(where: { $0.op == op }) else {
            throw RPCError(-32602, "operation: one of " + sourceForms.map { $0.op }.joined(separator: ", "))
        }
        let text = try a.string("text")
        if text != nil && op != "put" && op != "replace" { throw RPCError(-32602, "text is a put's or a replace's") }
        guard let plan = try sourcePlan(op, try a.strings("args") ?? [], text: { Array((text ?? "").utf8) }) else {
            throw RPCError(-32602, "args: \(op)'s words, " + (sourceForms.first { $0.op == op }?.words ?? "none"))
        }
        let c = try connection(try a.instance)
        var out: [UInt8] = []
        var err: [UInt8] = []
        let status = try sourceRun(c, plan, out: { out += $0 }, err: { err += $0 })
        var lines: [String] = []
        for b in [out, err] where !b.isEmpty {
            var s = String(decoding: b, as: UTF8.self)
            while s.hasSuffix("\n") { s.removeLast() }
            lines.append(s)
        }
        lines.append(status < 0 ? "status \(status): " + sourceRefusal(c, status) : "status \(status)")
        return ToolResult(lines: lines, structured: ["status": Int(status)], isError: status == 2 || status < 0)
    case "garden_roots":
        let list = try roots(try connection(try a.instance))
        return ToolResult(lines: list.flatMap { $0.lines } + (list.contains { $0.booted } ? [] : ["booted from binaries: a test run"]),
                          structured: ["slots": list.map { rootJSON($0) }])
    case "garden_try":
        let instance = try Instance(try a.instance)
        guard let root = try a.string("root") else { throw RPCError(-32602, "root: 64 hexadecimal digits") }
        let trial = try Instance(instance.name + "-try")
        var spec = BootSpec()
        spec.options = ["system=" + hashHex(try parseHash(root)[0..<32])]
        spec.incognito = true
        spec.store = instance.storePath
        spec.offscreen = try a.bool("offscreen") ?? false
        spec.background = try a.bool("background") ?? false
        let r = try boot(trial, spec)
        if let old = held.removeValue(forKey: trial.name) { close(old.fd) }
        held[trial.name] = r.connection
        booted.insert(trial.name)
        return ToolResult(lines: ["\(trial.name) is up from the root \(root) as pid \(r.pid) after \(r.ms) ms", "console:"]
                              + consoleTail(trial, 20).map { "  " + $0 },
                          structured: ["instance": trial.name, "pid": Int(r.pid), "boot_ms": Int(r.ms)])
    case "garden_activate":
        let name = try a.instance
        guard let root = try a.string("root") else { throw RPCError(-32602, "root: 64 hexadecimal digits") }
        let c = try connection(name)
        held.removeValue(forKey: name) // the restart may close it: activate hands back the one that answers
        let r: ActivateResult
        do {
            r = try activate(c, root: root)
        } catch let e as Failure where !e.lost {
            held[name] = c // a refusal before any restart: the connection is as it was
            throw e
        }
        held[name] = r.connection
        let lines = r.roots.flatMap { $0.lines }
        if r.fellBack {
            throw Failure((lines + [r.fellBackLine(name, root)]).joined(separator: "\n"))
        }
        return ToolResult(lines: lines + ["\(name) restarted from the root \(root) after \(r.ms) ms; it is current and good"],
                          structured: ["root": root, "ms": Int(r.ms), "slots": r.roots.map { rootJSON($0) }])
    case "garden_good":
        try good(try connection(try a.instance))
        return ToolResult(lines: ["current is good"])
    case "garden_cells":
        let list = try cells(try connection(try a.instance))
        return ToolResult(lines: list.map { $0.line }, structured: ["cells": list.map(cellJSON)])
    case "garden_caps":
        guard let cell = try a.int("cell"), cell >= 0 else { throw RPCError(-32602, "cell: the index") }
        let list = try caps(try connection(try a.instance), UInt32(cell))
        return ToolResult(lines: list.map { $0.line } + ["\(list.count) capabilities"], structured: ["cell": cell, "caps": list.map(capJSON)])
    case "garden_spaces":
        let list = try spaces(try connection(try a.instance))
        return ToolResult(lines: list.map { $0.line } + ["\(list.count) spaces"], structured: ["spaces": list.map(spaceJSON)])
    case "garden_tree":
        let t = try tree(try connection(try a.instance))
        return ToolResult(lines: t.lines, structured: treeHeaderJSON(t.header))
    case "garden_screenshot":
        let scale = try a.int("scale") ?? 1
        if scale < 1 || scale > 8 { throw RPCError(-32602, "scale: 1 to 8") }
        let given = try ["x", "y", "w", "h"].map { try a.int($0) }
        if given.contains(where: { $0 == nil }) && given.contains(where: { $0 != nil }) {
            throw RPCError(-32602, "x, y, w and h: all four for a rectangle, or none for the whole display")
        }
        let rect = given[0] == nil ? nil : (x: given[0]!, y: given[1]!, w: given[2]!, h: given[3]!)
        let path = try a.string("save").map(savedShotPath)
        let s = try shot(try connection(try a.instance), rect)
        // A picture larger than a model is shown whole is made smaller on
        // its way to it, which undoes the scale: refused, with the way out.
        if scale > 1 && (s.w * scale > 2000 || s.h * scale > 2000) {
            throw Failure("\(s.w) by \(s.h) at scale \(scale) is a picture of more than 2000 a side: a lower scale, or a smaller rectangle")
        }
        var lines = [s.line]
        var structured = s.json
        if let p = path {
            try writeShot(p, try png(s, scale: 1))
            lines.append("garden: \(p)" + (scale == 1 ? "" : ", at scale 1; the picture here is at scale \(scale)"))
            structured["path"] = p
        }
        return ToolResult(lines: lines, structured: structured, png: try png(s, scale: scale))
    case "garden_pixels":
        guard let x = try a.int("x"), let y = try a.int("y"), let w = try a.int("w"), let h = try a.int("h") else {
            throw RPCError(-32602, "x, y, w and h: the rectangle")
        }
        if let no = textShotRefusal(w, h, picture: "garden_screenshot") { throw Failure(no) }
        let s = try shot(try connection(try a.instance), (x: x, y: y, w: w, h: h))
        return ToolResult(lines: try textShot(s, picture: "garden_screenshot"), structured: s.json)
    case "garden_console":
        let instance = try Instance(try a.instance)
        let n = try a.int("lines") ?? 50
        if n <= 0 { throw RPCError(-32602, "lines: a count") }
        let tail = consoleTail(instance, n)
        return ToolResult(lines: tail.isEmpty ? ["no console at \(instance.consolePath)"] : tail)
    default:
        throw RPCError(-32602, "no tool named \(name)")
    }
}

func callTool(_ params: [String: Any]) throws -> [String: Any] {
    guard let name = params["name"] as? String else { throw RPCError(-32602, "tools/call: no name") }
    if !tools.contains(where: { $0.name == name }) { throw RPCError(-32602, "no tool named \(name)") }
    let arguments = Arguments(values: params["arguments"] as? [String: Any] ?? [:])
    do {
        let r = try runTool(name, arguments)
        var content: [[String: Any]] = [["type": "text", "text": r.lines.joined(separator: "\n")]]
        if let p = r.png { content.append(["type": "image", "data": Data(p).base64EncodedString(), "mimeType": "image/png"]) }
        var out: [String: Any] = ["content": content, "isError": r.isError]
        if let s = r.structured { out["structuredContent"] = s }
        return out
    } catch let e as Failure {
        if e.lost, let name = try? arguments.instance { drop(name, e.message) }
        return ["content": [["type": "text", "text": "garden: " + e.message]], "isError": true]
    }
}

// ---- The resources ---------------------------------------------------------

let resourceTemplates: [[String: Any]] = [
    ["uriTemplate": "garden://{instance}/console", "name": "console", "mimeType": "text/plain",
     "description": "the last 200 lines of the instance's console"],
    ["uriTemplate": "garden://{instance}/tree", "name": "tree", "mimeType": "text/plain",
     "description": "the compositor's scene, as garden tree prints it"],
]

func resourceList() -> [[String: Any]] {
    var out: [[String: Any]] = []
    for name in instanceNames() {
        guard let instance = try? Instance(name), let pid = readPid(instance), alive(pid) else { continue }
        out.append(["uri": "garden://\(name)/console", "name": "\(name) console", "mimeType": "text/plain",
                    "description": "the last 200 lines of \(name)'s console"])
        out.append(["uri": "garden://\(name)/tree", "name": "\(name) tree", "mimeType": "text/plain",
                    "description": "the compositor's scene in \(name)"])
    }
    return out
}

func readResource(_ params: [String: Any]) throws -> [String: Any] {
    guard let uri = params["uri"] as? String else { throw RPCError(-32602, "resources/read: no uri") }
    let parts = uri.hasPrefix("garden://") ? uri.dropFirst("garden://".count).split(separator: "/", omittingEmptySubsequences: false) : []
    guard parts.count == 2 else { throw RPCError(-32002, "no resource at \(uri): garden://<instance>/console or /tree") }
    let name = String(parts[0])
    var text: String
    do {
        switch parts[1] {
        case "console": text = consoleTail(try Instance(name), 200).joined(separator: "\n")
        case "tree": text = (try tree(try connection(name))).lines.joined(separator: "\n")
        default: throw RPCError(-32002, "no resource at \(uri): garden://<instance>/console or /tree")
        }
    } catch let e as Failure {
        if e.lost { drop(name, e.message) }
        throw RPCError(-32002, "garden: " + e.message)
    }
    return ["contents": [["uri": uri, "mimeType": "text/plain", "text": text]]]
}

// ---- The server --------------------------------------------------------------

let instructions = "Garden is an operating system in which every app is a hardware virtual machine, a cell. An instance is a Garden "
    + "VM on this Mac, booted through vzrun by garden_boot: the desktop is binaries [\"_build/apps/compositor.g.bin\","
    + "\"_build/apps/gateway.bin\",\"_build/apps/gpu.bin\"] with compositor 0, gateway 1 and gpu 2, in a window the person sees unless they ask for "
    + "offscreen or background. garden_apps lists the apps that exist, what each is and whether its binary is built; one "
    + "that calls itself a client of the compositor has a GUI. A new app is written in the app language, never in C: a "
    + "namespace of the source tree in one file, src/apps/<name>.g, which holds every definition of apps.<name> in the "
    + "order written (put a definition next to what it works with; make's formatter keeps the order; a definition's "
    + "comment goes on the lines directly before it, a comment between definitions with an empty line after it is a "
    + "heading for the definitions that follow, and "
    + "the namespace's, which says what the app is, is the one at the top of the file), and a name found in "
    + "its own namespace, then the enclosing ones, else written qualified, apps.other.name (docs/lang.md 2; "
    + "src/tests/clicker.g is a compositor client to start from). Its program is apps.<name>.main. Read the source by "
    + "name, in place of whole files (docs/lang.md 2, \"Reading\"): _build/lang list src apps.<name> prints a namespace a "
    + "line a definition, its signature and the first sentence of its comment, _build/lang show src apps.<name>.<definition> "
    + "a definition and the comment and signature of everything it refers to, and _build/lang find src <name> the "
    + "definitions of that name and the places that refer to each. Then garden_build that program ("
    + "tools/build-app.sh for that one binary, a tenth to a third of a second, safe while instances run and beside "
    + "other builds of an app; the whole build, make, is for a change to Garden itself, outside src/, apps/ and tests/, and never for "
    + "one app), garden_load its binary, _build/apps/<name>.g.bin, as a client, drive it with garden_input, read what "
    + "is on screen with garden_tree, which says what is there and where and is the first thing to read; look at it with "
    + "garden_screenshot only when how it looks is the question, and take garden_pixels, a small rectangle as text, only for "
    + "exact pixels that neither the tree nor a picture gives; what runs with garden_cells, its printed lines with "
    + "garden_console, and end the instance with garden_halt. garden_boot with no binaries boots the root its boot space "
    + "holds as current. A root is an sv, an init and the compositor, gateway, replicator, source and GPU cell it starts: garden_stage puts "
    + "one in the trial slot, garden_try boots it beside the instance, garden_activate restarts the instance into it and "
    + "declares it good once it is up, and a root that fails twice falls back to good's; garden_roots lists the slots. "
    + "A load is a garden_push of the binary into the instance's "
    + "binary cache, which outlives a boot and names a binary by the SHA-256 of its bytes, and a garden_start of that hash "
    + "under a label; garden_binaries lists the cache and its pins, and garden_collect deletes what no pin or running cell "
    + "keeps. A "
    + "cell's end arrives as a log notification. Paths are relative to the repository. Instances share the store image: one at "
    + "a time, unless booted incognito, on a clone of it that the instance throws away, as a test should be. "
    + "Which test apps stay: tests/inputbench stays until a key, with 12 rects of 40x40 at (37i, 53i) that toggle to ff40c080 on a "
    + "click (1,000 rects after Enter, key 28), and tests/list stays through 25 wheel steps; tests/clicker and tests/typer exit four "
    + "seconds after their first frame, tests/rects, tests/slide, tests/board and tests/framebuffer after their own scripts, and "
    + "tests/hello is a benchmark that runs thirty seconds without drawing. To drive a short-lived app, load it, send the input "
    + "and read the tree in one turn, as parallel tool calls; the server runs them in order."

// A Garden.app that runs by itself (docs/vzrun.md 9): what an agent is told
// in place of the above, most of which is a repository's.
let standaloneInstructions = "Garden is an operating system in which every app is a hardware virtual machine, a cell. This Garden.app "
    + "runs by itself: its one instance, garden, is the app the person opens, which boots the disk of its profile, \(home), in a window. "
    + "garden_boot, with no binaries and no options, opens it when it does not run, and garden_halt ends it. What is on screen is "
    + "Garden Home, the cell labelled home, until a program runs. Read the screen with garden_tree, which says what is there and "
    + "where and is the first thing to read; look at it with garden_screenshot only when how it looks is the question, and take "
    + "garden_pixels, a small rectangle as text, only for exact pixels that neither gives. garden_cells lists what runs, "
    + "garden_console has the cells' printed lines, garden_input sends keys and the pointer. The instance holds the source of its "
    + "programs, in Garden's app language, in its source graph, and a program is written, built and run from there. "
    + "garden_apps lists the apps at the head of main and whether each one's binary is built; read it before writing an app, "
    + "since the one asked for may exist. garden_src reads the source by name: list a namespace (list main apps), show a "
    + "definition and what it refers to (show main tests.clicker.main), find a name. It changes it in a session: open main "
    + "<session>, put a namespace's definitions as its file holds them, or replace them, check <session>, commit <session> "
    + "<message>, which moves main. A new app is a namespace apps.<name> with a fn main. One that draws is a client of the "
    + "compositor, as tests.clicker is, the one to start from (list main tests.clicker): its main speaks scene.Msg on its "
    + "boot endpoint, and a const APP App that names it, prog main, puts it in garden_apps' list, which holds clients alone. "
    + "A program that is no client has no App record, which would not check, and is built and loaded by its name all the "
    + "same. garden_build apps.<name>.main then writes main's head into \(home)/src and builds the program "
    + "from it into \(home)/_build/apps/<name>.g.bin, in about a third of a second, with this Mac's LLVM, which Garden does not bring: "
    + "when the build says it is missing, the person installs it with brew install llvm lld. A program that does not compile "
    + "fails with the compiler's lines. garden_load the binary garden_build names, with client true for a client of the "
    + "compositor, and garden_tree shows its nodes; after a change, commit, build, garden_stop the cell that runs it, "
    + "since a program with persistent roots is their one writer and a second load of it beside the first is refused, and "
    + "load it again, which finds the persistent roots of the run before. \(home)/src is the build's copy of the graph, replaced whole at every build, with "
    + "whatever else was put in it: change the source through garden_src, not there. garden_binaries lists the binary cache, which outlives a boot and names a binary "
    + "by the SHA-256 of its bytes, garden_start starts one of its binaries under a label, and garden_push adds a binary file of "
    + "this Mac to it. A cell's end arrives as a log notification."

func dispatch(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
    switch method {
    case "initialize":
        return ["protocolVersion": MCP_PROTOCOL_VERSION,
                "capabilities": ["tools": [:], "resources": [:], "logging": [:]] as [String: Any],
                "serverInfo": ["name": "garden", "version": "M6"], "instructions": standalone ? standaloneInstructions : instructions]
    case "ping": return [:]
    case "tools/list": return ["tools": tools.map(toolJSON)]
    case "tools/call": return try callTool(params)
    case "resources/list": return ["resources": resourceList()]
    case "resources/templates/list": return ["resourceTemplates": resourceTemplates]
    case "resources/read": return try readResource(params)
    case "logging/setLevel":
        guard let level = params["level"] as? String, logLevels.contains(level) else { throw RPCError(-32602, "level: one of \(logLevels)") }
        minimumLevel = level
        return [:]
    default: throw RPCError(-32601, "method not found: \(method)")
    }
}

// One line from the client: a request is answered, a notification is taken
// in silence, anything else is an error with no id.
func handle(_ line: [UInt8]) {
    if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { return }
    guard let any = try? JSONSerialization.jsonObject(with: Data(line)), let message = any as? [String: Any] else {
        replyError(nil, -32700, "parse error: one JSON-RPC object per line")
        return
    }
    let id = message["id"].flatMap { $0 is NSNull ? nil : $0 }
    guard let method = message["method"] as? String else {
        if id != nil && message["result"] == nil && message["error"] == nil { replyError(id, -32600, "no method") }
        return
    }
    let params = message["params"] as? [String: Any] ?? [:]
    guard let id = id else { return } // a notification: initialized, cancelled
    do {
        reply(id, try dispatch(method, params))
    } catch let e as RPCError {
        replyError(id, e.code, e.message)
    } catch {
        replyError(id, -32603, "\(error)")
    }
}

// The end of the server: the instances it booted are halted, each as
// garden_halt does it, then it exits. A halt that fails is said on stderr
// and the next one is tried; the instance is then still up for garden halt.
func endServer() -> Never {
    for name in booted.sorted() {
        do {
            let c = try connection(name) // the held one: vzrun takes one at a time
            held.removeValue(forKey: name)
            try halt(c)
            FileHandle.standardError.write("garden mcp: halted \(name) at exit\n".data(using: .utf8)!)
        } catch {
            FileHandle.standardError.write("garden mcp: \(name) at exit: \(error)\n".data(using: .utf8)!)
        }
    }
    exit(0)
}

func serveMCP() -> Never {
    exitedHandler = noteExited
    // The host's signal sets the flag and interrupts the poll (no SA_RESTART),
    // and the loop ends the server between requests, never inside one.
    var action = sigaction()
    action.__sigaction_u.__sa_handler = { _ in ending = 1 }
    sigemptyset(&action.sa_mask)
    action.sa_flags = 0
    for sig in [SIGTERM, SIGHUP, SIGINT] { sigaction(sig, &action, nil) }
    var buffer: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 65536)
    while true {
        let names = held.keys.sorted()
        var fds = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0)]
        for n in names { fds.append(pollfd(fd: held[n]!.fd, events: Int16(POLLIN), revents: 0)) }
        let ready = poll(&fds, nfds_t(fds.count), -1)
        if ending != 0 { endServer() }
        if ready < 0 {
            if errno == EINTR { continue }
            exit(1)
        }
        for (i, n) in names.enumerated() where fds[i + 1].revents != 0 {
            if let c = held[n] { unsolicited(c) }
        }
        if fds[0].revents == 0 { continue }
        let got = read(0, &chunk, chunk.count)
        if got <= 0 { endServer() } // the client closed stdin
        buffer += chunk[0..<got]
        while let nl = buffer.firstIndex(of: 10) {
            let line = Array(buffer[0..<nl])
            buffer.removeFirst(nl + 1)
            handle(line)
        }
    }
}
