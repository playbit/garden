"""Ask real Home, with its local model, for changes that existing functions could make.

docs/measurements/home-reuse.md is the protocol. tests/home_reuse has the fixture
namespaces and the cases. Everything runs in a disposable root outside the checkout.

  python3 -B tests/home-reuse.py prepare MODEL.gguf    once: the root, the store, the meter
  python3 -B tests/home-reuse.py control [--cases REGEX]   the graders on known answers, no model
  python3 -B tests/home-reuse.py run ARM [--patch FILE] [--named] [--cases REGEX]
  python3 -B tests/home-reuse.py table ARM...
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tools/sharing"), str(ROOT / "tests/home_reuse")]
from home_clipboard import Clipboard
import cases
import sketch_case

OUT = ROOT / "_build/reuse"
MODEL_SHA = "39d58873891385c244be76ecc46e506301a753d286e00bd4e33656c2e81f254c"
MODEL_BLOB = "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"
APPS = ("home.g", "gateway.g", "source", "gpu.g", "clipboard.g", "fs.g", "init")

# The boot line without Home: the source graph and what runs its programs.
BARE = ("fs=0", "gateway=1", "source=2", *(f"_build/apps/{a}.bin" for a in ("fs.g", "gateway.g", "source")))


def build_root():
    """The disposable root: short, since a VM's Unix sockets are in it."""
    return Path((OUT / "root").read_text().strip()) / "_build"


class Instance:
    def __init__(self, name):
        self.name, self.build = name, build_root()
        self.console = self.build / f"{name}.console"

    def cli(self, op, *args, stdin=None, check=True, timeout=120):
        p = subprocess.run([self.build / "garden", op, "-n", self.name, *map(str, args)], input=stdin, text=True,
                           capture_output=True, timeout=timeout)
        if check and p.returncode:
            raise RuntimeError(f"garden {op} {args}: {p.stdout[-800:]}{p.stderr[-800:]}")
        return (p.stdout + p.stderr).strip()

    def src(self, *args, **kw):
        return self.cli("src", *args, **kw)

    def boot(self, *line):
        self.cli("boot", "offscreen=1", "network=0", "service=0", *line, timeout=300)
        return self

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.cli("halt", check=False)

    def since(self, size):
        with self.console.open("rb") as f:
            f.seek(size)
            return f.read().decode(errors="replace").replace("\r", "")


def until(read, seconds, what):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = read()
        if value:
            return value
        time.sleep(.1)
    raise RuntimeError("timed out: " + what)


# ---- Preparing ----

def metered():
    """A copy of sys.llm that prints each ask's prompt and generated token counts."""
    tree = OUT / "meter/src"
    shutil.rmtree(tree.parent, ignore_errors=True)
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    path = tree / "sys/llm.g"
    text = path.read_text()
    text, n = re.subn(r"(?m)^  let t0 = monotime \(\)\n(?=  let most =)", '  print "meter prompt " id " " n "\\\\n"\n\\g<0>', text)
    assert n == 1, "sys.llm changed: the prompt's meter"
    first = text.index("  var made = 1")
    last = text.index("  let _ = engine.quiet g", first)
    log = 'print "meter answer " id " " made "\\n"'
    part = text[first:last]
    part, a = re.subn(r"then return release j\.place j\.serial", "then { " + log.replace("\\", "\\\\") + "; return release j.place j.serial }", part)
    part, b = re.subn(r"then return\n", "then { " + log.replace("\\", "\\\\") + "; return }\n", part)
    assert a + b == 3, ("sys.llm changed: the answer's meter", a, b)
    path.write_text(text[:first] + part + "  " + log + "\n" + text[last:])
    return program(tree, "sys.llm.main", tree.parent)


def program(tree, name, out):
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run(["sh", "-ec", """
        . _build/app.env
        $APP_LANG build "$1" "$2" "$3/app.deps" > "$3/app.c"
        $APP_BACKEND --direct _build/app.env "$3/app.c" "$3"
    """, "build", tree, name, out], cwd=ROOT, check=True)
    return out / "app.bin"


def fixture_tree():
    tree = OUT / "tree"
    shutil.rmtree(tree, ignore_errors=True)
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base", "c", "tests"))
    for path in (ROOT / "tests/home_reuse").glob("*/*.g"):
        to = tree / path.relative_to(ROOT / "tests/home_reuse")
        to.parent.mkdir(exist_ok=True)
        shutil.copyfile(path, to)
    return tree


def fill_root():
    b = build_root()
    for name in ("apps", "linux"):
        (b / name).mkdir(parents=True, exist_ok=True)
    subprocess.run(["cp", "-Rc", ROOT / "_build/Garden.app", b], check=True)
    for app in APPS:
        shutil.copyfile(ROOT / f"_build/apps/{app}.bin", b / f"apps/{app}.bin")
    shutil.copyfile(ROOT / "_build/linux/Image", b / "linux/Image")
    shutil.copyfile(ROOT / "_build/initramfs.cpio", b / "initramfs.cpio")
    (b / "garden").unlink(missing_ok=True)
    (b / "garden").symlink_to("Garden.app/Contents/MacOS/garden")
    shutil.copyfile(metered(), b / "apps/meter.g.bin")


def prepare(model):
    OUT.mkdir(parents=True, exist_ok=True)
    if not (OUT / "root").exists():
        (OUT / "root").write_text(tempfile.mkdtemp(prefix="garden-reuse.", dir="/private/tmp"))
    fill_root()
    (build_root() / "model").unlink(missing_ok=True)
    tree = fixture_tree()
    with Instance("base").boot(*BARE) as vm:
        if model:
            digest = subprocess.run(["shasum", "-a", "256", model], capture_output=True, text=True, check=True).stdout.split()[0]
            assert digest == MODEL_SHA, digest
            # The command runs in the disposable root.
            blob = vm.cli("blob", "put", Path(model).resolve(), timeout=1200)
            assert MODEL_BLOB in blob, blob
            (build_root() / "model").touch()
        vm.src("import", tree, timeout=600)
        print("source", vm.src("hash", "main").split()[0])


def clone(name):
    b = build_root()
    subprocess.run(["cp", "-c", b / "base.store.img", b / f"{name}.store.img"], check=True)


# ---- Asking Home ----

class Paste(Clipboard):
    def garden(self, instance, op, *args):
        if op == "load":
            shutil.copyfile(ROOT / args[2], build_root() / "paste.bin")
            args = (*args[:2], "_build/paste.bin", *args[3:])
        return super().garden(instance, op, *args)


def visible(vm, label):
    """The middle of what shows of a label, or None."""
    m = re.search(r'glyph-run at \S+ \S+ visible ([.\d]+),([.\d]+) ([.\d]+)x([.\d]+) [^\n]*"' + re.escape(label) + r'"$', vm.cli("tree"), re.M)
    return m and (round(float(m[1]) + float(m[3]) / 2), round(float(m[2]) + float(m[4]) / 2))


def click(vm, label):
    x, y = until(lambda: visible(vm, label), 15, label)
    for event in (f"move {x} {y}", "down left", "up left"):
        vm.cli("input", event)
        time.sleep(.06)


def threads(vm):
    return [int(n) for n in re.findall(r"^thread (\d+):", vm.cli("thread", "list"), re.M)]


def submit(vm, paste, text):
    """Start a thread on main with text. Its number, and when Enter was pressed."""
    t = max(threads(vm)) + 1
    # The button is under the threads, whose column scrolls once it is full.
    vm.cli("input", "move 341 235", "wheel 0 -2400")
    time.sleep(.4)
    click(vm, "New thread")
    until(lambda: visible(vm, "Let's make something"), 10, "the empty composer")
    click(vm, "Let's make something")
    paste.paste(vm.name, text)
    until(lambda: not visible(vm, "Let's make something"), 10, "the pasted request")
    time.sleep(.3)
    size = vm.console.stat().st_size
    start = time.monotonic()
    vm.cli("input", "key 28 down", "key 28 up")
    until(lambda: text in vm.cli("thread", "read", t, check=False), 10, "the thread")
    return t, start, size


def reply(vm, t, start, size):
    """Wait for the model's message. The waiting count drops before it is recorded.
    Four attempts at the reply limit take about six minutes. A later one is a failure."""
    try:
        text = until(lambda: (s := vm.cli("thread", "read", t)) and re.search(r"^\d+ agent G model:", s, re.M) and s, 600, f"thread {t}")
    except RuntimeError as late:
        text = f"agent G model: {late}"
    seconds = time.monotonic() - start
    time.sleep(.2)
    events = re.findall(r"meter (prompt|answer) (\d+) (\d+)", vm.since(size))
    return dict(thread=t, seconds=round(seconds, 2), chat=text.split("agent G model:", 1)[1].strip(),
                asks=sum(k == "prompt" for k, _, _ in events),
                prompt=sum(int(n) for k, _, n in events if k == "prompt"),
                answer=sum(int(n) for k, _, n in events if k == "answer"))


# ---- Grading ----

def execute(vm, ref, name):
    size = vm.console.stat().st_size
    result = vm.cli("run", "-w", "15", name, ref, check=False)
    time.sleep(.1)
    log = result + "\n" + vm.since(size)
    if "cache commit failed" in log:
        raise RuntimeError(log)
    return log


def edit(vm, ref, *puts):
    """Put text into namespaces of ref and commit it."""
    vm.src("open", ref, "grade")
    try:
        for namespace, text in puts:
            vm.src("put", "grade", namespace, stdin=text)
        vm.src("commit", "grade", "grading fixture")
    finally:
        vm.src("abort", "grade", check=False)


def hashes(vm, ref, namespace):
    """The functions of a namespace in ref, each name's hash. Main's do not change in a run."""
    key = (vm.name, namespace)
    if ref == "main" and key in hashes.main:
        return hashes.main[key]
    listed = vm.src("list", ref, namespace)
    found = {m[2]: m[1] for m in re.finditer(r"^([0-9a-f]{64}) (?:scrub |raw )?fn (\w+)", listed, re.M)}
    if ref == "main":
        hashes.main[key] = found
    return found


hashes.main = {}


def definition(vm, ref, name):
    text = vm.src("show", ref, name, check=False).split("\n\n")[0]
    return "\n".join(line for line in text.splitlines() if not line.startswith("--"))


def called(vm, ref, case):
    """The case's functions the target reaches, through any helper the answer added.
    A definition is shown with the signature of everything it refers to, as the compiler resolved it."""
    known = set(case.helpers + case.wrong)
    seen, queue = {case.target}, [case.target]
    while queue:
        shown = vm.src("show", ref, f"{case.namespace}.{queue.pop()}", check=False)
        for other in re.findall(r"^(?:scrub |raw )?fn " + re.escape(case.namespace) + r"\.(\w+)", shown, re.M):
            if other not in seen:
                seen.add(other)
                if other not in known:
                    queue.append(other)
    return sorted((seen - {case.target}) & known)


def grade(vm, ref, case, label):
    """Run the hidden checks on ref's answer in a ref of their own."""
    vm.src("merge", label, ref)
    before, after = hashes(vm, "main", case.namespace), hashes(vm, ref, case.namespace)
    changed = [n for n in case.helpers + case.wrong if before[n] != after.get(n)]
    if case.namespace.startswith("sketch"):
        ok, why, log = sketch_case.grade(vm, label, case, edit, execute)
    else:
        edit(vm, label, ("reuse_check", cases.grader(case)))
        log = execute(vm, label, "reuse_check.main")
        got, want = re.findall(r"^\s*(?:\S+: )?(row \d+ .*)$", log, re.M), cases.wanted(case)
        wrong = [f"wanted {w}, got {g}" for w, g in zip(want, got + [None] * len(want)) if w != g]
        ok, why = not wrong and "exited with 0" in log, (wrong or [""])[0]
    if changed:
        ok, why = False, "changed " + " ".join(changed)
    return dict(passed=ok, why=why, log=log)


def control(pattern):
    """Every grader accepts a right answer and refuses a wrong one, and an unchanged stub fails."""
    name = "control" + re.sub(r"\W", "", pattern)
    clone(name)
    with Instance(name).boot(*BARE) as vm:
        seen, failed = set(), 0
        for case in cases.CASES:
            changed = case.name == "sketch-changed"
            if (case.namespace, case.target, changed) in seen or not re.search(pattern, case.name):
                continue
            seen.add((case.namespace, case.target, changed))
            for k, (want, text) in enumerate([(False, None)] + cases.controls(case)):
                ref = f"{case.name}-{k}"
                vm.src("merge", ref, "main")
                if text:
                    edit(vm, ref, (case.namespace, text))
                g = grade(vm, ref, case, ref + "-grade")
                good = g["passed"] == want
                failed += not good
                print("ok  " if good else "BAD ", ref, "passed" if g["passed"] else "refused", g["why"][:110],
                      called(vm, ref, case), "" if good else g["log"][-1500:], flush=True)
        assert not failed


def home(arm, patch):
    """This checkout's Home, or the one patch makes of it."""
    if not patch:
        return ROOT / "_build/apps/home.g.bin"
    tree = OUT / f"home-{arm}/src"
    shutil.rmtree(tree.parent, ignore_errors=True)
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    subprocess.run(["patch", "-s", "-p2", "-d", tree, "-i", patch.resolve()], check=True)
    return program(tree, "sys.home.main", tree.parent)


def run(arm, patch, named, pattern):
    b = build_root()
    if not (b / "model").exists():
        raise SystemExit("The store has no model. Run prepare with the GGUF first.")
    clone(arm)
    shutil.copyfile(home(arm, patch), b / f"apps/home-{arm}.bin")
    record = OUT / f"{arm}.jsonl"
    record.unlink(missing_ok=True)
    chosen = [c for c in cases.CASES if re.search(pattern, c.name)]
    with Instance(arm).boot("home=0", "gateway=1", "source=2", "gpu=3", "clipboard=4", "fs=5", "llm=6",
                            *[f"_build/apps/{a}.bin" for a in (f"home-{arm}", "gateway.g", "source", "gpu.g", "clipboard.g", "fs.g", "meter.g")]) as vm:
        until(lambda: "sys.llm: the model loaded in" in vm.since(0), 240, "the model")
        paste = Paste(ROOT / "_build", False)
        paste.cli = b / "garden"
        answers = []
        try:
            for case in chosen:
                text = cases.message(case, named)
                answers.append((case, text, reply(vm, *submit(vm, paste, text))))
                print(arm, case.name, answers[-1][2]["seconds"], "s", flush=True)
                if not answers[-1][2]["asks"]:
                    raise RuntimeError("the request did not reach the model: " + answers[-1][2]["chat"])
                # The source graph has 16 sessions, and Home keeps one open for each thread.
                vm.src("abort", f"thread-{answers[-1][2]['thread']}-work", check=False)
        finally:
            paste.close()
    vm.console.rename(OUT / f"{arm}.console")
    # Home, its windows and the model leave a build little memory, so the answers are graded without them.
    with Instance(arm).boot(*BARE) as vm:
        for case, text, r in answers:
            ref, target = f"thread-{r['thread']}", f"{case.namespace}.{case.target}"
            changed = vm.src("hash", ref, target, check=False).split()[:1] != vm.src("hash", "main", target).split()[:1]
            g = grade(vm, ref, case, f"grade-{r['thread']}") if changed else dict(passed=False, why="nothing committed", log="")
            row = dict(arm=arm, case=case.name, split=case.split, message=text, **r, committed=changed,
                       calls=called(vm, ref, case), body=definition(vm, ref, target), **g)
            with record.open("a") as f:
                f.write(json.dumps(row) + "\n")
            print(arm, case.name, "PASS" if row["passed"] else "FAIL", row["calls"], row["why"][:120], flush=True)


def table(arms):
    rows = {a: {r["case"]: r for r in map(json.loads, (OUT / f"{a}.jsonl").read_text().splitlines())} for a in arms}
    print("| Case | " + " | ".join(arms) + " |\n|---|" + "---|" * len(arms))
    for case in cases.CASES:
        cells = []
        for a in arms:
            r = rows[a].get(case.name)
            cells.append("" if r is None else ("pass" if r["passed"] else "fail") + (", " + "+".join(r["calls"]) if r["calls"] else "")
                         + (f", {r['asks']} asks" if r["asks"] > 1 else ""))
        if any(cells):
            print(f"| {case.name} | " + " | ".join(cells) + " |")
    for split in ("dev", "held"):
        for a in arms:
            got = [r for r in rows[a].values() if r["split"] == split]
            if got:
                med = lambda k: round(statistics.median(r[k] for r in got), 1)
                print(f"{split} {a}: passed {sum(r['passed'] for r in got)}/{len(got)}, first turn "
                      f"{sum(r['passed'] and r['asks'] == 1 for r in got)}, asks {sum(r['asks'] for r in got)}, "
                      f"tokens in {sum(r['prompt'] for r in got)} out {sum(r['answer'] for r in got)}, "
                      f"median in {med('prompt')} out {med('answer')} seconds {med('seconds')}")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest="op", required=True)
    s.add_parser("prepare").add_argument("model", nargs="?", help="omit it for the controls alone")
    s.add_parser("control").add_argument("--cases", default="", help="as run's, so that parts can run side by side")
    q = s.add_parser("run")
    q.add_argument("arm")
    q.add_argument("--patch", type=Path, help="a change to src/ to build Home with, such as tests/home_reuse/arms/after.patch")
    q.add_argument("--named", action="store_true", help="add the experimenter's hint to each message")
    q.add_argument("--cases", default="", help="a regular expression on case names")
    s.add_parser("table").add_argument("arms", nargs="+")
    a = p.parse_args()
    if a.op == "prepare":
        prepare(a.model)
    elif a.op == "control":
        control(a.cases)
    elif a.op == "run":
        run(a.arm, a.patch, a.named, a.cases)
    else:
        table(a.arms)
