#!/usr/bin/env python3
"""Install the distributed desktop once and reopen a personal choice after a rebuild."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from compiler_checks import app_jobs
from desktop.recovery import HOME, cell_records, program_output, show_home, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
ENTRY = "sys.garden.main"
# Home, its Personal volume and the cell that links shared projects. A
# program that Home starts without a name also gets #0. This test opens none.
DESKTOP = {HOME, HOME + ".files", HOME + "#0"}


def exercise(profile):
    name = "install" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    options = ["offscreen=1", "service=0", "network=0"]
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")

    def garden(op, *args, text=None, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                           input=text, capture_output=True, text=True, timeout=600)
        assert (r.returncode == 0) == ok, (op, args, r.stdout, r.stderr)
        return r.stdout.strip() if ok else r.stderr.strip()

    def src(*args, **kwargs):
        return garden("src", *args, **kwargs)

    def head(ref):
        return src("log", ref).split()[0]

    def log():
        return console.read_text(errors="replace")

    def desktop_cells():
        cells = cell_records(name)
        if DESKTOP <= cells.keys():
            return cells

    def installed(root, first):
        ready = "init: G root ready" + (", current copied to good" if first else "")
        wait(lambda: ready in log(), "Home's first frame")
        assert f"{root} in slot current" in log(), log()
        if not first:
            assert "current copied to good" not in log(), log()
        slots = garden("roots")
        assert f"current: root {root}, attempts 0 (running)" in slots, slots
        assert f"good: root {root}, attempts 0" in slots, slots
        cells = wait(desktop_cells, "Home and its cells")
        services = DESKTOP | {"#system", "/garden/_build/apps/fs.g.bin",
                              "source", "#gateway", "#gpu", "#clipboard", "vault"}
        assert services <= cells.keys(), cells
        return slots

    def checkout():
        # The role line of run.sh dev, on this test's disk with the host agent off.
        garden("boot", *options, "home=0", "gateway=1", "source=2", "gpu=3", "clipboard=4", "fs=5", "llm=6",
               "_build/apps/home.g.bin", "_build/apps/gateway.g.bin", "_build/apps/source.bin",
               "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin", "_build/apps/fs.g.bin",
               "_build/apps/llm.g.bin")
        wait(lambda: "home: on screen" in log(), "checkout Home")
        print("checkout", sorted(cell_records(name)), flush=True)

    def say(key):
        garden("input", "move 1096 744", "down left", "up left", f"key {key} down", f"key {key} up",
               "key 28 down", "key 28 up")

    def counter(code, label, n):
        start = console.stat().st_size
        assert "exited with 0" in garden("start", "-w", "100", code, label)
        output = program_output(console, start, label)
        assert f"counter: {n}\n" in output, output

    shutil.copytree(ROOT / "src", profile / "src", ignore=shutil.ignore_patterns(".base"))
    with (profile / "disk.img").open("xb") as image:
        image.truncate(1 << 30)
    disk.symlink_to(profile / "disk.img")
    try:
        checkout()
        src("import", profile / "src")
        base = (profile / "src/.base").read_text().strip()
        src("merge", "upstream", base)
        src("abort", "mirror")
        assert head("main") == head("upstream") == base
        shipped = src("hash", base, ENTRY).split()[0]
        original = (ROOT / "src/sys/garden.g").read_text()
        assert src("show", base, ENTRY).startswith(original.split("\n\n", 1)[0])

        src("open", "main", "work")
        src("put", "work", "studio", text="fn idea -> int = 70\n")
        first_work = src("commit", "work", "My work")
        src("put", "work", "studio", text="fn idea -> int = 71\n")
        unfinished = src("hash", "work")
        assert unfinished != src("hash", first_work)
        code = src("hash", base, "tests.counter.main").split()[1]
        counter(code, "visits", 1)
        say(30)
        wait(lambda: "thread 2:" in garden("thread", "list"), "checkout conversation")
        assert "Person: a" in garden("thread", "read", "2")
        blob = garden("blob", "put", "-", text="iris")
        assert garden("blob", "read", blob) == "iris"

        # A trial uses a temporary display workspace and filesystem.
        # Activation alone can grant their persistent counterparts.
        assert shipped in garden("stage", shipped)
        garden("collect")
        garden("halt")
        garden("boot", *options, "system=" + shipped)
        wait(lambda: "init: G root ready" in log(), "trial frame")
        assert "#display" in cell_records(name)
        assert "thread 2:" not in garden("thread", "list")
        assert "no blob" in garden("blob", "read", blob, ok=False)
        garden("halt")

        garden("boot", *options, "gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("activate", shipped)
        installed(shipped, True)
        assert "desktop: local model unavailable" not in log()
        show_home(garden)
        print("confirmed", base, ENTRY, shipped, flush=True)
        assert head("main") == first_work and head("upstream") == base
        assert "70" in src("show", first_work, "studio.idea")
        assert src("hash", "work") == unfinished
        assert "71" in src("show", "work", "studio.idea")
        counter(code, "visits", 2)
        counter(code, "other", 1)
        assert "Person: a" in garden("thread", "read", "2")
        assert garden("blob", "read", blob) == "iris"
        another = garden("blob", "put", "-", text="crocus")
        say(48)
        wait(lambda: "thread 3:" in garden("thread", "list"), "installed conversation")
        assert "Person: b" in garden("thread", "read", "3")
        assert re.search(r"thread 2: .* 1 waiting,", garden("thread", "list"))
        garden("thread", "say", "2", "Outside reply")
        print("installed", sorted(cell_records(name)), flush=True)

        # Select an edit to the installed entry. Then move main past it and
        # leave a third edition uncommitted. No boot should follow either.
        assert original.count("  root.run") == 1

        def edit(edition):
            body = original.replace("  root.run", f'  print "{edition} desktop\\n"\n  root.run')
            src("put", "editor", "sys.garden", text=body)

        src("open", "main", "editor")
        # Prepare an optional program from its own revision, without its blob.
        weight = "C8cpdxcHfxpBzyYsLBbSCToAnjZpT8w99tRKTjmwo118"
        src("put", "editor", "probe", text=f'''const WEIGHTS str = blob "{weight}"

fn main boot rchan sys.llm.Grant = {{
  assert WEIGHTS.len == 7 && WEIGHTS[0] == 119
  tests.llm_probe.run boot 2
}}
''')
        revision = src("commit", "editor", "My model")
        src("build", "probe.main", revision)
        model = src("hash", revision, "probe.main").split()[1]

        edit("chosen")
        src("put", "editor", "sys.garden", text=f'''fn model -> opt prog rchan llm.Grant = {{
  let code = "{model}"
  if !home.look.ishex code then {{
    print "desktop: invalid local model hash\\n"
    return None
  }}
  decode prog rchan llm.Grant (home.look.unhex code)
}}
''')
        src("put", "editor", "sys.home.frame", text="const BAR int = 32\n")
        # Only this copy of Home faults on F12.
        # Show appends the signatures of referenced definitions.
        driver = src("show", base, "sys.desktop.oninput").split("\n\n", 1)[0]
        hook = "fn oninput c ref Caps, r InputRecord = {"
        assert driver.count(hook) == 1
        src("put", "editor", "sys.desktop", text=driver.replace(hook, hook + '''
  if r.kind == Key && r.value == 1 && r.code == 88 then panic "test: replace Home"'''))
        # Exercise the same archive with a changed filesystem. Recovery
        # after the vault starts must not add a vault compartment.
        src("put", "editor", "sys.fs", text='''fn main boot rchan Mount = {
  var m = try recv boot
  if m.notices then panic "unexpected vault grant"
  let mounted = mount (ref m)
  print "test: mounted without vault\\n"
  sessions m mounted
}
''')
        reviewed = src("commit", "editor", "My desktop")
        custom = src("hash", reviewed, ENTRY).split()[0]
        assert custom != shipped
        owner = "sys.home.session"
        assert src("hash", reviewed, owner).split()[1] != src("hash", base, owner).split()[1]
        # The decoded hash is outside the selection. Appending a build
        # to the compiler cache cannot grant the supervisor that worker.
        def choose(root):
            approval = re.search(r"if=[0-9a-f]{64}", garden("roots", root))[0]
            assert root in garden("stage", root, approval)
            build, approval = re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", garden("roots")).groups()
            assert f"committed {build} for next boot" in garden("choose", build, approval)
            return build

        build = choose(custom)
        # The small test model can be an ordinary declared dependency.
        src("put", "editor", "sys.garden",
            text="fn model -> opt prog rchan llm.Grant = Some (prog probe.main)\n")
        # The shipped desktop fills all 16 entries of a boot slot. Make room
        # by leaving out the program that runs a project's versions.
        src("put", "editor", "sys.home.versions", text="fn advance = { }\n")
        declared = src("commit", "editor", "Declare the model dependency")
        with_model = src("hash", declared, ENTRY).split()[0]
        assert with_model != custom

        # Later edits restore the shipped None and replace the model source.
        # The installed composition must keep using the reviewed program.
        edit("later")
        src("put", "editor", "probe", text='fn main boot rchan sys.llm.Grant = { panic "unselected model" }\n')
        personal = src("commit", "editor", "More work")
        assert src("hash", personal, "probe.main").split()[1] != model
        assert " = None" in src("show", personal, "sys.garden.model")
        edit("draft")
        draft = src("hash", "editor")
        assert draft != src("hash", personal)
        garden("halt")

        # Rebuild the image with the same foundation and compiler grants.
        subprocess.run(["gmake", "build", "-W", "_build/build-grants"], cwd=ROOT, check=True, timeout=600)
        answer = "G model: The local model answered."
        for root in (custom, with_model):
            garden("boot", *options)
            slots = installed(root, True)
            assert f"build {build}" in slots.split("good:")[0], slots
            assert "chosen desktop" in log()
            assert "Person: a" in garden("thread", "read", "2")
            assert "Outside reply" in garden("thread", "read", "2")
            assert "Person: b" in garden("thread", "read", "3")
            assert garden("blob", "read", another) == "crocus"
            if root == custom:
                index, _ = cell_records(name)["/garden/_build/apps/fs.g.bin"]
                garden("stop", "-w", "5", str(index))
                wait(lambda: log().count("test: mounted without vault") == 2, "filesystem restart")
                assert garden("blob", "read", blob) == "iris"
                assert "desktop: local model unavailable" in log()
                assert re.search(r"thread 3: .* 1 waiting,", garden("thread", "list"))
                assert garden("blob", "put", "-", text="weights") == weight
                # Even with both cached code and weights, a decoded hash
                # cannot add a dependency to the installed selection.
                garden("halt")
                garden("boot", *options)
                installed(custom, False)
                assert "desktop: local model unavailable" in log()
                assert app_jobs(log()) == 0
                assert re.search(r"thread 3: .* 1 waiting,", garden("thread", "list"))
                build = choose(with_model)
            else:
                wait(lambda: answer in garden("thread", "read", "3"), "model answer")
                show_home(garden)
                say(46)
                wait(lambda: "llm_probe: holding ask" in log(), "pending conversation")
                assert "Person: c" in garden("thread", "read", "4")
                before = wait(desktop_cells, "desktop before replacement")
                garden("input", "key 88 down", "key 88 up")
                wait(lambda: "replacement compositor presented" in log(), "Home replacement")
                after = wait(desktop_cells, "replacement Home and its cells")
                changed = {label for label in before if before[label] != after.get(label)}
                assert changed == DESKTOP, (before, after)
                wait(lambda: answer in garden("thread", "read", "4"), "replacement model answer")
                recovered = garden("thread", "read", "4")
                assert recovered.count("Person: c") == 1 and recovered.count(answer) == 1
                wait(lambda: log().count("llm_probe: conversation") == 3
                     and log().count("llm_probe: held conversation dropped") == 1, "the probe's conversations")
                assert log().count("llm_probe: GPU") == 1
                assert app_jobs(log()) == 0
            assert head("upstream") == base and head("main") == personal
            assert src("hash", "editor") == draft
            assert src("hash", reviewed, ENTRY).split()[0] == custom
            assert "chosen desktop" in src("show", reviewed, ENTRY)
            assert "later desktop" in src("show", "main", ENTRY)
            assert "draft desktop" in src("show", "editor", ENTRY)
            garden("halt")
        garden("boot", *options)
        installed(with_model, False)
        assert app_jobs(log()) == 0
        assert garden("thread", "read", "4").count(answer) == 1
        garden("halt")
        print("reopened", with_model, "at", declared, "with newer main and draft", flush=True)

        checkout()
        assert "Person: a" in garden("thread", "read", "2")
        assert "Person: b" in garden("thread", "read", "3")
        recovered = garden("thread", "read", "4")
        assert recovered.count("Person: c") == 1 and recovered.count(answer) == 1
        assert garden("blob", "read", blob) == "iris"
        assert garden("blob", "read", another) == "crocus"
        assert head("main") == personal and head("upstream") == base
        assert src("hash", "editor") == draft and src("hash", "work") == unfinished
        assert "70" in src("show", first_work, "studio.idea")
        counter(code, "visits", 3)
        counter(code, "other", 2)
        print("checkout conversation and blob intact, independent app shared", flush=True)
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        disk.unlink()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
