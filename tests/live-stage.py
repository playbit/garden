#!/usr/bin/env python3
"""G4 live Source staging and next-boot choice through the operator of a confirmed desktop."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import struct
import subprocess
import tempfile
import uuid

from compiler_checks import app_jobs, no_compiler
from desktop.recovery import cell_records, show_home, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(profile):
    name = "st" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    # Occupy cell 1 before init starts Source. Its live index differs from
    # the Source binary's position in the service table.
    # Keep the entry at sys.garden.main and call the shipped body from it.
    stock = tree / "sys/stock.g"
    (tree / "sys/garden.g").rename(stock)
    # Keep the retained-blob test independent of a live filesystem.
    stock.write_text(stock.read_text().replace("  try sendraw ready (encode (prog fs.main)) None\n", ""))
    shutil.copyfile(ROOT / "tests/fixtures/live-stage.g", tree / "sys/garden.g")
    (tree / "studio.g").write_text('fn machines -> str = "Studio"\n')
    # Keep the edited display program’s persistent visits. Its connection
    # must refuse both operator records before it presents.
    home = tree / "sys/home.g"
    text = home.read_text()
    start = text.index("fn desktop connection")
    home.write_text(text[:text.index("{", start)] + """{
  use std.gateway
  visits = visits + 1
  commit visits
  print "Home visit " visits "\\n"
  var h = connection
  var w = window
  if let g = h.gateway then {
    var request = arr 72 byte
    for i in 0..2 {
      let op = if i == 0 then u32 35 else u32 37
      store request 0 op
      store request 4 (u32 64)
      try send g.out (encode request)
      loop {
        let m = try recv g.inbox
        if let e = gateway.fault m then {
          assert e.kind == op
          assert e.reason == (if op == 35 then gateway.ErrorHome else gateway.ErrorType)
          break
        }
        assert gateway.told m
      }
    }
    h.gateway = Some g
  } else panic "missing gateway"
""" + text[text.index("  toggle SOURCEROW", start):] + "\npersist visits int\n")

    def garden(op, *args, stdin=None, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                           capture_output=True, text=True, input=stdin, timeout=600)
        out = r.stdout + r.stderr
        assert (r.returncode == 0) == ok, (op, args, out[-1600:])
        return out

    def log():
        return console.read_text(errors="replace")

    def click(label):
        def locate():
            hits = re.findall(r' visible (\d+),(\d+) (\d+)x(\d+) color \w+ "' + re.escape(label) + '"', garden("tree"))
            # The sidebar also says This instance.
            return hits and hits[-1]
        x, y, w, h = map(int, wait(locate, label))
        garden("input", f"move {x+w//2} {y+h//2}", "down left", "up left")

    def revision(n):
        session = f"edit{n}"
        garden("src", "open", "main", session)
        garden("src", "put", session, "sys.garden", stdin=f"fn revision -> int = {n}\n")
        garden("src", "commit", session, f"System {n}")
        return garden("src", "hash", "main", "sys.garden.main").split()[0]

    def condition(selection):
        return re.search(r"if=[0-9a-f]{64}", garden("roots", selection))[0]

    opts = ["offscreen=1", "network=0", "service=0"]
    # Live native builds need the installed desktop's bootstrap budget.
    # Keep offline return and no-compiler boots at the default size.
    compiler_memory = ["mem=4096"]
    with (profile / "disk.img").open("xb") as f:
        f.truncate(512 << 20)
    disk.symlink_to(profile / "disk.img")

    def manage(compiler=False):
        services = [*compiler_memory, "fs=2"] if compiler else ["buildport=0"]
        garden("boot", *opts, "gateway=0", "source=1", *services,
               "_build/apps/gateway.g.bin", "_build/apps/source.bin",
               *(["_build/apps/fs.g.bin"] if compiler else []))

    def headers():
        # Compare every byte, including the bindings and ordered closure.
        with socket.socket(socket.AF_UNIX) as sock:
            sock.settimeout(10)
            sock.connect(str(BUILD / (name + ".sock")))
            sock.sendall(struct.pack("<II", 19, 0))  # AGENT_ROOTS
            with sock.makefile("rb") as f:
                rows = []
                for i in range(3):
                    assert struct.unpack("<III", f.read(12)) == (112, 1288, i)
                    rows.append(f.read(1284)[4:])
                assert struct.unpack("<II", f.read(8)) == (128, 48)  # AGENT_INSTALLATION
                info = f.read(48)
                assert any(info[:16])
                assert struct.unpack("<IIIIq", f.read(24)) == (107, 16, 19, 0, 3)
                return rows

    # What init and the owner said of a selection, beside the selection.
    def approval_of(header):
        return header[205:237]

    def unapproved(header):
        return header[:205] + header[237:]

    def choice():
        return re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", garden("roots")).groups()

    def direct(image, line, *args, interrupt=False):
        cmd = [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
               "console=hvc0 driver_async_probe=virtio-pci " + line,
               "2048", "4", "disk=" + str(image), *args]
        offline = dict(env, GARDEN_BUILD_PORT="0")
        if interrupt:
            trace = profile / "cut.log"
            with trace.open("wb") as f, subprocess.Popen(cmd, env=offline, cwd=ROOT,
                                                       stdout=f, stderr=f) as proc:
                try:
                    wait(lambda: b"return before readiness" in trace.read_bytes() or proc.poll() is not None,
                         "return before readiness")
                finally:
                    proc.kill()
            text = trace.read_text(errors="replace")
            assert "return before readiness" in text and no_compiler(text), text
            return text
        result = subprocess.run(cmd, env=offline, cwd=ROOT, capture_output=True, text=True, timeout=90)
        text = result.stdout + result.stderr
        assert no_compiler(text)
        return text

    try:
        manage(True)
        # Only management supplies this blob. Live stages of B and C
        # must reuse it without a filesystem session in the first cell.
        panel = profile / "panel"
        panel.write_bytes(b"iris")
        blob = garden("blob", "put", panel).strip()
        with (tree / "sys/platform.g").open("a") as platform:
            platform.write(f'const PANEL str = blob "{blob}"\n')
        garden("src", "import", tree)
        garden("src", "open", "main", "personal")
        garden("src", "put", "personal", "studio", stdin='fn machines -> str = "Iris Studio"\n')
        garden("src", "commit", "personal", "Personal name")
        garden("src", "open", "main", "scratch")
        garden("src", "put", "scratch", "iris", stdin="fn idea -> int = 70\n")
        a = garden("src", "hash", "main", "sys.garden.main").split()[0]
        assert a in garden("stage", a)
        garden("collect")
        garden("activate", a)
        wait(lambda: "current copied to good" in log(), "confirmed desktop")
        original, _, first_trial = headers()
        assert unapproved(original) == unapproved(first_trial) and original != first_trial
        assert "saved garden.txt 2 irises" in log()
        before = cell_records(name)
        assert before["source"][0] == 2 and "/garden/_build/apps/fs.g.bin" not in before, before
        first = garden("roots")
        assert first.count("root " + a) == 3, first
        print("confirmed", a, flush=True)

        # The editable ref moves before approval. Only the reviewed hash may run.
        b = revision(2)
        commit = garden("src", "log", "main").split()[0]
        garden("roots", "home", ok=False)
        show_home(garden)
        click("Source")
        click("Use this system on…")
        wait(lambda: commit in garden("tree"), "pinned commit")
        c = revision(3)
        click("This instance")
        wait(lambda: "Requested local review" in garden("tree"), "proposal")
        review = garden("roots", "home")
        assert "Home requests sys.garden.main at commit " + commit in review
        installation = bytes.fromhex(re.search(r"installation ([0-9a-f]{32})", review)[1])
        another = bytes([installation[0] ^ 1]) + installation[1:]
        selection = bytes.fromhex(b) + original + first_trial
        approval = "if=" + sha256(installation + selection).hexdigest()
        assert f"stage {b} {approval}" in review
        foreign = "if=" + sha256(another + selection).hexdigest()
        assert "changed since review" in garden("stage", b, foreign, ok=False)
        assert headers() == [original, original, first_trial]
        other = condition(c)
        assert len({a, b, c}) == 3
        garden("stage", b, ok=False)
        assert headers() == [original, original, first_trial]
        assert "changed since review" in garden("stage", c, approval, ok=False)
        before_stage = app_jobs(log())
        assert b in garden("stage", b, approval)
        staged = garden("roots", c)
        assert f"trial: root {b}" in staged and staged.count("root " + a) == 2
        jobs = app_jobs(log())
        assert jobs > before_stage
        assert "changed since review" in garden("stage", c, other, ok=False)
        assert jobs == app_jobs(log())
        missing = "ff" * 32
        assert "incomplete local source" in garden("stage", missing, condition(missing), ok=False)
        garden("activate", b, ok=False)
        garden("good", ok=False)
        assert garden("roots", c) == staged
        assert cell_records(name) == before
        assert "Requested local review" in garden("tree")
        print("staged", b, "while main moved to", c, flush=True)

        garden("collect")
        current, good, prepared = headers()
        assert current == good == original
        build, approval = choice()
        running = original[140:172]
        candidate = prepared[140:172]
        assert build == candidate.hex()
        assert approval == "if=" + sha256(installation + running + candidate + current + prepared).hexdigest()
        foreign = "if=" + sha256(another + running + candidate + current + prepared).hexdigest()
        assert "changed since review" in garden("choose", build, foreign, ok=False)
        # One stale observation at a time, including a different build
        # with the same Source hash and a trial that still names B.
        rebuilt = bytearray(prepared)
        rebuilt[288:320] = original[288:320]
        count = struct.unpack_from("<I", rebuilt, 136)[0]
        rebuilt[140:172] = sha256(b"GRDNBOOT4" + rebuilt[40:140] + rebuilt[256:256+64*count]
                                  + rebuilt[204:205] + rebuilt[172:172+2*count]).digest()
        for observation in (candidate + candidate + current + prepared,
                            running + candidate + prepared + prepared,
                            running + candidate + current + rebuilt):
            stale = "if=" + sha256(installation + observation).hexdigest()
            assert "changed since review" in garden("choose", build, stale, ok=False)
        assert "changed since review" in garden("choose", b, approval, ok=False)
        wrong = rebuilt[140:172]
        stale = "if=" + sha256(installation + running + wrong + current + prepared).hexdigest()
        assert "changed since review" in garden("choose", wrong.hex(), stale, ok=False)
        assert headers() == [original, original, prepared]
        assert f"committed {build} for next boot" in garden("choose", build, approval)
        assert "changed since review" in garden("choose", build, approval, ok=False)
        assert "-7" in garden("good", ok=False)
        garden("activate", b, ok=False)
        garden("stage", c, "if=" + sha256(installation + bytes.fromhex(c) + headers()[0] + prepared).hexdigest(), ok=False)
        pending = garden("roots")
        assert f"good: root {a}, attempts 0 (running)" in pending and pending.count("(running)") == 1
        assert f"current: root {b}, attempts 0" in pending
        # The owner's choice changes the approval and nothing else.
        chosen = headers()[0]
        assert unapproved(chosen) == unapproved(prepared) and approval_of(chosen) != approval_of(prepared)
        assert any(approval_of(prepared)) and any(approval_of(chosen))
        assert headers() == [chosen, original, prepared]
        garden("src", "put", "scratch", "iris", stdin="fn idea -> int = 71\n")
        garden("collect")
        assert cell_records(name) == before
        assert "Requested local review" in garden("tree")
        assert headers() == [chosen, original, prepared]
        assert jobs == app_jobs(log())
        print("committed", build, "A still running, saved draft after choice")
        garden("halt")
        garden("boot", *opts, "buildport=0")
        wait(lambda: "current copied to good" in log(), "B confirmation")
        assert f"{b} in slot current, attempt 1" in log() and no_compiler(log()), log()
        assert "Home visit 2" in log() and "revision 2 Iris Studio" in log()
        assert "irises and poppies" in log()
        garden("halt")

        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B")
        garden("roots", "home", ok=False)
        assert c in garden("stage", c, condition(c))
        current, good, trial = headers()
        assert current == good and current[40:72].hex() == b and trial[40:72].hex() == c
        unused = profile / "unused"
        unused.write_bytes(b"discard after staging")
        garbage = sha256(unused.read_bytes()).hexdigest()
        assert garbage in garden("push", unused)
        assert garbage in garden("binaries")
        garden("collect")
        garden("halt")
        # The verified index lists unpinned builds by code. With no
        # build grant we can compare the exact executable digests.
        manage()
        inventory = garden("binaries")
        assert garbage not in inventory

        def executables(header):
            count = struct.unpack_from("<I", header, 136)[0]
            return {header[288 + i*64:320 + i*64].hex() for i in range(count)}

        sizes = dict(re.findall(r"binary ([0-9a-f]{64}): (\d+) bytes", inventory))
        retained = executables(original)
        assert retained <= sizes.keys(), (retained - sizes.keys(), inventory)
        extra = retained - executables(current) - executables(trial)
        assert original[288:320].hex() in extra
        print("A-only executable bytes", sum(int(sizes[key]) for key in extra), flush=True)
        assert headers() == [current, good, trial]
        print("B confirmed, C prepared, garbage collected, retained", len(retained), "images", flush=True)
        garden("halt")

        # Only disk.img in this disposable profile gets its persistent
        # build-cache key. Keep the original stopped while exercising
        # each interruption on a separate clone at that path.
        image = profile / "disk.img"
        saved = profile / "confirmed.img"
        image.rename(saved)

        def fresh_copy():
            clone = profile / "copy.img"
            subprocess.run(["cp", "-c", saved, clone], check=True)
            clone.replace(image)

        # On a stopped copy, interrupt one request before dispatch and
        # lose the next reply entirely. Inspect from another connection.
        fresh_copy()
        garden("boot", *opts, "buildport=0", "system=" + c)
        wait(lambda: "init: G root ready" in log(), "offline trial")
        assert "revision 3 Iris Studio" in log() and "current copied to good" not in log()
        assert no_compiler(log())
        garden("roots", ok=False)
        garden("halt")
        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B after explicit trial")

        # On this copy only, a binary leaf claims A's retained Source
        # digest. The operator must not offer to stage A for this commit.
        leaf = profile / "leaf"
        (leaf / "sys/garden").mkdir(parents=True)
        shutil.copyfile(ROOT / "src/prelude.g", leaf / "prelude.g")
        (leaf / "sys/garden/main.binary.g").write_text(a + "\n")
        garden("src", "open", "main", "leaf")
        garden("src", "import", "leaf", leaf)
        garden("src", "commit", "leaf", "Substitute binary leaf")
        assert garden("src", "hash", "main", "sys.garden.main").split() == [a, a, "sys.garden.main"]
        show_home(garden)
        click("Source")
        click("Use this system on…")
        wait(lambda: "sys.garden.main at commit" in garden("tree"), "leaf commit")
        click("This instance")
        wait(lambda: "Requested local review" in garden("tree"), "leaf proposal")
        assert "binary leaf" in garden("roots", "home", ok=False)
        assert headers() == [current, good, trial]
        print("binary leaf cannot substitute a stored root", flush=True)

        build, approval = choice()
        record = struct.pack("<II", 37, 64) + bytes.fromhex(build + approval[3:])
        for message in (record[:-1], record):
            assert headers() == [current, good, trial]
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(10)
                client.connect(str(BUILD / (name + ".sock")))
                client.sendall(message)
                if message == record:
                    wait(lambda: unapproved(headers()[0]) == unapproved(trial), "commit without reading reply")
                    picked = headers()[0]
                    assert approval_of(picked) != approval_of(trial) and headers() == [picked, good, trial]
        assert f"good: root {b}, attempts 0 (running)" in garden("roots")
        assert "71" in garden("src", "show", "scratch", "iris.idea")

        def power_cut():
            pid = int((BUILD / (name + ".pid")).read_text())
            os.kill(pid, signal.SIGKILL)

            def gone():
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    return True

            wait(gone, "power cut")

        power_cut()
        garden("boot", *opts, "buildport=0")
        wait(lambda: "current copied to good" in log(), "C confirmation")
        assert f"{c} in slot current, attempt 1" in log() and no_compiler(log())
        garden("halt")
        print("explicit trial, interrupted request, lost reply and power cut passed")

        # Interrupt a complete request without waiting for an answer.
        # Either side of SYNC is legal, never a torn or attempted build.
        fresh_copy()
        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B before cut")
        assert choice() == (build, approval)
        with socket.socket(socket.AF_UNIX) as client:
            client.connect(str(BUILD / (name + ".sock")))
            client.sendall(record)
            power_cut()
        manage()
        garden("choose", build, approval, ok=False)
        recovered = headers()
        assert recovered in ([current, good, trial], [picked, good, trial])
        print("interrupted choice reopened", "B" if recovered[0] == current else "C")
        garden("halt")

        # Cut power on attempt one. Without a GPU the second attempt
        # fails. Another request must not reset the spent counter.
        fresh_copy()
        output = direct(image, "system=previous", interrupt=True)
        assert "previous build installed" in output and "current copied to good" not in output, output
        manage()
        spent = bytearray(original)
        struct.pack_into("<I", spent, 16, 1)
        assert headers() == [spent, good, trial]
        garden("halt")
        output = direct(image, "")
        assert f"{a} in slot current, attempt 2" in output and "booting good" in output, output
        assert "previous requires confirmed current" in direct(image, "system=previous")
        manage()
        struct.pack_into("<I", spent, 16, 2)
        assert headers() == [spent, good, trial]
        garden("halt")
        garden("boot", *opts, "buildport=0")
        wait(lambda: "init: G root ready" in log(), "B fallback")
        assert "revision 2 Iris Studio" in log() and "current copied to good" not in log()
        garden("halt")
        print("unconfirmed return fell back to B and preserved C", flush=True)

        # Fault injection only. The actual recovery invocation below
        # receives neither a share nor a binary nor a remembered digest.
        fresh_copy()
        target = profile / "share/_build/apps"
        target.mkdir(parents=True)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                        ROOT / "tests/fixtures/previous-missing.c", profile], check=True)
        shutil.copyfile(profile / "app.bin", target / "init.bin")
        assert "removed executable" in direct(image, "share=garden -- /garden/_build/apps/init.bin",
                                              "share=" + str(profile / "share"))
        refused = direct(image, "system=previous")
        assert "previous executable missing or corrupt" in refused, refused
        manage()
        assert headers() == [current, good, trial]
        garden("halt")
        # On another copy put A in trial so the same missing
        # executable also exercises live preflight.
        fresh_copy()
        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B before restaging A")
        assert a in garden("stage", a, condition(a))
        assert [unapproved(h) for h in headers()] == [unapproved(h) for h in (current, good, original)]
        build, approval = choice()
        garden("halt")
        assert "removed executable" in direct(image, "share=garden -- /garden/_build/apps/init.bin",
                                             "share=" + str(profile / "share"))
        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B with missing A")
        assert "missing or corrupt" in garden("choose", build, approval, ok=False)
        assert [unapproved(h) for h in headers()] == [unapproved(h) for h in (current, good, original)]
        garden("halt")
        print("missing executable refused before live choice and return", flush=True)

        # Edits by someone with the stopped disk and not the key. Bedrock
        # and init accept each slot, whose binding is recomputed.
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                        ROOT / "tests/fixtures/selection-edit.c", profile], check=True)
        shutil.copyfile(profile / "app.bin", target / "init.bin")
        shutil.copyfile(BUILD / "apps/gateway.g.bin", target / "gateway.g.bin")

        def edited(edit, copy=True):
            if copy:
                fresh_copy()
            cells = " ".join(["/garden/_build/apps/gateway.g.bin"] * edit + ["/garden/_build/apps/init.bin"])
            out = direct(image, f"share=garden first={edit} -- " + cells, "share=" + str(profile / "share"))
            assert "edited selection" in out, out

        def boot_edited(why, *words):
            garden("boot", *opts, *compiler_memory, *words)
            wait(lambda: "init: G root ready" in log(), why)

        refusal = "current was not chosen on this installation: good is unchanged"
        edited(1)
        boot_edited("B without build rows")
        assert f"current: root {b}, attempts 0 (running)" in garden("roots")
        garden("halt")
        for edit, what in ((3, "added edge"), (4, "staged selection"), (2, "changed child")):
            edited(edit)
            boot_edited(what)
            assert refusal in log() and "current copied to good" not in log(), log()
            # Its gateway still lists cells and halts, as on any boot.
            garden("roots", ok=False)
            garden("stage", c, ok=False)
            garden("halt")
        boot_edited("changed child again")
        wait(lambda: "Home: on screen" in log(), "changed child")
        assert "attempt 2" in log() and refusal in log()
        garden("halt")
        boot_edited("B from good")
        wait(lambda: "home: on screen" in log(), "original child")
        assert "booting good" in log() and refusal not in log()
        assert "gateway" in garden("cells")
        garden("halt")
        edited(8)
        boot_edited("B from a version 4 slot")
        assert "revision 2 Iris Studio" in log() and "irises and poppies" in log()
        assert refusal not in log()
        garden("roots", ok=False)
        garden("halt")
        edited(6)
        boot_edited("B after a refused commit")
        assert unapproved(headers()[2]) == unapproved(trial) and headers()[:2] == [current, good]
        garden("halt")
        # The boot line may name what init prepared, and only that.
        fresh_copy()
        boot_edited("the prepared trial", "system=" + c)
        assert "revision 3 Iris Studio" in log()
        garden("binaries")
        garden("halt")
        edited(5)
        boot_edited("a changed trial", "system=" + c)
        garden("binaries", ok=False)
        garden("halt")
        boot_edited("B with a changed trial")
        assert "not prepared on this installation" in garden("choose", *choice(), ok=False)
        assert headers()[:2] == [current, good]
        garden("halt")
        # Trial holds another build of B's source. That hash names neither.
        edited(7)
        manage()
        other = headers()[2]
        assert other[40:72] == current[40:72] and other[140:172] != current[140:172]
        assert "two builds" in garden("activate", b, ok=False)
        assert headers() == [current, good, other]
        garden("halt")
        assert "two builds of this source" in direct(image, "system=" + b)
        output = direct(image, "system=" + other[140:172].hex())
        assert f"is a build of {b}" in output and f"{b} in slot trial, chosen by system=" in output, output
        manage()
        garden("activate", good[140:172].hex())
        wait(lambda: "init: G root ready" in log(), "B by its build hash")
        garden("halt")
        manage()
        assert headers() == [current, good, other]
        garden("halt")
        # Activating B again repairs current from good's bytes. Without the
        # key too it keeps what current says of the approval.
        edited(9)
        assert "does not hash to its hash" in direct(image, "")
        manage()
        garden("activate", b)
        wait(lambda: "init: G root ready" in log(), "B from a repaired current")
        garden("halt")
        boot_edited("B repaired, with its key")
        condition(c)
        assert headers() == [current, good, trial]
        garden("halt")
        # A root that never asks for services is judged like any other.
        fresh_copy()
        boot_edited("B before staging a root without services")
        garden("src", "open", "main", "plain")
        garden("src", "put", "plain", "plain", stdin="""fn main ready wchan int = {
  bedrock sys.platform.BEDROCK
  try send ready 1
  loop { select { until (monotime () + 1000000000) => { } } }
}
""")
        garden("src", "commit", "plain", "A root without services")
        plain = garden("src", "hash", "main", "plain.main").split()[0]
        garden("stage", plain, condition(plain))
        garden("halt")
        edited(4, copy=False)
        boot_edited("a root without services")
        assert plain in log() and refusal in log() and "current copied to good" not in log(), log()
        power_cut()
        manage()
        assert headers()[1] == good
        garden("halt")
        print("an edited or unchosen selection gets no services and never replaces good", flush=True)

        # Activated on a boot without the key, C runs and is confirmed but
        # was never chosen. The previous build still has its approval.
        fresh_copy()
        manage()
        garden("activate", c)
        wait(lambda: "current copied to good" in log(), "C without the key")
        garden("halt")
        boot_edited("C with the key")
        assert "revision 3 Iris Studio" in log()
        garden("roots", ok=False)
        garden("halt")
        garden("boot", *opts, "buildport=0", "system=previous")
        wait(lambda: "current copied to good" in log(), "return to B")
        garden("halt")
        boot_edited("B with the key")
        condition(c)
        assert headers()[0] == current
        garden("halt")
        print("a build activated without the key gets no services, and its predecessor keeps them", flush=True)

        # The key is lost right after a choice. The person still gets that
        # desktop and their files, confirmed since nothing approved is at
        # risk, without services. Approving it again renews what good holds.
        fresh_copy()
        boot_edited("B before the loss")
        garden("choose", *choice())
        garden("halt")
        key = profile / "build-cache.key"
        kept = key.rename(profile / "kept.key")
        boot_edited("C under another key")
        wait(lambda: "current copied to good" in log(), "C confirmed")
        assert "revision 3 Iris Studio" in log() and "irises and poppies" in log()
        garden("roots", ok=False)
        garden("halt")
        manage(True)
        assert c in garden("stage", c)
        garden("activate", c)
        wait(lambda: "current copied to good" in log(), "C approved again")
        renewed = headers()
        assert renewed[0] == renewed[1] and unapproved(renewed[0]) == unapproved(trial)
        assert approval_of(renewed[0]) != approval_of(picked)
        condition(b)
        garden("halt")
        # Activating what already runs keeps its approval without the key.
        manage()
        garden("activate", c)
        wait(lambda: "init: G root ready" in log(), "C activated without the key")
        garden("halt")
        boot_edited("C with its key")
        condition(b)
        assert headers() == renewed
        garden("halt")
        kept.replace(key)
        print("a disk without its key can be approved again", flush=True)

        saved.replace(image)
        garden("boot", *opts, "buildport=0", "system=previous")
        wait(lambda: "current copied to good" in log(), "A confirmation")
        assert "previous build installed" in log() and no_compiler(log())
        assert "revision 1 Iris Studio" in log() and "reopened garden.txt 2 irises and poppies" in log()
        assert "71" in garden("src", "show", "scratch", "iris.idea")
        assert "Iris Studio" in garden("src", "show", "main", "studio.machines")
        assert garden("src", "hash", "main", "sys.garden.main").split()[0] == c
        garden("halt")
        manage()
        assert headers() == [original, original, trial]
        garden("halt")
        print("exact A confirmed offline with C pending, newer file, personal source and draft", flush=True)

        garden("boot", *opts, "buildport=0", "system=previous")
        wait(lambda: "current copied to good" in log(), "B reconfirmation")
        assert "revision 2 Iris Studio" in log() and no_compiler(log())
        garden("halt")
        manage()
        assert headers() == [current, good, trial]
        garden("halt")
        # Both returns ran without the key. Each kept the choice it returned to.
        garden("boot", *opts, *compiler_memory)
        wait(lambda: "init: G root ready" in log(), "B with its key")
        condition(c)
        print("confirmation rotated previous to B, with its services")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
