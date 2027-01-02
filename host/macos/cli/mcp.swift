// host/macos/cli/mcp.swift: garden mcp, the Model Context Protocol over stdio
// (docs/m6.md 7): JSON-RPC 2.0, one message per line, Foundation's JSON and
// nothing else. The subcommands are tools, each with an instance, and the
// one-app build is one without; the console's tail and the
// compositor's tree are resources.
// MCP's schemas and its protocol version live in this file and nowhere in
// Garden (docs/m6.md decision 1).
//
// One thread. The loop polls stdin and the connection held to every
// instance it has spoken to: a line on stdin is a request, served whole
// before the next. vzrun takes many connections at once and
// puts their requests in turns, so a subcommand, the agent service and other
// servers run beside it. The server ends when its client closes stdin or the host sends SIGTERM,
// SIGHUP or SIGINT, and the instances it booted end with it, halted as
// garden_halt would: an agent's instances go with the agent. An instance
// the person booted with garden boot and the agent only drove stays up.
//
// garden mcp graph is the server the agent service gives a thread's
// harness (agent.swift): it builds only at a ref or a session of the
// instance's source graph and refuses every tool and argument that names a
// file or a directory of the Mac (graphRefusal), so that an agent in a
// thread reads and writes no file of the Mac's through it.
import CryptoKit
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
// garden mcp graph, the server the agent service gives the harness of a
// thread (agent.swift), for an agent kept from the Mac's files: a build is
// of the instance's source graph at a ref or a session (garden_build's
// where required), and what names a file or a directory of the Mac is
// refused, whatever the harness allows: garden_src's import and export,
// garden_blob, garden_input's file, garden_screenshot's save, and the tools that read
// binaries from the Mac, garden_push, garden_load, garden_stage and
// garden_boot (graphRefusal). It serves one instance, the one -n names
// ("garden" without), and refuses a call that names another.
var graphOnly = false
// garden mcp project, for the conversation of a project's branch: graphOnly
// with projectTools alone, and of garden_src the operations that only read.
// The person let agents edit one branch, and Garden's source is not in it.
// Input would let the agent press what the person did not let it do.
// It serves one conversation, servedThread. A person can let agents into
// several branches at once, and Home looks only at whether the branch of the
// thread that a request names is open to agents, not at who asks.
var projectOnly = false
var servedThread = 0
let projectTools = ["threads", "thread_read", "thread_say", "thread_set", "thread_files", "thread_file", "thread_edit", "thread_save", "thread_tests", "thread_test", "thread_layout", "thread_test_stop", "thread_review", "src"]
let projectSource = ["show", "list", "find", "check", "hash", "log", "diff"]
var servedInstance: String? = nil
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

// ---- The connections ---------------------------------------------------------

func connection(_ name: String, probe: Bool = true) throws -> Connection {
    if let c = held[name] { return c }
    let c = try connect(try Instance(name), probe: probe)
    held[name] = c
    return c
}

func drop(_ name: String, _ why: String) {
    guard let c = held.removeValue(forKey: name) else { return }
    close(c.fd)
    log("warning", ["instance": name, "text": "\(name): \(why)"])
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

let instanceProperty = prop("string", "the instance, \"garden\" by default; another name is another vzrun, its own console and socket. <host>/<name> is an instance of another machine, by the host's name in ssh")

// What a path in a tool's arguments is read against: the repository, which
// garden enters at its start, or by itself the directory garden mcp was
// started in, since there is none (main.swift).
let pathsAre = standalone ? "relative to the directory garden mcp was started in, or whole" : "relative to the repository"

let tools: [Tool] = [
    Tool(name: "garden_boot",
         description: (standalone
                 ? "This Garden.app opens on its profile disk. Its only boot option is buildport, which defaults to true. The following binary and display options apply to a repository. "
                 : "")
             + "Boot an instance of Garden through vzrun and wait for its gateway's first pong. binaries are the cells, "
             + "by index from 0, as paths relative to the repository (_build/apps/<name>.bin or _build/tests/<name>.bin, built by make, or by garden_build for a test in G); gateway is "
             + "the index of the cell that serves this port. Home holds the Display when home is set and compositor is omitted. The gpu is the "
             + "index of the GPU cell. For the standalone compositor, use binaries "
             + "[\"_build/apps/compositor.g.bin\",\"_build/apps/gateway.g.bin\",\"_build/apps/gpu.g.bin\"], compositor 0, gateway 1, "
             + "gpu 2; garden "
             + "adds init, _build/apps/init.bin, as the last cell, which holds every root capability and wires the roles. The VM "
             + "is shown in a window on the Mac, in the foreground, for the person watching: background true leaves the "
             + "keyboard where it is, offscreen true runs without a window, for a run nobody watches. The result has the pid, "
             + "the boot's time and the console's tail. Instances share the store image, so run one at a time, unless incognito: "
             + "then the instance runs on a copy-on-write clone of the image that is thrown away with it, nothing it commits "
             + "reaches the image, and instances can run side by side; pair it with offscreen for a test. With no binaries "
             + "the instance boots the root that its boot space holds as current (garden_stage, garden_activate), or the one "
             + "system names; without gateway, compositor, gpu and home, which then come from the root.",
         properties: ["binaries": strings("the binaries, in cell order; none boots the boot space"),
                      "buildport": prop("boolean", "false boots without the installation key and compiler, as a root using another Bedrock needs"),
                      "system": prop("string", "with no binaries: the root to boot, 64 hexadecimal digits, from whichever slot holds it"),
                      "gateway": prop("integer", "the cell that serves this port"),
                      "compositor": prop("integer", "the cell that holds the Display"),
                      "gpu": prop("integer", "the GPU's cell, _build/apps/gpu.g.bin, which a line with a compositor needs"),
                      "home": prop("integer", "the home cell with its gateway Channel; it holds the Display unless compositor is set"),
                      "frames": prop("integer", "write the first n presented frames to _build/frames/<n>.png"),
                      "input": prop("string", "an input script, replayed from Bedrock's start at its times"),
                      "offscreen": prop("boolean", "no window: the compositor's frames go to Bedrock's Display, in memory; false by default, true on another machine"),
                      "background": prop("boolean", "the window without the keyboard: vzrun is not activated; false by default"),
                      "incognito": prop("boolean", "the store on a clone of _build/store.img that the run throws away; false by default")],
         required: [], readOnly: false),
    Tool(name: "garden_halt",
         description: "End an instance: HALT to its gateway, the VM powers off, vzrun exits. The result has the console's tail.",
         properties: [:], required: [], readOnly: false),
    Tool(name: "garden_apps",
         description: "List checkout C sources and G namespace mains with local binary paths and sizes. For an instance use garden_src find.",
         properties: [:],
         required: [], readOnly: true),
    Tool(name: "garden_instances",
         description: servedInstance != nil
             ? "The instance this server serves: whether its vzrun runs and whether its gateway answers a ping."
             : "Every instance, stopped ones with a store included: whether its vzrun runs and whether its gateway answers a ping.",
         properties: servedInstance != nil ? [:] : ["host": prop("string", "another machine, by its name in ssh: its instances, each named for the other tools")],
         required: [], readOnly: true),
    Tool(name: "garden_input",
         description: "Live input to the instance, in the words of an input= script: \"move X Y\" puts the pointer at X,Y in display "
             + "pixels (the display is 1280x800), \"down left|middle|right\" and \"up ...\" press and release a button, "
             + "\"wheel DX DY [PHASE]\" scrolls one axis in pixels, a negative DY toward what is below. "
             + "Optional phase is begin, change, end, cancel or momentum. Begin, end and cancel allow zero distance. "
             + "\"key CODE down|up|repeat\" a key by its Linux code "
             + "(30 is A). events go in one batch, in order, 64 at most; a click is [\"move 420 220\",\"down left\",\"up left\"]. "
             + "Home ignores a click from here on Let Agents Edit, which only a person can press. "
             + (graphOnly ? "" : "file instead replays a script, \"<ms> <event>\" per line, at its times. ")
             + "Bedrock refuses a batch with a pointer outside the display or a bad event, and takes none of it."
             + " For a field, mark START END BEFORE [UTF8_HEX] changes its composition, decide with the same arguments commits it, and cancel discards it.",
         properties: graphOnly ? ["events": strings("the events, in order")]
             : ["events": strings("the events, in order"), "file": prop("string", "a script to replay, " + pathsAre)],
         required: [], readOnly: false),
    Tool(name: "garden_build",
         description: (standalone
             ? "Build one program of the instance's source graph and nothing else: the tree at the head of main written into "
             + "the profile's src, then the program rsms.pong.main, the function main of the namespace rsms.pong and what it "
             + "reaches, built from it into the profile's _build/programs/rsms/pong.g.bin, a test's tests.<name>.main into _build/tests, "
             + "with Source and the instance’s compiled-program cache. "
             + "The result text names the binary; a build that failed is an error result with the compiler's and "
             + "the linker's lines. Then garden_load that binary: no reboot. Commit a change with garden_src first: the build "
             + "reads main's head."
             : "Build one app and the programs it can start: tools/build-app.sh, which writes _build/apps/<name>.bin from "
             + "apps/<name>.c, or _build/programs/rsms/pong.g.bin from the program rsms.pong.main in the app language, which is the function "
             + "main of src/rsms/pong.g and what it reaches in src/, and a test's under _build/tests from tests/<name>.c "
             + "or tests.<name>.main the same way, with the whole build's flags and link, in about a "
             + "second, a G program in a VM of its own, touching no instance, nor Bedrock, the initramfs, vzrun or garden: safe while instances "
             + "run and beside other builds of an app, of this one too. The result text names the binary; a build that failed is an error result "
             + "with the compiler's and the linker's lines. Then garden_load the binary, which is read from _build on "
             + "the Mac: no reboot. It builds neither the compiler nor the cell runtime. When the "
             + "Makefile or a source under cell/, lib/ or lang/ changed since the whole build, make, it refuses and says "
             + "to run make, which is for work on Garden itself.")
             + " With where, a ref or a session of the instance's source graph (a thread's, thread-2 or thread-2-work), the "
             + "program is built from the tree there, its work not committed included, written to a directory of garden's own, "
             + "and the binary goes beside it, under \(home)/at/<where>, where the next build at that where, of any instance, "
             + "writes it again. Use garden_run to start directly in the instance without exporting files. "
             + "For a program installed or previously fetched on demand, give its full source hash alone to build its verified entry point.",
         properties: ["app": prop("string", "The full source hash of a program installed or previously fetched on demand, or " + (standalone ? "a function of the source graph"
                                  : "apps/<name>.c or tests/<name>.c, a C source relative to the repository, or "
                                  + "<namespace>.main in src/, or any function with where")),
                      "where": prop("string", "a ref or a session of the instance's source graph to build the program at"
                                    + (graphOnly ? "; required for a named program" : standalone ? "; main by default" : "; src/ without it"))],
         required: ["app"], readOnly: false),
    Tool(name: "garden_run",
         description: "Build and start in the instance at one snapshot of a ref, session or commit. The label "
             + "<program>@<where> names the cell's heap and store. A verified source hash uses source-<hash>. "
             + "The result includes the executable hash, cell index, incarnation and for a client of the "
             + "compositor the first frame that drew it. Then play it with garden_input at the places garden_tree gives (input "
             + "goes to the whole display, and the desktop tiles its clients), look with garden_tree and garden_screenshot, read "
             + "its lines with garden_console, and end it with garden_stop. Run again at the same ref or session to replace the cell "
             + "at its label and keep its committed state.",
         properties: ["program": prop("string", "A function such as sketch.main or paint.open, or the full source hash of a program installed or previously fetched on demand"),
                      "where": prop("string", "a ref, session or commit for a named program, default main. Omit for a source hash."),
                      "client": prop("boolean", "a client of the compositor, with a tile to draw in; false by default"),
                      "wait": prop("number", "seconds to wait for the cell's end; 0 by default")],
         required: ["program"], readOnly: false),
    Tool(name: "garden_load",
         description: "Start a cell from a binary without a reboot: a garden_push of the binary into the instance's binary cache and a "
             + "garden_start of its hash under the label /garden/<path>, so that a reloaded program finds the heap its earlier runs "
             + "made. client true makes it a client of the compositor, with a tile to draw in, and the result then also names the "
             + "first frame that drew it, so that garden_input and garden_tree after it see the cell. The result is the cell's index. "
             + "wait is seconds to wait for the cell's end, which is then in the result. "
             + "A loaded cell runs until it exits, another start replaces it, or garden_stop ends it; the test apps that end on their own are "
             + "named in the instructions. discard true is a development start, for a program whose persistent roots' types "
             + "changed in a way their stored values cannot be read by: each such root starts as its zero value. Damage still "
             + "ends the cell. Loading under the same label replaces its previous cell and retains its heap and default store.",
         properties: ["binary": prop("string", "the binary, " + pathsAre), "client": prop("boolean", "a client of the compositor; false by default"),
                      "vault": prop("boolean", "give this program its labeled compartment through std.vault.open"),
                      "clipboard": prop("boolean", "give a program using std.clipboard.open its own session clipboard channel"),
                      "discard": prop("boolean", "a development start: a persistent root whose stored value is of another form it cannot read is its zero value, with a warning in the log, where damage still ends the cell (docs/lang.md 3); false by default"),
                      "ram": prop("number", "the share of memory of the cell's slot in MiB, for the cell and the cells spawned under it, a multiple of 2: their RAM, the Memory objects they make and their capability tables together; without it, init gives a half of the machine's memory, at which a program that runs away is ended and past which a Memory object is refused, so a program with a large stack or a large object needs it; the machine's memory is asked all the same"),
                      "wait": prop("number", "seconds to wait for the cell's end; 0 by default")],
         required: ["binary"], readOnly: false),
    Tool(name: "garden_push",
         description: "Put a binary into the instance's binary cache, which init keeps in its store across boots, named by the "
             + "SHA-256 of its bytes: the result is the hash, 64 hexadecimal digits, and whether it was stored or the cache held it "
             + "already. A binary goes in pieces and may be as large as \(CACHE_BINARY_MAX) bytes, the startup RAM limit less the minimum page pool.",
         properties: ["binary": prop("string", "the binary, " + pathsAre)], required: ["binary"], readOnly: false),
    Tool(name: "garden_start",
         description: "Start a program by the checked code hash from garden_src hash, its full name at main, or a binary's byte hash. "
             + "Init verifies the cached build or builds it on a miss. A C binary must already be in the cache. "
             + "The start replaces the cell at the label, retains its heap and default store, and saves the program under the pin app/<label>, with every "
             + "program it can start later. The result says when that was not possible. Starting the pin's listed hash under the same label starts that saved program again. "
             + "Under another label a binary's hash starts and keeps only those bytes, without the programs they start. "
             + "Use client true for a compositor client. System labels and labels containing # are reserved.",
         properties: ["hash": prop("string", "a program or binary hash (64 hexadecimal digits), or a full program name at main"),
                      "label": prop("string", "the cell's name, 1 to 231 bytes"),
                      "client": prop("boolean", "a client of the compositor; false by default"),
                      "vault": prop("boolean", "give this program its labeled compartment through std.vault.open"),
                      "clipboard": prop("boolean", "give a program using std.clipboard.open its own session clipboard channel"),
                      "discard": prop("boolean", "a development start: a persistent root whose stored value is of another form it cannot read is its zero value, with a warning in the log, where damage still ends the cell (docs/lang.md 3); false by default"),
                      "ram": prop("number", "the share of memory of the cell's slot in MiB, for the cell and the cells spawned under it, a multiple of 2: their RAM, the Memory objects they make and their capability tables together; without it, init gives a half of the machine's memory, at which a program that runs away is ended and past which a Memory object is refused, so a program with a large stack or a large object needs it; the machine's memory is asked all the same"),
                      "wait": prop("number", "seconds to wait for the cell's end; 0 by default")],
         required: ["hash", "label"], readOnly: false),
    Tool(name: "garden_binaries",
         description: "The binary cache: each binary's hash, size, the pins that name it and how many running cells were started from "
             + "it, then each pin's name and hash.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_pin",
         description: "Pin a hash under a name, 1 to 240 bytes, so that a collection keeps the binary; the hash need not be cached. "
             + "There is room for 64 pins including the app/<label> pins made by starts.",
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
         description: "Ask init to stop one cell. Give the incarnation from garden_cells or the start result, "
             + "or omit it to select the current occupant once. Root roles remain protected. "
             + "accepted reports acceptance and observedGone says whether inspection confirmed that incarnation "
             + "disappeared. Only a launch wait reports how it ended.",
         properties: ["cell": prop("integer", "the cell's index"), "incarnation": incarnationProp], required: ["cell"], readOnly: false),
    Tool(name: "garden_pause",
         description: "Pause a cell by its index: it runs no instruction, a loop that never yields included, and keeps everything "
             + "it holds, its memory, its capabilities and its tile on screen; what is sent to it, input among it, waits for its "
             + "resume. The cells it started run on. The roles of the root (the compositor, the gateway, the replicator, the GPU "
             + "cell, the source cell, the home) and init are refused. garden_cells says paused; garden_resume goes on, "
             + "garden_stop ends it. The result says what became of it.",
         properties: ["cell": prop("integer", "the cell's index"), "incarnation": incarnationProp], required: ["cell"], readOnly: false),
    Tool(name: "garden_resume",
         description: "Resume a cell garden_pause paused: it goes on where it was and takes what waited for it. The result says "
             + "what became of it.",
         properties: ["cell": prop("integer", "the cell's index"), "incarnation": incarnationProp], required: ["cell"], readOnly: false),
    Tool(name: "garden_stage",
         description: "Stage a root in the instance's boot space, its trial slot: the Bedrock binary it requires, the init that wires it, and "
             + "the compositor, the gateway (required), the replicator, the source cell, the GPU cell and the home it starts, each a hash in "
             + "the binary cache or a binary path, pushed first; the compositor, _build/apps/compositor.g.bin, draws with the "
             + "GPU cell, _build/apps/gpu.g.bin, so a root with a display owner also names its GPU cell and one without the GPU cell is "
             + "refused; the home, _build/apps/home.g.bin, hosts the desktop directly unless a separate compositor is named. "
             + "The result is the root's hash; the staged root runs only once "
             + "garden_try or garden_activate boots it.",
         properties: ["sv": prop("string", "Bedrock binary: _build/bedrock, or a hash"), "init": prop("string", "init: _build/apps/init.bin, or a hash"),
                      "compositor": prop("string", "the compositor's binary or hash"), "gateway": prop("string", "the gateway's binary or hash"),
                      "replicator": prop("string", "the replicator's binary or hash"),
                      "storeowner": prop("string", "the explicitly selected store owner's binary or hash"),
                      "quic": prop("string", "the QUIC provider binary or hash"),
                      "gardenap": prop("string", "the Garden AP client binary or hash"),
                      "vault": prop("string", "the vault binary or hash, which a root with gardenap needs"),
                      "clipboard": prop("string", "the session clipboard binary or hash"),
                      "fs": prop("string", "the local file service binary or hash"),
                      "fsclient": prop("string", "binary or hash granted the filesystem root"),
                      "source": prop("string", "the source cell's binary or hash"),
                      "gpu": prop("string", "the GPU cell's binary or hash"),
                      "home": prop("string", "the home's binary or hash; it can own the display directly"),
                      "llm": prop("string", "the llm cell's binary or hash, which needs fs and gpu (docs/llm_plan.md)")],
         required: ["sv", "init", "gateway"], readOnly: false),
    Tool(name: "garden_src",
         description: "An operation on the instance's source graph, which its source cell holds (docs/source.md 6): lang graph's, "
             + "with the instance's graph in place of a store file. args are the words after the operation, as garden src "
             + "takes them: " + sourceForms.filter { !projectOnly || projectSource.contains($0.op) }.map { ($0.op + " " + $0.words).trimmingCharacters(in: .whitespaces) }.joined(separator: "; ")
             + ". A where is a session, a ref or a commit's 64 digits. text supplies definitions for put and replace-all. "
             + (projectOnly ? "The operations that change it are refused here. " : sourceWrites + " ")
             + (projectOnly ? "" : graphOnly ? "import and export, which read and write a directory of the Mac, are refused here; "
                 : "import with a session replaces its whole tree with the directory's .g files, ignoring .base and leaving refs alone. "
                 + "Use a clean session on a commit, excluding mirror. "
                 + "With only a directory, import commits its .g files to main through the "
                 + "session mirror and exports main back into it; export writes the tree at where, main by default, into a "
                 + "directory, with its commit in .base; ")
             + "find returns definition heads. Add --refs for referring statements. "
             + "Use find main main for defaults. Use hash main <function> for its source hash, checked code hash and name. "
             + "The result is the output, then the diagnostics, then the status: 0, 1 "
             + "when the language reports what is wrong, 2 for a refusal, which is an error result, and 3 for a merge "
             + "session made, whose conflicts wait to be resolved.",
         properties: ["operation": ["type": "string", "enum": sourceForms.map { $0.op }.filter { projectOnly ? projectSource.contains($0) : !graphOnly || ($0 != "import" && $0 != "export") },
                                    "description": "the operation"],
                      "args": strings("the operation's words after it; a directory " + pathsAre),
                      "text": prop("string", "definitions for put or replace-all")],
         required: ["operation"], readOnly: false),
    Tool(name: "garden_blob",
         description: "A public blob of the instance, the bytes a blob constant names (docs/lang.md, \"Blobs\"). put keeps a file's "
             + "bytes in the instance; the result is their Blob ID in base58, which the same bytes always give, to write as "
             + "const NAME str = blob \"<id>\". read writes the bytes of the blob with that id to a file; the result is how many bytes.",
         properties: ["operation": ["type": "string", "enum": ["put", "read"], "description": "the operation"],
                      "path": prop("string", "the file put reads or read writes, " + pathsAre),
                      "id": prop("string", "read's Blob ID, base58")],
         required: ["operation", "path"], readOnly: false),
    Tool(name: "garden_threads",
         description: "The threads of Garden Home, the home's: each a conversation a person has in Home with an agent, which "
             + "you answer, kept by Home (docs/home.md 3). A line a thread: its number, its state (branch for 0, main, and 1, "
             + "stable, which are no conversations; open; landed; discarded), how many messages it has, how many of them "
             + "wait (the person's, after the last of an agent's or their own stop: no agent has answered them yet), the ref of the source "
             + "graph it names, where its changes land, the session its work goes into before a commit, which Home "
             + "shows as it is written, the branch it was started from, its ref's base, its name and its summary. The conversation "
             + "of a project's branch has no ref and no session, and garden_thread_files, garden_thread_file, garden_thread_edit and garden_thread_save "
             + "reach its files. Its messages wait only while the person lets agents edit that branch. Read a waiting thread with "
             + "garden_thread_read, answer with garden_thread_say. Refused when the instance has no home (home=<cell>).",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_thread_read",
         description: "A thread's messages, in order, from a sequence number: a line each, its sequence number, who wrote it "
             + "(person, agent, note: a note of Home's or one an agent added, card: an action an agent asks the person to "
             + "allow, stop: the person stopped the agent here), the author's name and the text; then the sequence number "
             + "after the last, where the next read starts. The person's messages after the last of an agent's or a stop wait "
             + "for your answer. What they asked before a stop is no longer asked for, unless they say so again.",
         properties: ["thread": prop("integer", "the thread's number, from garden_threads"),
                      "from": prop("integer", "the first message's sequence number; 0, the first, by default"),
                      "max": prop("integer", "how many at most; all by default")],
         required: ["thread"], readOnly: true),
    Tool(name: "garden_thread_say",
         description: "Add a message to a thread, as an agent: your answer to the person, which Home shows in the thread and "
             + "which ends their messages' wait; or, with note, a note, which says what was done and answers nothing. "
             + "The text is at most \(THREAD_TEXT_MAX) bytes. The result is the message's sequence number.",
         properties: ["thread": prop("integer", "the thread's number"), "text": prop("string", "the message"),
                      "author": prop("string", "the author's name, 1 to \(THREAD_AUTHOR_MAX) bytes: Claude; agent by default"),
                      "note": prop("boolean", "a note in place of an agent's message; false by default")],
         required: ["thread", "text"], readOnly: false),
    Tool(name: "garden_thread_set",
         description: "Name a thread, or give it a summary: a few words that say what the conversation is about, which Home "
             + "lists it by, below 64 bytes, or a sentence or two of where it stands, below 256.",
         properties: ["thread": prop("integer", "the thread's number"),
                      "which": ["type": "string", "enum": ["name", "summary"], "description": "what to set"],
                      "text": prop("string", "the name or the summary")],
         required: ["thread", "which", "text"], readOnly: false),
    Tool(name: "garden_thread_agent",
         description: "Say which agent answers the threads of the instance's Home, which its conversations name from then "
             + "until it is told otherwise; with no name, that none does. Home keeps it nowhere: say it again after Home started anew. "
             + "It means that the messages written there are answered, not that a request is being served now.",
         properties: ["name": prop("string", "the agent's name, 1 to \(THREAD_AGENT_MAX) bytes, one line: Claude; none for no agent")],
         required: [], readOnly: false),
    Tool(name: "garden_thread_activity",
         description: "Say what you are doing in an open thread now, a short line the person sees at the foot of the "
             + "conversation as you work (\"putting rsms.pong.ball\", \"building rsms.pong.main at thread-2\"), and the "
             + "thread is marked where Home lists threads; with no text, that you stopped. Say it as you go, a step at a "
             + "time, and stop it when you are done. Kept nowhere.",
         properties: ["thread": prop("integer", "the thread's number"),
                      "text": prop("string", "what you are doing, 1 to \(THREAD_ACTIVITY_MAX) bytes, one line; none when you stopped")],
         required: ["thread"], readOnly: false),
    Tool(name: "garden_thread_files",
         description: "The files and folders of the project's branch that a conversation without a ref belongs to, one folder at a time: "
             + "a line each, its name, then its size or folder. Refused unless the person pressed Let Agents Edit on the branch's page, "
             + "as garden_thread_file, garden_thread_edit and garden_thread_save are.",
         properties: ["thread": prop("integer", "the thread's number"),
                      "path": prop("string", "a folder in the branch, as notes/2026; the branch itself by default")],
         required: ["thread"], readOnly: true),
    Tool(name: "garden_thread_file",
         description: "Read a text file of a project's branch: its text, at most \(THREAD_FILE_MAX) bytes, its number of lines, its "
             + "revision, which garden_thread_save takes, and its Blob ID, by which a blob constant in G names an asset. Read a file of more than about 40 KB in parts, with line and count. A part comes "
             + "with the whole file's Blob ID but without a revision, so that it cannot be saved over the whole file: change that one with garden_thread_edit.",
         properties: ["thread": prop("integer", "the thread's number"), "path": prop("string", "the file in the branch, as app.g"),
                      "line": prop("integer", "the first line of a part, from 1"),
                      "count": prop("integer", "how many lines the part has; to the end of the file by default")],
         required: ["thread", "path"], readOnly: true),
    Tool(name: "garden_thread_edit",
         description: "Replace one piece of a file of a project's branch, which the person sees at once. The rest of the file stays as it is "
             + "at that moment, so it takes no revision and gives none. The result is the file's new Blob ID. Refused, with nothing saved, when old is not in the file or is there more than "
             + "once, and as a conflict when somebody saved the file at the same time: make the same edit again.",
         properties: ["thread": prop("integer", "the thread's number"), "path": prop("string", "the file in the branch, as app.g"),
                      "old": prop("string", "the text to replace, exactly as the file has it, with enough around it to be there once"),
                      "new": prop("string", "the text to put there; empty to remove old")],
         required: ["thread", "path", "old", "new"], readOnly: false),
    Tool(name: "garden_thread_save",
         description: "Save a file of a project's branch, whole, which the person sees at once. With the revision that "
             + "garden_thread_file gave, it replaces the file, and is refused as a conflict when somebody saved it since: read it again. "
             + "Without one it makes a new file, and is refused when the name exists. The result is the new revision and Blob ID.",
         properties: ["thread": prop("integer", "the thread's number"), "path": prop("string", "the file in the branch, as app.g"),
                      "text": prop("string", "the whole file, at most \(THREAD_FILE_MAX) bytes"),
                      "revision": prop("string", "the revision that was read; none for a new file")],
         required: ["thread", "path", "text"], readOnly: false),
    Tool(name: "garden_thread_tests",
         description: "The revision that a project's branch is at, how many test runs are left, and the results of the last ones on it, each with the "
             + "revision it was run at: how it ended, and what it printed or what is wrong with the source. Refused unless the person "
             + "pressed Let Agents Run Tests on the branch's page, as garden_thread_test and garden_thread_review are.",
         properties: ["thread": prop("integer", "the thread's number")], required: ["thread"], readOnly: true),
    Tool(name: "garden_thread_test",
         description: "Build a project's branch and run one program from it, then wait for its end. The revision is the one that garden_thread_tests "
             + "gives, and is refused if somebody saved since. The program gets \(TEST_SECONDS) seconds, \(TEST_MIB) MiB and no window, file or "
             + "network, so choose one that needs none and ends by itself. The result is of exactly that revision. Each call uses one of "
             + "the runs that the person allowed, also when the source does not build. Home runs one test at a time. The result's verdict says why a "
             + "run is no pass. In 'words:18 assert failed', "
             + "words is the function and 18 its 18th statement. Count only the outermost ones: no use line, and a loop, an if or a block "
             + "with all that is in it as one. A result can also name G files that are not in the standard layout, under unformatted. That "
             + "is a note and no failure. Nothing formats them for you, and a reviewed version stays as it is, so for those that you changed "
             + "ask garden_thread_layout, save what it gives, and test again before you ask for a review.",
         properties: ["thread": prop("integer", "the thread's number"), "program": prop("string", "the program's full name, as tests.greeting.main"),
                      "revision": prop("string", "the branch's revision")],
         required: ["thread", "program", "revision"], readOnly: false),
    Tool(name: "garden_thread_layout",
         description: "How a G file of a project's branch is written in the standard layout, for one that a test names under unformatted. It saves nothing: "
             + "you do. edits are for garden_thread_edit, one after the other in this order, each exactly as it is given. Where that is no less work the whole file comes as text, for "
             + "garden_thread_save with the revision beside it. No edits and no text means that the file is in that layout already. The Blob ID is of the standard layout, so the last edit or "
             + "the save gives the same one. All G files of the branch have to parse, and what is wrong is said otherwise. It uses no run, and is refused while a test runs: ask again when that has ended. "
             + "Each save makes a new revision, so lay out all files at one revision before you save, or ask for the revision again in between.",
         properties: ["thread": prop("integer", "the thread's number"), "path": prop("string", "the file in the branch, as src/app.g"),
                      "revision": prop("string", "the branch's revision, as garden_thread_tests gives it")],
         required: ["thread", "path", "revision"], readOnly: true),
    Tool(name: "garden_thread_test_stop",
         description: "Stop a test that is running on a project's branch.",
         properties: ["thread": prop("integer", "the thread's number"), "run": prop("integer", "the run's number")],
         required: ["thread", "run"], readOnly: false),
    Tool(name: "garden_thread_review",
         description: "Ask the person to review one revision of a project's branch, which a test ran at. They see the message and the "
             + "result of one run on the branch's page, the last at that revision unless you name another, and what else did not pass at it. Only they "
             + "can begin, finish or merge the review. A later request takes the place of this one.",
         properties: ["thread": prop("integer", "the thread's number"), "revision": prop("string", "the revision that was tested"),
                      "run": prop("integer", "the run whose result goes with it, one that ended at that revision; the last by default"),
                      "message": prop("string", "what changed and what the test shows, at most \(TEST_MESSAGE_MAX) bytes in \(TEST_MESSAGE_LINES) lines")],
         required: ["thread", "revision", "message"], readOnly: false),
    Tool(name: "garden_roots",
         description: "The instance's boot space: the roots in current, good and trial, each with its Bedrock binary, init, line and attempts, and "
             + "which one holds the running build, if any.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_try",
         description: "Boot a staged root beside the instance without changing it: a second instance, <instance>-try, incognito on a "
             + "clone of the instance's store image, booted from the boot space with system set to the root. End it with "
             + "garden_halt of <instance>-try.",
         properties: ["root": prop("string", "the root's hash"), "offscreen": prop("boolean", "no window; false by default"),
                      "buildport": prop("boolean", "false boots without the installation key and compiler, as a root using another Bedrock needs"),
                      "background": prop("boolean", "the window without the keyboard; false by default")],
         required: ["root"], readOnly: false),
    Tool(name: "garden_activate",
         description: "Make a root current and restart the instance into it, without a reboot of the VM: its cells end, the store is "
             + "flushed, Bedrock executes the root's Bedrock binary, which starts the root's init. For a G root it reports the commit, or just the send if an older gateway restarts before confirming. For a packaged root it returns once the restarted instance "
             + "answers: the root then declared good, or, when it failed twice and the instance fell back to good's root, an "
             + "error naming both.",
         properties: ["root": prop("string", "the root's hash, from garden_stage or garden_roots")], required: ["root"], readOnly: false),
    Tool(name: "garden_good",
         description: "Declare the root the instance was booted from, current, good: the root a failed root falls back to.",
         properties: [:], required: [], readOnly: false),
    Tool(name: "garden_cells",
         description: "The cells: index, incarnation (which of the cells that ran at that index this one is: give it to garden_stop, "
             + "garden_pause and garden_resume), name, state (runnable, waiting, paused, done, free), vCPU exits, what each holds "
             + "(the Display and the Input, the gateway, a client of the compositor), the exit code of one that ended, and its "
             + "program's share of memory: share, the cell whose share it is charged to (its own, or its spawner's), held_bytes, "
             + "what that share holds of every kind it counts, and limit_bytes, the most it may hold.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_caps",
         description: "A cell's capability table: each slot's kind (Memory, Channel, Space, Display, Input, Instance, Cell), rights, "
             + "object, size and, for a Channel, peer_object, the object of its other end: a capability whose object is that "
             + "one, in whichever cell's table, is to the other end; for a Cell, the cell it ends when dropped. Two "
             + "capabilities with one object, in any two tables, are to one thing, and holds is how many capabilities "
             + "name the object in all: every table's, those inside messages, and Bedrock's own, one for every cell that runs "
             + "from a binary's Memory object.",
         properties: ["cell": prop("integer", "the cell's index")], required: ["cell"], readOnly: true),
    Tool(name: "garden_spaces",
         description: "The store's spaces: index, id, blocks, generation, the owner's id (none for a space Bedrock made: a heap, a "
             + "default store, the boot space), whether it is new (made and not yet named by a commit) or being deleted, and, "
             + "while a capability names the space, its object and how many capabilities name it, in every cell's table and "
             + "inside messages. A cell holds the space when a slot of its table has that object (garden_caps).",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_tree",
         description: "What is on screen, as the compositor's scene of its last frame: the first thing to read, since it says what "
             + "is there and exactly where, a line a node, and a picture does not. A header line (the frame, the display's "
             + "size, tiles, clients, the pointer and the node under it, the focus, the grab, buttons, modifiers), then a line per "
             + "node in drawing order, indented by depth: cell/<cell>/node/<id>, its kind (group, box, cell, outline, glyph-run, surface: what is drawn over everything, a menu, canvas: a rectangle the program draws in freely, whose draws are no nodes), its origin on "
             + "the display, its size, the part the clip leaves visible, in units (a whole number, or one with up to two decimals), "
             + "the color of a box, outline or glyph-run node as 16 hex digits (AAAABBBBGGGGRRRR, binary16 linear Display P3), "
             + "\"image\" for a box an image fills, a box's or cell's corner radius, or that of a group's clip (radius r, or radii from the top left clockwise), a group's opacity when it has one (opacity o, 0 to 1), "
             + "a box's border (its width and color), the blur of a box that is a shadow, the text a glyph-run says (the UI kit's first run of a row says the row, "
             + "a row of more than 244 bytes going on in the run after; a run that says nothing is how many glyphs it has; either "
             + "between quotes, a quote, a backslash, a control character, a line separator and a character that shows nothing in it escaped with a backslash, as \\u{200b} where it has no letter), "
             + "and its flags (input, scroll, dim). A node is as its client put it; the positions are the compositor's.",
         properties: [:], required: [], readOnly: true),
    Tool(name: "garden_screenshot",
         description: "The display as a picture, to look at: the frame the Display's holder presented last, or a rectangle of it; when the "
             + "compositor draws on the window's WebGPU surface, the picture of the desktop it takes when the scene comes to rest, "
             + "waited for half a second at most, so a desktop in motion, or whose window is minimized or covered, is the picture "
             + "of its last rest, which latest past frame says. What another cell draws on that surface is in no picture. "
             + "Use it for layout, image content and clipped text. garden_tree gives node geometry, text and paint. "
             + "garden_pixels gives the 8-bit sRGB preview values for a small rectangle."
             + (graphOnly ? "" : " With save, a .tif or .tiff name writes the compositor's native linear Display P3 "
                 + "RGBA16Float pixels with associated alpha, including HDR values. Other names save an 8-bit sRGB PNG. "
                 + "Files are written to \(shots) at scale 1."),
         properties: ["x": prop("integer", "the rectangle's left, in the display's pixels; with y, w and h, or none of the four for the whole display"),
                      "y": prop("integer", "its top"), "w": prop("integer", "its width"), "h": prop("integer", "its height"),
                      "scale": prop("integer", "each pixel as scale by scale pixels of the picture, 1 to 8, 1 by default, for a small "
                                    + "rectangle, which is easier to look at larger; the picture is then at most 2000 a side")]
             .merging(graphOnly ? [:] : ["save": prop("string", "a name of letters, digits, \".\", \"_\" and \"-\": the picture is also written to "
                                   + "\(shots); .tif or .tiff saves float16, otherwise PNG, replacing a file of that name")]) { a, _ in a },
         required: [], readOnly: false),
    Tool(name: "garden_pixels",
         description: "A small rectangle of the SDR preview as text, one character per pixel, with an 8-bit sRGB legend "
             + "as RRGGBB: \"_\" is white, \"#\" black, a letter or digit each other colour. A row begins with its y; above the "
             + "rows a ruler marks every x that is a multiple of ten. Use this to compare a rendered image, glyph "
             + "or clipped edge with an SDR reference pixel for pixel. "
             + "A box's colour and size are in garden_tree. It costs about a token a pixel, so it is refused beyond "
             + "\(textShotW) wide, \(textShotH) high or \(textShotPixels) pixels, and for more than \(textShotMarks.count) colours besides "
             + "white and black (a photograph, a gradient, smoothed text). Read garden_tree first, look with "
             + "garden_screenshot second, and take this of the part still in doubt."
             + (graphOnly ? "" : " For native composited RGBA values, save a .tiff with garden_screenshot."),
         properties: ["x": prop("integer", "the rectangle's left, in the display's pixels"), "y": prop("integer", "its top"),
                      "w": prop("integer", "its width"), "h": prop("integer", "its height")],
         required: ["x", "y", "w", "h"], readOnly: true),
    Tool(name: "garden_console",
         description: "The last lines of the instance's console, a file on the Mac: the Linux kernel's, Bedrock's and the cells' lines.",
         properties: ["lines": prop("integer", "how many lines; 50 by default")], required: [], readOnly: true),
].filter { projectOnly ? projectTools.contains(String($0.name.dropFirst("garden_".count))) : $0.name != "garden_apps" || (!standalone && !graphOnly) }

func toolJSON(_ t: Tool) -> [String: Any] {
    var properties = t.properties
    if t.name != "garden_instances" && t.name != "garden_apps" {
        properties["instance"] = servedInstance.map { prop("string", "this server serves the instance \($0) alone: leave it out") } ?? instanceProperty
    }
    var schema: [String: Any] = ["type": "object", "properties": properties]
    if !t.required.isEmpty { schema["required"] = t.required }
    var out: [String: Any] = ["name": t.name, "description": t.description, "inputSchema": schema]
    if t.readOnly { out["annotations"] = ["readOnlyHint": true] }
    return out
}

// Why garden mcp graph does not serve a call that names a file or a
// directory of the Mac, or nil for one it serves.
func graphRefusal(_ name: String, _ a: Arguments) throws -> String? {
    if !graphOnly { return nil }
    if projectOnly, name == "garden_src", let op = try a.string("operation"), !projectSource.contains(op) {
        return "garden_src \(op) is not served here. This conversation is about a project, and garden_src only reads Garden's own source, with "
            + projectSource.joined(separator: ", ")
    }
    // Another ref or session is the work of another conversation.
    if projectOnly, name == "garden_src", let words = try a.strings("args"),
       let other = words.prefix(try a.string("operation") == "diff" ? 2 : 1).first(where: { !["main", "stable", "--pin"].contains($0) && bootSourceHash($0) == nil }) {
        return "\(oneLine(other)): this conversation reads Garden's source at main, stable or a hash"
    }
    if projectOnly, let thread = try a.int("thread"), thread != servedThread {
        return "thread \(thread) is another conversation. This one is thread \(servedThread), and nothing else is served here"
    }
    let why = "this server is a thread's agent's, garden mcp graph, which is kept from the Mac's files"
    switch name {
    case "garden_src":
        if let op = try a.string("operation"), op == "import" || op == "export" {
            return "garden_src \(op) reads or writes a directory of the Mac, and \(why): read and change the source with the "
                + "other operations, and build it at a where"
        }
    case "garden_blob":
        return "garden_blob reads or writes a file of the Mac, and \(why): name a blob by an id you were given"
    case "garden_input":
        if try a.string("file") != nil { return "garden_input's file is a file of the Mac, and \(why): give the events" }
    case "garden_screenshot":
        if try a.string("save") != nil { return "garden_screenshot's save writes a file of the Mac, and \(why): take the picture without it" }
    case "garden_push", "garden_load", "garden_stage", "garden_boot":
        return "\(name) reads binaries or a script from the Mac's files, and \(why): build and start a program with garden_run"
    default: break
    }
    return nil
}

// The refusal of an argument the tool's schema does not have, by its name,
// or nil when it has them all. Ignored, a summary given as summary in
// place of text was lost without a word; graphRefusal goes first, to say
// why graph mode leaves out the ones it does.
func unknownArgument(_ name: String, _ a: Arguments) -> String? {
    guard let t = tools.first(where: { $0.name == name }) else { return nil }
    let known = Array(t.properties.keys) + (name == "garden_instances" || name == "garden_apps" ? [] : ["instance"])
    guard let k = a.values.keys.sorted().first(where: { !known.contains($0) }) else { return nil }
    return "\(k): not an argument of \(name), which takes " + (known.isEmpty ? "none" : known.sorted().joined(separator: ", "))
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
    // An explicit null, Boolean or overflowing number must never select
    // a different cell. Keep the integer token out of Int and Double.
    func unsigned(_ key: String) throws -> UInt64? {
        guard let value = values[key] else { return nil }
        if let text = value as? String, let id = UInt64(text) { return id }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           !CFNumberIsFloatType(n), let id = n as? UInt64 { return id }
        throw RPCError(-32602, "\(key) must be an unsigned integer")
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
    // The instance a call is for: the one it names, "garden" by default; on
    // a server that serves one alone, that one, and a call naming another
    // is refused.
    var instance: String {
        get throws {
            let given = try string("instance")
            guard let only = servedInstance else { return given ?? "garden" }
            if let g = given, g != only { throw RPCError(-32602, "instance: this server serves \(only) alone, not \(g)") }
            return only
        }
    }
}

// A load's or a start's ram: the share of memory in MiB, 0 for init's, a half.
func ramMiB(_ a: Arguments) throws -> UInt32 {
    guard let n = try a.int("ram") else { return 0 }
    guard n > 0, n <= Int(UInt32.max), ramShareValid(UInt32(n)) else { throw RPCError(-32602, "ram: \(ramShareRule)") }
    return UInt32(n)
}

// A tool's result: the lines, a text, and structured, the same as JSON.
// A client shows a model one of the two, and Claude Code shows it the
// structured one when there is one: so structured holds everything of the
// lines that an agent acts on, an operation's output and not its status
// alone, or the tool gives none.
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
// program of the source tree, <namespace>.main: the
// script's words, and it is the script that
// says what is neither. It prints the path of the binary it wrote and, when
// it wrote none, why: what it has to say itself, or the compilers' and the
// linker's lines. A build that failed is a Failure whose message is those
// lines, so that they are the tool's error text; one that passed names the
// binary and its size.
//
// Standalone and graph builds use Source in the running instance.
let buildApp = "tools/build-app.sh"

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

// Keep the checkout and bundled paths for namespace defaults. An explicit
// function can also be a namespace name, so give it a separate path.
func programBinary(_ program: String, systemMain: (String) throws -> Bool) throws -> String {
    if !program.hasSuffix(".main") {
        let key = SHA256.hash(data: Data(program.utf8)).map { String(format: "%02x", $0) }.joined()
        return "entries/" + key + ".g.bin"
    }
    let namespace = program.split(separator: ".", omittingEmptySubsequences: false).dropLast().map(String.init)
    guard (1...8).contains(namespace.count), namespace.allSatisfy(lowerWord) else {
        throw Failure("\(program): invalid program namespace")
    }
    let path = namespace.joined(separator: "/")
    if namespace.count > 1 {
        let leaf = namespace.dropFirst().joined(separator: ".")
        let boot = [
            "home": "home", "compositor": "compositor", "gateway": "gateway", "gpu": "gpu",
            "ap": "gardenap", "quic": "quicprovider", "clipboard": "clipboard", "vault": "vault",
            "fs": "fs", "fs.peer": "fspeer", "fs.transport": "fstransport", "replicator": "replicator",
        ]
        switch namespace.first {
        case "sys":
            if let installed = boot[leaf] { return "apps/" + installed + ".g.bin" }
        case "apps":
            if let system = boot.first(where: { $0.value == leaf })?.key, try systemMain(system) { break }
            return path + ".g.bin"
        case "tests": return path + ".g.bin"
        default: break
        }
    }
    return "programs/" + path + ".g.bin"
}

func buildByItself(_ c: Connection, app: String) throws -> BuildResult {
    return try exportAndBuild(c, app: app, at: "main", src: home + "/src", out: home + "/_build")
}

// A source hash selects its verified closure by itself. Named programs
// select a ref, session or commit, also used as a directory by buildAt.
func pinnedRoot(_ app: String, at: String) throws -> String? {
    if let hash = try? parseHash(app) {
        guard at == "main" else { throw Failure("a pinned program is selected by its source hash alone") }
        return hashHex(hash[...])
    }
    if at.isEmpty || at.utf8.count > 64 || at.hasPrefix("-") || !at.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }) {
        throw Failure("\(at): not a ref's, a session's or a commit's name: 1 to 64 of a-z, 0-9 and -")
    }
    return nil
}

// Mirror the selected snapshot and export its guest-built binary beside the mirror.
func buildAt(_ c: Connection, app: String, at: String) throws -> BuildResult {
    if let root = try pinnedRoot(app, at: at) {
        let base = home + "/pins/" + root
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return try exportAndBuild(c, app: root, at: root, src: base + "/src", out: base, pinned: true)
    }
    let base = home + "/at/" + at
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    return try exportAndBuild(c, app: app, at: at, src: base + "/src", out: base)
}

// Keep resolution, checked build and label replacement in one gateway turn.
func runAt(_ c: Connection, program: String, at: String, client: Bool, watch: Bool) throws -> StartResult {
    let root = try pinnedRoot(program, at: at)
    let label = root.map { "source-" + $0 } ?? (program + "@" + at)
    // The label names the program and the ref to whoever reads the cells (Home's run rows), so it
    // must be shorter than the inspector's record holds: a name that fills the field may be cut,
    // and is read as a label alone (sys.home.real.runlabel).
    guard label.utf8.count < INSPECT_NAME_MAX - 1 else {
        throw Failure("the program and ref exceed the \(INSPECT_NAME_MAX - 2)-byte run label limit, less than what the inspector shows of a cell's name. Run its installed source hash or use garden start with a shorter label.")
    }
    var selection = SourceRequest(kind: SOURCE_BUILD, flags: SOURCE_LINK, at: root ?? at)
    if root != nil {
        selection.flags |= SOURCE_BUILD_PINNED
    } else {
        selection.name = program
    }
    return try start(c, hash: program, label: label, client: client, discard: false, selection: selection, watch: watch)
}

// Export the mirror and binary from the same immutable graph snapshot.
func exportAndBuild(_ c: Connection, app: String, at point: String, src: String, out: String, pinned: Bool = false) throws -> BuildResult {
    let start = DispatchTime.now().uptimeNanoseconds
    // The directory's lock, flock's, which the kernel drops with the
    // descriptor however this process ends.
    let lockFd = open(src + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
    if lockFd < 0 || flock(lockFd, LOCK_EX) != 0 { throw Failure("cannot lock \(src).lock: \(String(cString: strerror(errno)))") }
    defer { close(lockFd) }
    let part = src + ".part"
    var said: [UInt8] = []
    var wrong: [UInt8] = []
    // The export goes to a new directory, which then takes the last one's
    // place whole. removeItem takes a link for itself, its target left alone;
    // a src.part a build cut short left goes first, and mirror export refuses
    // any link placed inside the new directory.
    try? FileManager.default.removeItem(atPath: part)
    var root: [UInt8] = []
    if !pinned {
        var hash: [UInt8] = []
        let status = try sourceRequest(c, SourceRequest(kind: SOURCE_HASH, at: point),
                                       out: { hash += $0 }, err: { wrong += $0 })
        guard status == 0 else { throw Failure("\(app) at \(point): " + sourceReason(c, status, wrong)) }
        root = try parseHash(String(decoding: hash, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let status = try mirrorExport(c, at: point, dir: part, contents: pinned ? .installedProgram : .buildSource, root: root,
                                  out: { said += $0 }, err: { wrong += $0 })
    if status != 0 {
        throw Failure("the export of \(point) into \(part) ended with status \(status):\n" + sourceReason(c, status, wrong))
    }
    try? FileManager.default.removeItem(atPath: src)
    do { try FileManager.default.moveItem(atPath: part, toPath: src) } catch {
        throw Failure("cannot put the export of \(point) at \(src): \(error.localizedDescription)")
    }
    let name = pinned ? "" : app
    let relative = pinned ? "program.g.bin" : try programBinary(app) { leaf in
        try graphSystemMain(c, at: point, root: root, leaf: leaf)
    }
    let path = URL(fileURLWithPath: out).appendingPathComponent(relative)
    var contents: [UInt8] = []
    var overflow = false
    let request = SourceRequest(kind: SOURCE_BUILD, flags: pinned ? SOURCE_BUILD_PINNED : SOURCE_IF_ROOT,
                                base: root, at: point, name: name)
    let built = try sourceRequest(c, request, out: { part in
        if part.count > BINARY_MAX - contents.count { overflow = true }
        else { contents += part }
    }, err: { wrong += $0 })
    guard built == 0 else { throw Failure("guest build failed (status \(built)): " + sourceReason(c, built, wrong)) }
    guard !overflow && !contents.isEmpty else { throw Failure("invalid source build size") }
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contents).write(to: path, options: .atomic)
    // the export's line names the directory it wrote, which is src now
    let exported = String(decoding: said, as: UTF8.self).split(separator: "\n")
        .map { $0.replacingOccurrences(of: "garden: " + part + " is", with: "garden: " + src + " is") }
    return BuildResult(lines: exported, binary: path.path, bytes: contents.count,
                       ms: (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
}

// Whether a flat image has a blob manifest (cell/assets.h), which init
// supplies: run.sh and host/web/mkcpio.sh ask before choosing a boot with init.
func executableHasBlobs(_ image: Data) throws -> Bool {
    try image.withUnsafeBytes { buffer in
        var manifest = cell_asset_manifest()
        guard cell_assets(buffer.bindMemory(to: UInt8.self).baseAddress, UInt64(buffer.count), &manifest) != 0 else {
            throw Failure("invalid executable blob manifest")
        }
        return manifest.slots != nil
    }
}

// The script with its words, as a child in the directory; said is its name in a failure.
func runBuild(_ script: String, _ arguments: [String], app: String, in directory: String, said: String) throws -> BuildResult {
    let start = DispatchTime.now().uptimeNanoseconds
    let lines = try commandLines("/bin/sh", [script] + arguments, in: directory, said: "\(said) \(app)")
    let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    guard let binary = lines.last,
          let bytes = (try? FileManager.default.attributesOfItem(atPath: binary.hasPrefix("/") ? binary : directory + "/" + binary))?[.size] as? Int else {
        throw Failure((["\(said) \(app) exited 0 and its last line names no binary:"] + lines).joined(separator: "\n"))
    }
    return BuildResult(lines: Array(lines.dropLast()), binary: binary, bytes: bytes, ms: ms)
}

// Consume the output before waiting so a child can write more than a pipe holds.
func commandLines(_ executable: String, _ arguments: [String], in directory: String, said: String) throws -> [String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = arguments
    p.currentDirectoryURL = URL(fileURLWithPath: directory)
    let pipe = Pipe()
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = pipe
    p.standardError = pipe
    // The termination handler avoids the polling delay of waitUntilExit on the build path.
    let ended = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in ended.signal() }
    do { try p.run() } catch { throw Failure("cannot run \(said): \(error)") }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    ended.wait()
    let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
    if p.terminationStatus != 0 {
        throw Failure((["\(said) exited \(p.terminationStatus):"] + lines).joined(separator: "\n"))
    }
    return lines
}

func namespaceMains(_ tree: String) throws -> Set<String> {
    Set(try commandLines(repo + "/_build/lang", ["mains", tree], in: tree, said: "lang mains"))
}

// The incarnation a stop, a pause or a resume names (cell/agent.h, struct
// agent_target): the tools' property, the argument read, and a start's
// result with the incarnation init returned for that start.
let incarnationProp = prop("integer", "the cell's incarnation, as garden_cells or the cell's start said it; left out, whichever cell is at the index")

func incarnationArg(_ a: Arguments) throws -> UInt64? {
    guard let id = try a.unsigned("incarnation") else { return nil }
    guard id != 0 else { throw RPCError(-32602, "incarnation must be positive") }
    return id
}

func cellJSON(_ c: CellInfo) -> [String: Any] {
    return ["index": Int(c.index), "incarnation": c.incarnation, "name": c.name, "state": c.stateName,
            "exits": Int(c.exits), "holds": c.holds, "code": Int(c.code),
            "share": Int(c.share), "held_bytes": Int(c.held), "limit_bytes": Int(c.limit)]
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

// A number of scene units for JSON: a whole one as an integer, another to two decimals.
func unitsJSON(_ v: Float) -> Any {
    if !v.isFinite { return NSNull() }
    if v == v.rounded() && abs(v) < 1e9 { return Int(v) }
    return (Double(v) * 100).rounded() / 100
}

func treeHeaderJSON(_ h: TreeHeader) -> [String: Any] {
    func ref(_ cell: UInt32, _ node: UInt32) -> Any { node == 0 ? NSNull() : "cell/\(cell)/node/\(node)" }
    return ["frame": Int(h.frame), "nodes": Int(h.count), "truncated": h.truncated, "display": "\(h.w)x\(h.h)", "tiles": Int(h.tiles),
            "clients": Int(h.clients), "pointer": [unitsJSON(h.pointerX), unitsJSON(h.pointerY)], "cursor_shown": h.cursorShown,
            "under": ref(h.underCell, h.underNode), "focus": ref(h.focusCell, h.focusNode), "grab": ref(h.grabCell, h.grabNode),
            "buttons": Int(h.buttons), "modifiers": Int(h.modifiers), "write_us": Int(h.writeUs)]
}

func rootJSON(_ r: RootInfo) -> [String: Any] {
    var out: [String: Any] = ["slot": r.name, "booted": r.booted, "root": r.isRoot]
    if let v = r.otherVersion { out["version"] = Int(v) } // a slot this Bedrock does not boot
    if r.isRoot {
        out["hash"] = r.root
        if r.sourceRoot { out["binding"] = hashHex(r.binding) }
        out["attempts"] = Int(r.attempts)
        out["sv"] = r.bedrock
        out["init"] = r.initBinary
        out["line"] = r.words
    }
    return out
}

func instanceJSON(_ i: InstanceInfo) -> [String: Any] {
    var out: [String: Any] = ["name": i.name, "running": i.running]
    if let pid = i.pid { out["pid"] = Int(pid) }
    if let us = i.pongUs { out["pong_us"] = Int(us) }
    return out
}

// ---- The apps ----------------------------------------------------------------

// A repository app is a C source file or a qualified G program. Each row
// carries its binary path and the first sentence of its source comment.
struct AppInfo {
    let source: String
    let binary: String
    let bytes: Int? // nil when the binary is not built
    let description: String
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
        if let colon = line.range(of: ": "), ["apps/", "sys.", "tests/", "tests."].contains(where: line.hasPrefix), words.isEmpty {
            line = String(line[colon.upperBound...])
        }
        words += (words.isEmpty ? "" : " ") + line
        if let end = words.range(of: ". ") ?? (words.hasSuffix(".") ? words.index(before: words.endIndex)..<words.endIndex : nil) {
            return String(words[..<end.upperBound]).trimmingCharacters(in: .whitespaces)
        }
    }
    return String(words.prefix(240))
}

// C sources and G programs present in the repository.
func apps() throws -> [AppInfo] {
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
    }
    let tree = repo + "/src"
    let mains = try namespaceMains(tree)
    for program in mains.sorted() {
        let path = tree + "/" + program.dropLast(5).replacingOccurrences(of: ".", with: "/") + ".g"
        let binary = "_build/" + (try programBinary(program) { mains.contains("sys." + $0 + ".main") })
        list.append(AppInfo(source: program, binary: binary, bytes: size(binary),
                            description: appDescription(text: namespaceComment(path))))
    }
    return list
}

// The legacy apps/<leaf> output is reserved when sys.<leaf>.main exists.
func graphSystemMain(_ c: Connection, at: String, root: [UInt8], leaf: String) throws -> Bool {
    let request = SourceRequest(kind: SOURCE_SHOW, flags: SOURCE_IF_ROOT,
                                base: root, at: at, name: "sys." + leaf + ".main")
    var bytes: [UInt8] = [], error: [UInt8] = []
    let status = try sourceRequest(c, request, out: { bytes += $0 }, err: { error += $0 })
    if status == 2 { return false } // no definition at this name
    guard status == 0 else { throw Failure(sourceReason(c, status, error)) }
    let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
    return lines.first(where: { !$0.hasPrefix("--") })?.split(separator: " ").first == "fn"
}

// A started cell's first frame, for a client, and its end within wait
// seconds, added to the start's result.
func followStart(_ c: Connection, cell: UInt32, incarnation: UInt64, client: Bool, name: String, wait: Double, lines: [String], structured: [String: Any]) throws -> ToolResult {
    let result = try observeStart(c, cell: cell, incarnation: incarnation, client: client, name: name, wait: wait)
    // Never reuse a stream with an unfinished TREE or an abandoned watch.
    if result.inspectionError?.lost == true || (wait > 0 && result.end == nil) {
        held.removeValue(forKey: c.instance.name)
        close(c.fd)
    }
    var lines = lines
    var structured = structured
    if let error = result.inspectionError {
        lines.append("first-frame inspection failed: " + error.message)
        structured["inspectionError"] = error.message
    } else if client {
        if let f = result.frame {
            lines.append(f.line)
            structured["first_frame"] = Int(f.frame)
            structured["first_frame_us"] = Int(f.us)
            structured["shown"] = f.shown
        } else {
            lines.append("no frame with cell \(cell) in it within 2 s")
        }
    }
    if wait > 0 {
        if let x = result.end {
            lines.append(x.line)
            structured["how"] = x.how
            structured["code"] = Int(x.code)
            structured["start"] = x.start
        } else {
            structured["outcomeUnknown"] = true
            lines.append("outcome unknown for cell \(cell), incarnation \(incarnation), within \(wait) s")
        }
    }
    return ToolResult(lines: lines, structured: structured)
}

// An instance of another machine boots the system it holds, and stays up
// when this server ends: it belongs to its host.
func bootRemote(_ host: String, _ instance: Instance, _ a: Arguments) throws -> ToolResult {
    var words: [String] = []
    if let root = try a.string("system") { words.append("system=" + root) }
    for key in ["offscreen", "background", "incognito"] where try a.bool(key) ?? false { words.append(key + "=1") }
    // A host shows no window unless asked.
    if try a.bool("offscreen") == false, try a.bool("background") != true { words.append("display=1") }
    if try a.bool("buildport") == false { words.append("buildport=0") }
    let taken = ["instance", "system", "offscreen", "background", "incognito", "buildport"]
    if let k = a.values.keys.sorted().first(where: { !taken.contains($0) }) {
        throw RPCError(-32602, "\(k): a boot on another machine starts the system its instance holds")
    }
    let lines = try askHost(host, ["boot", instance.there] + words)
    if let old = held.removeValue(forKey: instance.name) { close(old.fd) }
    return ToolResult(lines: lines, structured: ["instance": instance.name])
}

func runTool(_ name: String, _ a: Arguments) throws -> ToolResult {
    switch name {
    case "garden_boot":
        let instance = try Instance(try a.instance)
        if let host = instance.host { return try bootRemote(host, instance, a) }
        let binaries = try a.strings("binaries") ?? []
        var spec = BootSpec()
        spec.binaries = binaries
        spec.buildPort = try a.bool("buildport") ?? true
        let gateway = try a.int("gateway")
        if !binaries.isEmpty && gateway == nil { throw RPCError(-32602, "gateway: the cell that serves this port") }
        if let root = try a.string("system") { spec.options.append("system=" + root) }
        for key in ["gateway", "compositor", "gpu", "home", "frames"] {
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
        return ToolResult(lines: (r.created.map { ["created \($0), the instance's own store, sparse, 1 TiB"] } ?? [])
                              + ["\(instance.name) is up as pid \(r.pid) after \(r.ms) ms; pong in \(r.us) us", "console:"]
                              + consoleTail(instance, 20).map { "  " + $0 },
                          structured: ["instance": instance.name, "pid": Int(r.pid), "boot_ms": Int(r.ms), "pong_us": Int(r.us)])
    case "garden_halt":
        let name = try a.instance
        if let host = try Instance(name).host {
            if let c = held.removeValue(forKey: name) { close(c.fd) }
            return ToolResult(lines: try askHost(host, ["halt", Instance(name).there]))
        }
        let c = try connection(name)
        held.removeValue(forKey: name) // halt closes it, whatever happens
        booted.remove(name)
        try halt(c)
        return ToolResult(lines: ["\(name) halted", "console:"] + consoleTail(c.instance, 20).map { "  " + $0 })
    case "garden_apps":
        let list = try apps()
        return ToolResult(lines: list.map { "\($0.source): \($0.description) Binary \($0.binary), " + ($0.bytes.map { "\($0) bytes." } ?? "not built.") },
                          structured: ["apps": list.map { ["source": $0.source, "description": $0.description,
                                                           "binary": $0.binary, "built": $0.bytes != nil, "bytes": $0.bytes ?? 0] as [String: Any] }])
    case "garden_instances":
        if let host = try a.string("host") { return ToolResult(lines: try remoteInstances(host)) }
        let list = try instances(held: held).filter { servedInstance == nil || $0.name == servedInstance }
        return ToolResult(lines: list.isEmpty ? ["no instances under \(home)"] : list.map { $0.line },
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
        guard let app = try a.string("app") else { throw RPCError(-32602, "app: apps/<name>.c, tests/<name>.c, <namespace>.main") }
        let at = try a.string("where")
        let point = at ?? ((try? parseHash(app)) != nil ? "main" : nil)
        if point == nil && graphOnly { throw RPCError(-32602, "where: a ref or a session for a named program of the instance's source graph") }
        let r = try point.map { try buildAt(try connection(try a.instance), app: app, at: $0) }
            ?? (standalone ? try buildByItself(try connection(try a.instance), app: app) : try build(app: app))
        return ToolResult(lines: r.lines + [r.line], structured: ["binary": r.binary, "bytes": r.bytes, "ms": Int(r.ms), "lines": r.lines])
    case "garden_run":
        guard let program = try a.string("program") else { throw RPCError(-32602, "program: a function name or installed source hash") }
        let c = try connection(try a.instance, probe: false)
        let wait = try a.double("wait") ?? 0
        let client = try a.bool("client") ?? false
        let at = try a.string("where") ?? "main"
        let r = try runAt(c, program: program, at: at, client: client, watch: wait > 0)
        return try followStart(c, cell: r.cell, incarnation: r.incarnation, client: client, name: r.label, wait: wait,
                               lines: r.lines,
                               structured: ["incarnation": r.incarnation, "cell": Int(r.cell), "label": r.label, "hash": r.hash])
    case "garden_load":
        let c = try connection(try a.instance)
        guard let binary = try a.string("binary") else { throw RPCError(-32602, "binary: the path") }
        let wait = try a.double("wait") ?? 0
        let client = try a.bool("client") ?? false
        let r = try load(c, binary: binary, client: client, discard: try a.bool("discard") ?? false, clipboard: try a.bool("clipboard") ?? false, vault: try a.bool("vault") ?? false, ramMiB: try ramMiB(a), watch: wait > 0)
        return try followStart(c, cell: r.cell, incarnation: r.incarnation, client: client, name: r.name, wait: wait, lines: [r.line],
                               structured: ["incarnation": r.incarnation, "cell": Int(r.cell), "name": r.name, "bytes": r.bytes, "us": Int(r.us)])
    case "garden_push":
        guard let binary = try a.string("binary") else { throw RPCError(-32602, "binary: the path") }
        let r = try push(try connection(try a.instance), binary: binary)
        return ToolResult(lines: [r.line], structured: ["hash": r.hash, "bytes": r.bytes, "stored": r.stored, "us": Int(r.us)])
    case "garden_start":
        let c = try connection(try a.instance)
        guard let hash = try a.string("hash") else { throw RPCError(-32602, "hash: a digest or full program name") }
        guard let label = try a.string("label") else { throw RPCError(-32602, "label: the cell's name") }
        let wait = try a.double("wait") ?? 0
        let client = try a.bool("client") ?? false
        let r = try start(c, hash: hash, label: label, client: client, discard: try a.bool("discard") ?? false, clipboard: try a.bool("clipboard") ?? false, vault: try a.bool("vault") ?? false, ramMiB: try ramMiB(a), watch: wait > 0)
        return try followStart(c, cell: r.cell, incarnation: r.incarnation, client: client, name: r.label, wait: wait, lines: r.lines,
                               structured: ["incarnation": r.incarnation, "cell": Int(r.cell), "label": r.label, "us": Int(r.us)])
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
        guard let index = try a.unsigned("cell"), let cell = UInt32(exactly: index) else {
            throw RPCError(-32602, "cell must be a slot index")
        }
        let incarnation = try incarnationArg(a)
        let c = try connection(try a.instance)
        let r = try stop(c, cell: cell, incarnation: incarnation, seconds: 2)
        var data: [String: Any] = ["cell": cell, "incarnation": r.incarnation, "accepted": true, "observedGone": r.observedGone]
        if let error = r.inspectionError {
            data["inspectionError"] = error.message
            if error.lost { drop(c.instance.name, error.message) }
        }
        return ToolResult(lines: [r.line], structured: data)
    case "garden_pause", "garden_resume":
        let c = try connection(try a.instance)
        guard let cell = try a.int("cell"), cell >= 0, cell <= Int(UInt32.max) else { throw RPCError(-32602, "cell: the index") }
        let r = try pause(c, cell: UInt32(cell), incarnation: try incarnationArg(a) ?? 0, resume: name == "garden_resume")
        return ToolResult(lines: [r.line], structured: ["cell": cell, "paused": r.paused, "changed": r.changed])
    case "garden_stage":
        let gateway = try a.string("gateway")
        guard let bedrock = try a.string("sv"), let initBinary = try a.string("init"), gateway != nil else {
            throw RPCError(-32602, "sv, init and gateway")
        }
        var roles: [(key: String, binary: String)] = []
        for k in ["compositor", "gateway", "replicator", "source", "gpu", "home", "quic", "gardenap", "clipboard", "fs", "fsclient", "vault", "storeowner", "llm"] { if let x = try a.string(k) { roles.append((key: k, binary: x)) } }
        let r = try stage(try connection(try a.instance), bedrock: bedrock, initBinary: initBinary, roles: roles)
        return ToolResult(lines: r.trial.lines + ["staged the root \(r.trial.root) in \(r.us) us"], structured: ["root": r.trial.root])
    case "garden_src":
        // garden src's words, its output and its diagnostics, which come back
        // whole; the status, an error for 2 or a refusal below 0.
        guard let op = try a.string("operation"), sourceForms.contains(where: { $0.op == op }) else {
            throw RPCError(-32602, "operation: one of " + sourceForms.map { $0.op }.joined(separator: ", "))
        }
        let text = try a.string("text")
        if text != nil && op != "put" && op != "replace-all" { throw RPCError(-32602, "this operation does not accept text") }
        let words = try a.strings("args") ?? []
        let form = sourceForms.first { $0.op == op }?.words ?? ""
        // args are the words after the operation. A model often starts them
        // with the operation itself, which is also a name a session or a ref
        // may have (docs/source.md 6): a call that fails with it there says so.
        let repeated = words.first == op ? "args are the words after \(op), without \(op) itself: " + (form.isEmpty ? "none" : form) : nil
        let plan: SourcePlan?
        do {
            plan = try sourcePlan(op, words, text: { Array((text ?? "").utf8) })
        } catch let e as Failure {
            throw Failure(e.message + (repeated.map { "; " + $0 } ?? ""))
        }
        guard let plan else { throw RPCError(-32602, repeated ?? "args: \(op)'s words, " + (form.isEmpty ? "none" : form)) }
        let c = try connection(try a.instance, probe: !plan.isBuild)
        var out: [UInt8] = []
        var err: [UInt8] = []
        let status = try sourceRun(c, plan, out: { out += $0 }, err: { err += $0 })
        var lines: [String] = []
        var structured: [String: Any] = ["status": Int(status)]
        for (b, key) in [(out, "output"), (err, "diagnostics")] where !b.isEmpty {
            var s = String(decoding: b, as: UTF8.self)
            while s.hasSuffix("\n") { s.removeLast() }
            lines.append(s)
            structured[key] = s
        }
        if status == 2, let r = repeated {
            lines.append(r)
            structured["diagnostics"] = (structured["diagnostics"] as? String).map { $0 + "\n" + r } ?? r
        }
        lines.append(status < 0 ? "status \(status): " + sourceRefusal(c, status) : "status \(status)")
        return ToolResult(lines: lines, structured: structured, isError: status == 2 || status < 0)
    case "garden_blob":
        // put: a file's bytes kept, their id; read: a blob's bytes into a file, their count.
        guard let op = try a.string("operation"), op == "put" || op == "read" else { throw RPCError(-32602, "operation: put or read") }
        guard let path = try a.string("path") else { throw RPCError(-32602, "path: the file") }
        if op == "put" {
            if try a.string("id") != nil { throw RPCError(-32602, "id: read's, not put's") }
            if path == "-" { throw RPCError(-32602, "path: a file of the Mac") }
            let put = try blobPutFile(try connection(try a.instance), path)
            return ToolResult(lines: ["\(put.id): \(put.bytes) bytes of \(path)"], structured: ["id": put.id, "bytes": put.bytes])
        }
        guard let id = try a.string("id") else { throw RPCError(-32602, "id: the Blob ID, base58") }
        // Into a file of its own beside the destination, which takes the
        // destination's place once every byte is there and makes the id: a
        // read that fails leaves what path held. A link is followed, and a
        // file that is there keeps its mode and must be one this may write.
        var target = path
        if let real = realpath(path, nil) {
            target = String(cString: real)
            free(real)
        }
        let mask = umask(0)
        umask(mask)
        var mode = 0o666 & ~mask
        var info = stat()
        if stat(target, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, access(target, W_OK) == 0 else { throw Failure("\(path): cannot write the file") }
            mode = info.st_mode & 0o7777
        }
        var part = Array((target + ".XXXXXX").utf8CString)
        let fd = mkstemp(&part)
        guard fd >= 0 else { throw Failure("\(path): cannot write the file") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let count: Int
        do {
            count = try blobRead(try connection(try a.instance), id) { try file.write(contentsOf: Data($0)) }
            guard fchmod(fd, mode) == 0, rename(part, target) == 0 else { throw Failure("\(path): cannot write the file") }
        } catch {
            unlink(part)
            throw error
        }
        return ToolResult(lines: ["\(path): \(count) bytes of \(id)"], structured: ["bytes": count])
    case "garden_threads":
        let list = try threads(try connection(try a.instance)).filter { !projectOnly || Int($0.number) == servedThread }
        return ToolResult(lines: list.map { $0.line } + ["\(list.count) threads"], structured: ["threads": list.map { $0.json }])
    case "garden_thread_read":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        let from = try a.int("from") ?? 0
        let max = try a.int("max") ?? Int(UInt32.max)
        if from < 0 || from > Int(UInt32.max) || max < 0 || max > Int(UInt32.max) { throw RPCError(-32602, "from and max: counts") }
        let r = try threadRead(try connection(try a.instance), thread: UInt32(thread), first: UInt32(from), max: UInt32(max))
        // A read that starts later leaves something between that was not read.
        if let t = servedTurn, t.field("thread") == String(thread), from <= Int(t.read), r.next > t.read { try t.add("read \(r.next)") }
        return ToolResult(lines: r.messages.map { $0.line } + ["thread \(thread): \(r.messages.count) messages from \(from); the next is \(r.next)"],
                          structured: ["thread": thread, "messages": r.messages.map { $0.json }, "next": Int(r.next)])
    case "garden_thread_say":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let text = try a.string("text") else { throw RPCError(-32602, "text: the message") }
        let n = try threadSay(try connection(try a.instance), thread: UInt32(thread), text: text, author: try servedTurn?.field("author") ?? a.string("author") ?? "agent",
                              note: try a.bool("note") ?? false)
        return ToolResult(lines: ["thread \(thread): message \(n)"], structured: ["thread": thread, "sequence": Int(n)])
    case "garden_thread_set":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let which = try a.string("which"), which == "name" || which == "summary" else { throw RPCError(-32602, "which: name or summary") }
        guard let text = try a.string("text") else { throw RPCError(-32602, "text: the name or the summary") }
        try threadSet(try connection(try a.instance), thread: UInt32(thread), which: which == "name" ? THREAD_NAME : THREAD_SUMMARY, text: text)
        return ToolResult(lines: ["thread \(thread): \(which) set"])
    case "garden_thread_agent":
        let agent = try a.string("name")
        try threadAgent(try connection(try a.instance), name: agent)
        return ToolResult(lines: [agent.map { "\($0) answers the threads" } ?? "no agent answers the threads"])
    case "garden_thread_activity":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        let text = try a.string("text")
        try threadActivity(try connection(try a.instance), thread: UInt32(thread), text: text)
        return ToolResult(lines: ["thread \(thread): " + (text.map { "doing: " + $0 } ?? "no activity")])
    case "garden_thread_files":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        let list = try threadFiles(try connection(try a.instance), thread: UInt32(thread), folder: try a.string("path") ?? "")
        return ToolResult(lines: list.map { "\(oneLine($0.name)): " + ($0.folder ? "folder" : "\($0.size) bytes") } + ["\(list.count) entries"],
                          structured: ["files": list.map { ["name": $0.name, "size": $0.size, "folder": $0.folder] as [String: Any] }])
    case "garden_thread_file":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let path = try a.string("path") else { throw RPCError(-32602, "path: the file in the branch") }
        let r = try threadFile(try connection(try a.instance), thread: UInt32(thread), path: path)
        guard let text = String(validatingUTF8: r.bytes.map { CChar(bitPattern: $0) } + [0]), text.utf8.count == r.bytes.count else {
            throw Failure("\(oneLine(path)): \(r.bytes.count) bytes that are not text")
        }
        let first = try a.int("line"), count = try a.int("count")
        let blob = blobID(length: r.bytes.count, sha256: Array(SHA256.hash(data: r.bytes)))
        if first == nil && count == nil {
            return ToolResult(lines: ["revision \(r.revision), blob \(blob)", text],
                              structured: ["path": path, "revision": r.revision, "blob": blob, "lines": fileLines(r.bytes).count, "text": text])
        }
        let part = try filePart(r.bytes, line: first ?? 1, count: count)
        return ToolResult(lines: ["from line \(first ?? 1) of \(part.lines), blob \(blob) for the whole file", part.text],
                          structured: ["path": path, "blob": blob, "line": first ?? 1, "lines": part.lines, "text": part.text])
    case "garden_thread_edit":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let path = try a.string("path") else { throw RPCError(-32602, "path: the file in the branch") }
        guard let old = try a.string("old") else { throw RPCError(-32602, "old: the text to replace") }
        guard let new = try a.string("new") else { throw RPCError(-32602, "new: the text to put there") }
        let blob = try threadEdit(try connection(try a.instance), thread: UInt32(thread), path: path, old: old, new: new)
        return ToolResult(lines: ["\(oneLine(path)): saved, blob \(blob)"], structured: ["path": path, "blob": blob])
    case "garden_thread_save":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let path = try a.string("path") else { throw RPCError(-32602, "path: the file in the branch") }
        guard let text = try a.string("text") else { throw RPCError(-32602, "text: the whole file") }
        let bytes = Array(text.utf8)
        let revision = try threadSave(try connection(try a.instance), thread: UInt32(thread), path: path, bytes: bytes,
                                      revision: try a.string("revision"))
        let blob = blobID(length: bytes.count, sha256: Array(SHA256.hash(data: bytes)))
        return ToolResult(lines: ["\(oneLine(path)): saved, revision \(revision), blob \(blob)"],
                          structured: ["path": path, "revision": revision, "blob": blob])
    case "garden_thread_tests":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        let all = try threadTestsRequest(try connection(try a.instance), UInt32(thread), TESTS_RESULTS).records
        guard let branch = all.first(where: { $0.run == 0 }) else { throw Failure("Home did not say what the branch is at. Ask again") }
        let review = all.first { $0.state == "review" }
        let runs = all.filter { $0.run != 0 && $0.state != "review" }.sorted { $0.run < $1.run }
        let at = branch.revision.isEmpty ? "the branch has no one revision now" : "the branch is at revision \(branch.revision)"
        return ToolResult(lines: ["\(at), \(branch.code) runs left"] + runs.flatMap { $0.lines }
                              + (review.map { ["the person was asked to review revision \($0.revision), which run \($0.run) tested", $0.text] } ?? []),
                          structured: ["revision": branch.revision, "runs_left": Int(branch.code), "runs": runs.map { $0.json }]
                              .merging(review.map { ["review": ["run": $0.run, "revision": $0.revision, "base": $0.base, "message": $0.text] as [String: Any]] } ?? [:]) { a, _ in a })
    case "garden_thread_test":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let program = try a.string("program") else { throw RPCError(-32602, "program: the program's full name") }
        guard let revision = try a.string("revision") else { throw RPCError(-32602, "revision: the branch's revision") }
        let c = try connection(try a.instance)
        let run = try threadTestsRequest(c, UInt32(thread), TESTS_RUN, revision: revision, program: program).result
        let r = try threadTestEnded(c, thread: UInt32(thread), run: Int(run))
        return ToolResult(lines: r.lines, structured: r.json)
    case "garden_thread_layout":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let path = try a.string("path") else { throw RPCError(-32602, "path: the file in the branch") }
        guard let revision = try a.string("revision") else { throw RPCError(-32602, "revision: the branch's revision") }
        let r = try threadLayout(try connection(try a.instance), thread: UInt32(thread), path: path, revision: revision)
        let blob = blobID(length: r.standard.count, sha256: Array(SHA256.hash(data: r.standard)))
        var said: [String: Any] = ["path": path, "blob": blob]
        if r.now == r.standard { return ToolResult(lines: ["\(oneLine(path)): in the standard layout already, blob \(blob)"], structured: said) }
        guard String(validating: r.now, as: UTF8.self) != nil, let text = String(validating: r.standard, as: UTF8.self) else {
            throw Failure("\(oneLine(path)): bytes that are not text")
        }
        guard let edits = layoutEdits(r.now, r.standard) else {
            said["text"] = text
            said["revision"] = r.base
            return ToolResult(lines: ["\(oneLine(path)): save this text over revision \(r.base), which gives blob \(blob)", text], structured: said)
        }
        let list = edits.map { ["old": String(decoding: $0.old, as: UTF8.self), "new": String(decoding: $0.new, as: UTF8.self)] }
        said["edits"] = list
        let lines = try list.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self) }
        return ToolResult(lines: ["\(oneLine(path)): make these edits in this order, as JSON, which gives blob \(blob)"] + lines, structured: said)
    case "garden_thread_test_stop":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let run = try a.int("run"), run > 0 else { throw RPCError(-32602, "run: the run's number") }
        _ = try threadTestsRequest(try connection(try a.instance), UInt32(thread), TESTS_STOP, run: run)
        return ToolResult(lines: ["run \(run) is being stopped"])
    case "garden_thread_review":
        guard let thread = try a.int("thread"), thread >= 0, thread <= Int(UInt32.max) else { throw RPCError(-32602, "thread: the thread's number") }
        guard let revision = try a.string("revision") else { throw RPCError(-32602, "revision: the revision that was tested") }
        guard let message = try a.string("message") else { throw RPCError(-32602, "message: what changed and what the test shows") }
        let chosen = try a.int("run")
        guard chosen ?? 1 > 0 else { throw RPCError(-32602, "run: the run's number") }
        let run = try threadTestsRequest(try connection(try a.instance), UInt32(thread), TESTS_REVIEW, run: chosen ?? 0, revision: revision, message: message).result
        return ToolResult(lines: ["the person was asked to review revision \(revision), with the result of run \(run)"], structured: ["revision": revision, "run": Int(run)])
    case "garden_roots":
        let list = try roots(try connection(try a.instance))
        return ToolResult(lines: list.flatMap { $0.lines } + (list.contains { $0.booted } ? [] : ["no slot holds the running build"]),
                          structured: ["slots": list.map { rootJSON($0) }])
    case "garden_try":
        let instance = try Instance(try a.instance)
        guard let root = try a.string("root") else { throw RPCError(-32602, "root: 64 hexadecimal digits") }
        guard instance.host == nil else { throw Failure("garden_try is for an instance of this machine, not \(instance.name)") }
        let trial = try Instance(instance.name + "-try")
        var spec = BootSpec()
        spec.options = ["system=" + hashHex(try parseHash(root)[0..<32])]
        spec.buildPort = try a.bool("buildport") ?? true
        spec.incognito = true
        spec.store = instance.storePath
        spec.service = false // as garden try: the instance's service answers its threads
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
            switch try activate(c, root: root) {
            case .sent(let digest):
                return ToolResult(lines: ["sent activation for \(digest); commit unconfirmed. See \(c.instance.consoleHint) for the boot"],
                                  structured: ["root": digest, "sent": true])
            case .committed(let digest):
                return ToolResult(lines: ["committed \(digest) to current for restart; see \(c.instance.consoleHint) for the boot"],
                                  structured: ["root": digest, "committed": true])
            case .restarted(let result): r = result
            }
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
        var structured = treeHeaderJSON(t.header)
        structured["records"] = t.lines()
        return ToolResult(lines: t.lines(), structured: structured)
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
            try writeShot(p, s)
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
        let rows = try textShot(s, picture: "garden_screenshot")
        var structured = s.json
        structured["rows"] = rows
        return ToolResult(lines: rows, structured: structured)
    case "garden_console":
        let instance = try Instance(try a.instance)
        let n = try a.int("lines") ?? 50
        if n <= 0 { throw RPCError(-32602, "lines: a count") }
        let tail = try console(instance, n)
        return ToolResult(lines: tail.isEmpty ? ["no console: \(instance.consoleHint)"] : tail)
    default:
        throw RPCError(-32602, "no tool named \(name)")
    }
}

func callTool(_ params: [String: Any]) throws -> [String: Any] {
    guard let name = params["name"] as? String else { throw RPCError(-32602, "tools/call: no name") }
    if !tools.contains(where: { $0.name == name }) { throw RPCError(-32602, "no tool named \(name)") }
    let arguments = Arguments(values: params["arguments"] as? [String: Any] ?? [:])
    do {
        if let no = try graphRefusal(name, arguments) { throw Failure(no) }
        if let k = unknownArgument(name, arguments) { throw RPCError(-32602, k) }
        // A turn that only read can be given again. garden_src writes, but not here.
        let reads = tools.contains { $0.name == name && $0.readOnly } || projectOnly && name == "garden_src"
        try servedTurn?.enter(changes: !reads)
        defer { servedTurn?.leave() }
        // What the person allows is for the provider that they chose. Another's
        // turn may still run for a moment after they chose anew.
        if projectOnly, let mine = servedTurn?.field("provider").flatMap({ UInt32($0) }),
           let now = try threads(try connection(try arguments.instance)).first(where: { Int($0.number) == servedThread })?.provider, now != mine {
            throw Failure("the person asked another agent to answer here. Nothing was done. Stop here and say nothing more")
        }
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
    for name in instanceNames() where servedInstance == nil || servedInstance == name {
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
    if let only = servedInstance, name != only { throw RPCError(-32002, "no resource at \(uri): this server serves \(only) alone") }
    var text: String
    do {
        switch parts[1] {
        case "console": text = try console(try Instance(name), 200).joined(separator: "\n")
        case "tree": text = (try tree(try connection(name))).lines().joined(separator: "\n")
        default: throw RPCError(-32002, "no resource at \(uri): garden://<instance>/console or /tree")
        }
    } catch let e as Failure {
        if e.lost { drop(name, e.message) }
        throw RPCError(-32002, "garden: " + e.message)
    }
    return ["contents": [["uri": uri, "mimeType": "text/plain", "text": text]]]
}

// ---- The server --------------------------------------------------------------

let graphStartInstructions = "Use garden_src find main main to browse defaults, or select another function by name. Check it with hash main <function>. Use garden_start with the second (code) hash, a stable label, "
    + "and client true for a compositor client. You can also start a full program name at main or a cached C binary by hash. "
    + "Edit with garden_src, commit to main, select again and start the new hash under the same label. "
    + "Init replaces the previous cell, keeps its state and saves the new program under the pin app/<label>. "

let instructions = "Garden is an operating system in which each app runs as an EL0 task called a cell. An instance is a Garden "
    + "VM on this Mac, booted through vzrun by garden_boot. Home owns the display on a root with home and gpu when compositor is omitted. The standalone compositor runs with binaries [\"_build/apps/compositor.g.bin\","
    + "\"_build/apps/gateway.g.bin\",\"_build/apps/gpu.g.bin\"] with compositor 0, gateway 1 and gpu 2, in a window the person sees unless they ask for "
    + "offscreen or background. garden_apps lists checkout programs, descriptions and binary paths; one "
    + "that calls itself a client of the compositor has a GUI. A new app is written in the app language, never in C: a "
    + "namespace of the source tree, conventionally <username>.<name>. For example, src/rsms/pong.g holds the definitions of rsms.pong in the "
    + "order written (put a definition next to what it works with; make's formatter keeps the order; a definition's "
    + "comment goes on the lines directly before it, a comment between definitions with an empty line after it is a "
    + "heading for the definitions that follow, and "
    + "the namespace's, which says what the app is, is the one at the top of the file), and a name found in "
    + "its own namespace, then the enclosing ones, else written qualified, std.scene.Msg (docs/lang.md 2; "
    + "src/tests/clicker.g is a compositor client to start from). Its program is rsms.pong.main. Read the source by "
    + "name, in place of whole files (docs/lang.md 2, \"Reading\"): _build/lang list src rsms.pong prints a namespace a "
    + "line a definition, its signature and the first sentence of its comment, _build/lang show src rsms.pong.<definition> "
    + "a definition and the comment and signature of everything it refers to, and _build/lang find src <name> the "
    + "definitions of that name. Add --refs to include references. Then garden_build that program ("
    + "tools/build-app.sh for that one binary, about a second, safe while instances run and beside "
    + "other builds of an app; the whole build, make, is for a change to Garden itself, outside src/, apps/ and tests/, and never for "
    + "one app), garden_load its binary, _build/programs/rsms/pong.g.bin, as a client, drive it with garden_input, read what "
    + "is on screen with garden_tree, which says what is there and where and is the first thing to read; look at it with "
    + "garden_screenshot only when how it looks is the question, and take garden_pixels, a small rectangle as text, only for "
    + "8-bit sRGB preview values; what runs with garden_cells, its printed lines with "
    + "garden_console, and end the instance with garden_halt. " + graphStartInstructions + "A program of the instance's source graph, as it is at a ref or a "
    + "session with what was not committed yet, is built with garden_build and where, or built and started in one call with "
    + "garden_run, which names no file of the Mac. garden_boot with no binaries boots the root its boot space "
    + "holds as current. Packaged roots contain Bedrock, init and the configured roles. garden_stage puts one in trial and "
    + "garden_try boots it beside the instance. garden_activate confirms a packaged root through its gateway. "
    + "For a staged G root, garden_activate returns the source hash with committed=true when init confirms the commit. "
    + "If a hash-only gateway gives no confirmation, it returns sent=true. Check garden_console for the boot and the G root's readiness. "
    + "An unconfirmed current can fall back to good after two attempts. garden_roots lists the slots. "
    + "A load is a garden_push of the binary into the instance's "
    + "binary cache, which outlives a boot and names a binary by the SHA-256 of its bytes, and a garden_start of that hash "
    + "under a label; garden_binaries lists the cache and its pins, and garden_collect deletes what no pin or running cell "
    + "keeps. "
    + "Use wait for a launch result. Paths are relative to the repository. Instances share the store image: one at "
    + "a time, unless booted incognito, on a clone of it that the instance throws away, as a test should be. "
    + "Which test apps stay: tests/inputbench stays until a key, with 12 boxes of 40x40 at (37i, 53i) that toggle to 3c00338a38173058 on a "
    + "click (1,000 boxes after Enter, key 28), and tests/list stays through its wheel's 25 moves; tests/clicker and tests/typer exit four "
    + "seconds after their first frame, tests/rects, tests/slide, tests/board and tests/framebuffer after their own scripts, and "
    + "tests/hello is a benchmark that runs thirty seconds without drawing. To drive a short-lived app, load it, send the input "
    + "and read the tree in one turn, as parallel tool calls; the server runs them in order."

// A Garden.app that runs by itself (docs/vzrun.md 9): what an agent is told
// in place of the above, most of which is a repository's.
let standaloneInstructions = "Garden is an operating system in which each app runs as an EL0 task called a cell. This Garden.app "
    + "runs by itself: its one instance, garden, is the app the person opens, which boots the disk of its profile, \(home), in a window. "
    + "garden_boot, with no binaries and no options, opens it when it does not run, and garden_halt ends it. What is on screen is "
    + "Garden Home, the cell labelled home, until a program runs. Read the screen with garden_tree, which says what is there and "
    + "where and is the first thing to read; look at it with garden_screenshot only when how it looks is the question, and take "
    + "garden_pixels, a small rectangle as text, for 8-bit sRGB preview values. garden_cells lists what runs, "
    + "garden_console has the cells' printed lines, garden_input sends keys and the pointer. The instance holds the source of its "
    + "programs, in Garden's app language, in its source graph, and a program is written, built and run from there. "
    + "garden_src reads the source by name: list a namespace (list main sys), show a "
    + "definition and what it refers to (show main tests.clicker.main), find a name. It changes it in a session: open main "
    + "<session>, put a namespace's definitions as its file holds them, or replace them, check <session>, commit <session> "
    + "<message>, which moves main. Give a new app its own namespace, for example rsms.pong. For a compositor client, "
    + "start from tests.clicker (list main tests.clicker). Declare fn main startup std.start.Grants and take the "
    + "sceneout writer and scenein reader from startup to exchange std.scene.Msg. "
    + graphStartInstructions + "garden_run builds a program at a ref or a session, "
    + "work not committed included, and starts it in one call. \(home)/src is the build's copy of the graph, replaced whole at every build, with "
    + "whatever else was put in it: change the source through garden_src, not there. garden_binaries lists the binary cache, which outlives a boot and names a binary "
    + "by the SHA-256 of its bytes, garden_start starts one of its binaries under a label, and garden_push adds a binary file of "
    + "this Mac to it. Use wait for a launch result."

func dispatch(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
    switch method {
    case "initialize":
        return ["protocolVersion": MCP_PROTOCOL_VERSION,
                "capabilities": (projectOnly ? ["tools": [:], "logging": [:]] : ["tools": [:], "resources": [:], "logging": [:]]) as [String: Any],
                "serverInfo": ["name": "garden", "version": "M6"], "instructions": projectOnly ? "Use garden_thread_files, garden_thread_file, garden_thread_edit and garden_thread_save for the files of the conversation's branch, garden_thread_tests and garden_thread_test to test it and garden_thread_layout to lay out a G file where the person allows that, garden_thread_review to ask them to review a tested revision, and garden_src to read Garden's own source, as with find main main." : graphOnly ? "Use garden_src to edit and commit on the thread’s own session and ref. Run that revision with garden_run at the session or ref. The person chooses when to merge it into main. Browse defaults with garden_src find main main. Use garden_start for a named function at main." : standalone ? standaloneInstructions : instructions]
    case "ping": return [:]
    case "tools/list": return ["tools": tools.map(toolJSON)]
    case "tools/call": return try callTool(params)
    // The console and the whole screen, other branches on it included.
    case "resources/list" where projectOnly, "resources/templates/list" where projectOnly, "resources/read" where projectOnly:
        throw RPCError(-32601, "garden mcp project serves no resources")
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
            let c = try connection(name) // the held one
            held.removeValue(forKey: name)
            try halt(c)
            FileHandle.standardError.write("garden mcp: halted \(name) at exit\n".data(using: .utf8)!)
        } catch {
            FileHandle.standardError.write("garden mcp: \(name) at exit: \(error)\n".data(using: .utf8)!)
        }
    }
    exit(0)
}

func serveMCP(graph: Bool, thread: Int?, turn: Turn?, instance: Instance?) -> Never {
    graphOnly = graph
    projectOnly = thread != nil
    servedThread = thread ?? 0
    servedTurn = turn
    servedInstance = instance?.name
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
            drop(n, "connection closed or sent an unexpected record")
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
