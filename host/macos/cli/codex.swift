// host/macos/cli/codex.swift: Codex as the agent of a project's conversation
// (docs/m6.md, "Concurrent project conversations"), run as codex exec.
//
// Codex has no switch that takes all of its own tools away, as Claude Code's
// --tools "" does. So they are turned off one by one, and three things keep
// what is left from mattering:
//
// - Before every turn Codex itself prints the tools that it would give the
//   model (codex debug prompt-input). One that is not known here, as after an
//   update, means that Codex cannot answer. That runs without the person's
//   sign-in, so a tool that only an account adds is not seen there: one that
//   Codex then reports in a turn ends the turn (codexItems).
// - The one model that it is given is described to it without the tool that
//   patches files and without other tools of the model's. Nor can it search
//   for tools, as Codex then lists a server by its name alone.
// - Its sandbox reads only, and it asks nobody for more.
//
// Its one MCP server is the turn's garden mcp project. Codex reads the sign-in
// and the AGENTS.md of the person's Codex, and none of their other settings,
// servers, skills, plugins or rules.
import Foundation

let codexOff = ["shell_tool", "unified_exec", "view_image", "apps", "plugins", "image_generation", "multi_agent", "multi_agent_v2", "goals",
                "hooks", "browser_use", "computer_use", "sleep_tool", "tool_suggest", "memories"]

// exec runs JavaScript with no files, no network and no process, which calls
// the other tools. wait waits for it. The three after them read what MCP
// servers offer as resources, and garden mcp project offers none. The last
// is the group of request_user_input, a question to the person, which codex
// exec refuses.
let codexTools: Set<String> = ["exec", "wait", "list_mcp_resources", "list_mcp_resource_templates", "read_mcp_resource", "message_user"]

// What codex exec says on its output for what it is allowed to do.
let codexItems: Set<String> = ["agent_message", "reasoning", "mcp_tool_call", "tool_call", "todo_list", "error"]

struct Codex {
    let path: String
    let state: String // the service's directory

    var catalog: String { state + "/codex-models.json" }

    // A string or a list of strings as TOML has it, which here is as JSON has it.
    static func quoted(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
    }

    func settings(_ server: [String: Any]?) -> [String] {
        var values = ["approval_policy=\"never\"", "sandbox_mode=\"read-only\"", "web_search=\"disabled\"", "project_doc_max_bytes=0",
                      "skills.include_instructions=false", "model_catalog_json=" + Codex.quoted(catalog)]
        if let server {
            let env = (server["env"] as? [String: String] ?? [:]).map { "\($0.key)=\(Codex.quoted($0.value))" }.joined(separator: ",")
            values.append("mcp_servers.garden={command=\(Codex.quoted(server["command"]!)),args=\(Codex.quoted(server["args"]!)),env={\(env)},"
                + "enabled_tools=\(Codex.quoted(projectTools.map { "garden_" + $0 })),required=true,default_tools_approval_mode=\"approve\",tool_timeout_sec=900}")
        }
        return values.flatMap { ["-c", $0] } + codexOff.flatMap { ["--disable", $0] }
            + ["--enable", "deferred_tool_world_state"] // it says which tools it holds back, which tools() reads
    }

    func arguments(model: String, server: [String: Any], resume: String?, prompt: String) -> [String] {
        ["exec"] + (resume == nil ? [] : ["resume"])
            + ["--json", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules", "--strict-config", "-m", model, "--effort", agentEffort]
            + settings(server) + (resume.map { [$0] } ?? []) + [prompt]
    }

    static let seconds = 20 // for one of its commands, which take less than one

    // The model to ask for, or why Codex cannot answer, for the person to read
    // after "Codex cannot answer: ".
    func ready() -> (model: String?, why: String) {
        let login = run(["login", "status"])
        if login.late { return (nil, "it did not respond in \(Codex.seconds) seconds") }
        if login.out == nil { return (nil, "it is not signed in on this Mac") }
        guard let listed = run(["debug", "models"]).out, let all = try? JSONSerialization.jsonObject(with: listed) as? [String: Any],
              var model = (all["models"] as? [[String: Any]] ?? []).filter({ $0["visibility"] as? String == "list" && $0["slug"] is String })
                  .min(by: { ($0["priority"] as? Int ?? Int.max) < ($1["priority"] as? Int ?? Int.max) }),
              let slug = model["slug"] as? String else { return (nil, "it names no model that it can use") }
        for key in ["apply_patch_tool_type", "multi_agent_version"] { model[key] = NSNull() }
        model["experimental_supported_tools"] = [String]()
        model["supports_search_tool"] = false
        guard let only = try? JSONSerialization.data(withJSONObject: ["models": [model]]), (try? only.write(to: URL(fileURLWithPath: catalog), options: .atomic)) != nil else {
            return (nil, "Garden cannot write its settings")
        }
        // An empty home, as debug has no flag that leaves the person's settings out.
        let empty = state + "/codex-empty"
        try? FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        guard let shown = run(["debug", "prompt-input"] + settings(nil) + ["-c", "model=" + Codex.quoted(slug), "hello"], ["CODEX_HOME": empty]).out,
              let tools = Codex.tools(shown) else { return (nil, "this version does not say which tools it has") }
        let more = tools.subtracting(codexTools)
        if !more.isEmpty {
            agentSay("Codex has tools that no conversation about a project may have: \(more.sorted().joined(separator: ", "))")
            return (nil, "this version has tools that Garden does not know")
        }
        return (slug, "")
    }

    // Asked on a thread of its own, as another conversation must not wait for it.
    final class Question {
        private let lock = NSLock()
        private var said: (model: String?, why: String)? = nil
        var answer: (model: String?, why: String)? { lock.withLock { said } }

        init(_ codex: Codex) {
            Thread.detachNewThread {
                let a = codex.ready()
                self.lock.withLock { self.said = a }
            }
        }
    }

    // The names of the tools in what debug prompt-input prints: those of the
    // additional_tools items, those that exec says it can call, and the groups
    // that Codex holds back, which exec can call all the same.
    static func tools(_ output: Data) -> Set<String>? {
        guard let items = try? JSONSerialization.jsonObject(with: output) as? [[String: Any]] else { return nil }
        var names: Set<String> = []
        func add(_ tools: [[String: Any]]) {
            for t in tools { // Bound: what Codex printed
                if let inner = t["tools"] as? [[String: Any]] { add(inner); continue }
                names.insert(t["name"] as? String ?? t["type"] as? String ?? "?")
                for line in (t["description"] as? String ?? "").split(separator: "\n") where line.hasPrefix("### `") && line.hasSuffix("`") {
                    names.insert(String(line.dropFirst(5).dropLast()))
                }
            }
        }
        for i in items { // Bound: what Codex printed
            if i["type"] as? String == "additional_tools" { add(i["tools"] as? [[String: Any]] ?? []) }
            for part in i["content"] as? [[String: Any]] ?? [] {
                guard let text = part["text"] as? String, let held = text.range(of: "Deferred tool namespaces:\n") else { continue }
                for line in text[held.upperBound...].split(separator: "\n") where line.hasPrefix("- ") {
                    names.insert(String(line.dropFirst(2).prefix { $0 != ":" }))
                }
            }
        }
        return names.contains("exec") ? names : nil
    }

    // What a codex command prints, or nil when it failed or was too late.
    func run(_ arguments: [String], _ env: [String: String] = [:]) -> (out: Data?, late: Bool) {
        let out = state + "/codex.out"
        FileManager.default.createFile(atPath: out, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.currentDirectoryURL = URL(fileURLWithPath: state)
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle(forWritingAtPath: out)
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (nil, false) }
        for _ in 0..<Codex.seconds * 20 where p.isRunning { usleep(50_000) }
        if p.isRunning {
            p.terminate() // codex can be a script that passes this on to the program it started
            for _ in 0..<20 where p.isRunning { usleep(50_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            return (nil, true)
        }
        return (p.terminationStatus == 0 ? FileManager.default.contents(atPath: out) : nil, false)
    }
}
