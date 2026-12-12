"""Count function spans in Bedrock's two source call graphs (gmake bedrock-reachable)."""

from bisect import bisect_right
from collections import defaultdict
import json
from pathlib import Path
import re
import subprocess
import sys


class Source:
    """Map byte offsets in Clang's preprocessed input back through its line markers."""

    def __init__(self, compiler, path):
        self.text = subprocess.check_output([*compiler, "-E", path])
        self.ends = []
        self.lines = []
        file, number, offset = path, 0, 0
        for line in self.text.splitlines(keepends=True):
            marker = re.match(rb'^# (\d+) "([^"]+)"', line)
            if marker:
                file = str(Path(marker[2].decode()))
                number = int(marker[1]) - 1
            self.lines.append((file, number))
            offset += len(line)
            self.ends.append(offset)
            number += 1

    def location(self, offset):
        return self.lines[bisect_right(self.ends, offset)]


def nodes(node):
    yield node
    for child in node.get("inner", []):
        yield from nodes(child)


def asm_statements(source):
    """Yield labels and instructions, including ones sharing a source line."""
    for location, raw in zip(source.lines, source.text.splitlines()):
        if raw.startswith(b"# "):  # preprocessor line marker
            continue
        for stmt in raw.split(b";"):
            stmt = stmt.strip()
            while label := re.match(rb"([\w.$]+)\s*:", stmt):
                yield location, [label[1] + b":"]
                stmt = stmt[label.end():].lstrip()
            if stmt:
                yield location, stmt.split()


def function_ref(expr):
    while expr.get("kind") in ("ImplicitCastExpr", "ParenExpr", "CStyleCastExpr", "UnaryOperator"):
        expr, = expr["inner"]
    decl = expr.get("referencedDecl", {})
    if decl.get("kind") == "FunctionDecl":
        return expr
    return None


def ready_handlers(body, calls):
    def targets(node):
        return {calls[n["id"]] for n in nodes(node) if n.get("kind") == "CallExpr"}

    # bedrock_main also starts the whole instance. Take only the loop over the
    # ready descriptors inside the loop that waits for epoll.
    waits = [n for n in body["inner"] if n["kind"] == "ForStmt" and
             "bedrock/main.c:linux_epoll_pwait" in targets(n)]
    if len(waits) != 1:
        sys.exit("expected one epoll loop in bedrock_main")
    loops = [n for n in waits[0]["inner"][-1]["inner"] if n["kind"] == "ForStmt"]
    if len(loops) != 1:
        sys.exit("expected one ready-descriptor loop in the epoll loop")
    return targets(loops[0])


class Graph:
    def __init__(self):
        self.spans = {}
        self.calls = defaultdict(set)
        self.ready = set()
        self.indirect = []
        self.clone_branch = None

    def read_c(self, compiler, path, source):
        # The AST and the line map use the same bytes, including macro expansions.
        # Preprocessor flags already took effect in -E.
        command = [*compiler, "-Qunused-arguments", "-x", "cpp-output", "-fsyntax-only",
                   "-Xclang", "-ast-dump=json", "-"]
        decls = json.loads(subprocess.check_output(command, input=source.text))["inner"]
        funcs = [d for d in decls if d["kind"] == "FunctionDecl"]
        local = {d["name"] for d in funcs if d.get("storageClass") == "static"}
        names = {d["id"]: (f"{path}:{d['name']}" if d["name"] in local else d["name"])
                 for d in funcs}
        used = set()

        for decl in funcs:
            body = next((c for c in decl.get("inner", []) if c["kind"] == "CompoundStmt"), None)
            if body is None:
                continue
            caller = names[decl["id"]]
            start = source.location(decl["range"]["begin"]["offset"])
            end = source.location(body["range"]["end"]["offset"])
            if start[0] != end[0]:
                sys.exit(f"{caller}: definition crosses files")
            self.spans[caller] = start + (end[1],)
            calls = {}
            for node in nodes(body):
                if node.get("kind") == "GCCAsmStmt":
                    extent = node["range"]
                    begin = extent["begin"]["offset"]
                    asm = source.text[begin:extent["end"]["offset"] + 1]
                    # The AST leaves the template opaque. These instructions,
                    # including vm_code_sync's cache maintenance, have no call
                    # edges. Audit each new template before accepting it.
                    leaf = (rb'[\w\s]+\(\s*"(?:svc #0|dmb ish|dmb ishld|mrs %0, tpidr_el0|'
                            rb'mrs %0, ctr_el0|dc cvau, %0|ic ivau, %0|dsb ish|dsb ish\\n\\tisb)"\s*[:)]')
                    if not re.match(leaf, asm):
                        file, line = source.location(begin)
                        sys.exit(f"{file}:{line}: unclassified inline assembly in {caller}")
                if node.get("kind") != "CallExpr":
                    continue
                ref = function_ref(node["inner"][0])
                where = source.location(node["range"]["begin"]["offset"])
                if ref is None:
                    sys.exit(f"{where[0]}:{where[1]}: unclassified indirect call in {caller}")
                used.add(ref["id"])
                target = names[ref["referencedDecl"]["id"]]
                # The embedder supplies these builtins when lowered to an out-of-line call.
                if target in ("__builtin_memcpy", "__builtin_memset", "__builtin_memcmp"):
                    target = target[len("__builtin_"):]
                calls[node["id"]] = target
                self.calls[caller].add(target)
                if target == "linux_clone_thread":
                    fn = function_ref(node["inner"][4])  # fn, the fourth argument
                    if fn is None:
                        sys.exit(f"{caller}: unknown clone entry at {where}")
                    used.add(fn["id"])
                    entry = names[fn["referencedDecl"]["id"]]
                    self.calls[caller].add(entry)
                    self.indirect.append((where, caller, entry))

            if caller == "bedrock_main":
                self.ready = ready_handlers(body, calls)

        # A new callback passed to assembly or registered with the kernel
        # might have no C CallExpr at all. Audit even file-scope initializers.
        for decl in decls:
            for node in nodes(decl):
                ref = node.get("referencedDecl", {})
                if ref.get("kind") == "FunctionDecl" and node["id"] not in used:
                    file, line = source.location(node["range"]["begin"]["offset"])
                    sys.exit(f"{file}:{line}: unclassified reference to {ref['name']}")

    def read_asm(self, path, source):
        # bedrock/start.S marks functions with .type, an entry label and .size.
        functions = set(re.findall(rb"\.type\s+(\w+),\s*%function", source.text))
        caller = None
        for (file, line), words in asm_statements(source):
            op = words[0].lower()
            if op.endswith(b":"):
                label = words[0][:-1]
                if label in functions:
                    caller = label.decode()
                    start = line
                elif not caller:
                    sys.exit(f"{file}:{line}: label outside an assembly function")
            elif not caller and op in (b".text", b".globl", b".type"):
                continue
            elif caller and op == b".size":
                if words[1].rstrip(b",").decode() != caller or file != path:
                    sys.exit(f"{file}:{line}: expected .size for {caller}")
                self.spans[caller] = (file, start, line)
                caller = None
            elif caller and op in (b"bl", b"b", b"cbz"):
                target = words[-1].rsplit(b",", 1)[-1]
                if not re.fullmatch(rb"\d+[fb]", target):
                    self.calls[caller].add(target.decode())
            elif caller and op == b"blr":
                if caller != "linux_clone_thread" or words[1].lower() != b"x1" or self.clone_branch:
                    sys.exit(f"{file}:{line}: unclassified indirect branch")
                self.clone_branch = f"{file}:{line}  {caller} blr x1"
            # These are the remaining instructions in bedrock/start.S. An unfamiliar
            # statement (including a macro or encoded instruction) needs a look.
            elif caller and op in (b"mov", b"stp", b"ldp", b"svc", b"brk"):
                continue
            elif caller and op == b"ret" and len(words) == 1:
                continue
            else:
                sys.exit(f"{file}:{line}: unclassified assembly statement: {b' '.join(words).decode()}")
        if caller or any(f.decode() not in self.spans for f in functions):
            sys.exit(f"{path}: incomplete assembly function")

    def reachable(self, roots):
        reached = set()
        todo = list(roots)
        while todo:
            name = todo.pop()
            if name in reached:
                continue
            if name not in self.spans:
                if name.startswith("__builtin_"):
                    continue
                sys.exit(f"no definition for {name}")
            reached.add(name)
            todo.extend(self.calls[name] - reached)
        return reached

    def lines(self, reached):
        lines = defaultdict(set)
        for name in reached:
            path, start, end = self.spans[name]
            lines[path].update(range(start, end + 1))
        return lines


def main():
    split = sys.argv.index("--")
    sources, compiler = sys.argv[1:split], sys.argv[split + 1:]
    graph = Graph()
    for path in sources:
        source = Source(compiler, path)
        if path.endswith(".S"):
            graph.read_asm(path, source)
        else:
            graph.read_c(compiler, path, source)

    cell = ["bedrock/cell.c:" + name for name in ("serve", "cell_access", "cell_fault_call")]
    host = sorted(graph.ready | {"bedrock/main.c:flush_thread_entry"}, key=lambda n: n.split(":")[-1])
    if not graph.ready or not graph.clone_branch or not graph.indirect:
        sys.exit("missing ready-descriptor loop or clone thread entries")
    print("Cell roots:", ", ".join(n.split(":")[-1] for n in cell))
    print("Host roots:", ", ".join(n.split(":")[-1] for n in host))
    reached_cell, reached_host = graph.reachable(cell), graph.reachable(host)
    print("Indirect calls:", graph.clone_branch, "uses each clone site's fourth argument")
    for (file, line), caller, entry in sorted(graph.indirect):
        via = [label for label, reached in (("cell", reached_cell), ("host", reached_host))
               if caller in reached]
        reason = ", ".join(via) if via else "outside both root sets"
        if entry in host:
            reason += ", entry is a host root"
        print(f"    {file}:{line}  {caller.split(':')[-1]} -> {entry.split(':')[-1]} ({reason})")
    cell_lines, host_lines = graph.lines(reached_cell), graph.lines(reached_host)
    files = sorted(set(sources) | {str(p) for p in Path("bedrock").glob("*.h")})
    print(f"\n{'File':<24} {'Cell':>7} {'Host':>7} {'Total':>7}")
    totals = [0, 0, 0]
    for path in files:
        row = (len(cell_lines[path]), len(host_lines[path]), len(Path(path).read_bytes().splitlines()))
        print(f"{path:<24} {row[0]:7} {row[1]:7} {row[2]:7}")
        totals = [a + b for a, b in zip(totals, row)]
    print(f"{'Sum':<24} {totals[0]:7} {totals[1]:7} {totals[2]:7}")


if __name__ == "__main__":
    main()
