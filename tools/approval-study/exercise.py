#!/usr/bin/env python3
"""Boot real copies of one retained selection and record who gets the service grants.

Run by run.sh inside the disposable, patched tree. prepare makes the disks once,
cases boots one clone per question. Every profile, key and disk here is made for
this run. No key is read, printed or kept outside the profile it was made in.
"""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import signal
import struct
import socket
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
sys.path.insert(0, str(ROOT / "tests"))
from compiler_checks import app_jobs, no_compiler

OUT = Path(sys.argv[2]).resolve()
LEDGER = OUT / "ledger.json"  # what this harness remembers for the runner
OFFLINE, ONLINE = ["buildport=0"], []


def wait(probe, what, timeout=150):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        value = probe()
        if value:
            return value
        time.sleep(.05)
    raise RuntimeError("timed out waiting for " + what)


class Garden:
    """One disposable profile and its named instance."""

    def __init__(self, label, image=None, key=None):
        self.name = "ap" + uuid.uuid4().hex[:8]
        self.profile = OUT / label
        self.profile.mkdir()
        self.disk = self.profile / "disk.img"
        if image:
            subprocess.run(["cp", "-c", OUT / (image + ".img"), self.disk], check=True)
        else:
            with self.disk.open("xb") as f:
                f.truncate(512 << 20)
        if key:
            # The exact file, with its private mode.
            shutil.copy2(key, self.profile / "build-cache.key")
        self.link = BUILD / (self.name + ".store.img")
        self.link.symlink_to(self.disk)
        self.env = dict(os.environ, GARDEN_PROFILE=str(self.profile))

    def cli(self, op, *args, stdin=None, ok=True, study=None):
        env = dict(self.env, GARDEN_STUDY=study) if study else self.env
        r = subprocess.run([BUILD / "garden", op, "-n", self.name, *args], cwd=ROOT, env=env,
                           capture_output=True, text=True, input=stdin, timeout=900)
        out = r.stdout + r.stderr
        if ok is not None:
            assert (r.returncode == 0) == ok, (op, args, out[-1600:], self.log()[-3000:])
        return out

    def log(self):
        p = BUILD / (self.name + ".console")
        return p.read_text(errors="replace") if p.exists() else ""

    def boot(self, *words, study=None, ready="init: G root ready"):
        self.cli("boot", "offscreen=1", "network=0", "service=0", *words, study=study)
        wait(lambda: ready in self.log() or "init: FAILED" in self.log(), ready)
        return self.log()

    def manage(self, compiler=False):
        services = ["mem=4096", "fs=2"] if compiler else OFFLINE
        self.cli("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1", *services,
                 "_build/apps/gateway.g.bin", "_build/apps/source.bin",
                 *(["_build/apps/fs.g.bin"] if compiler else []))

    def halt(self):
        self.cli("halt")

    def snapshot(self, name):
        subprocess.run(["cp", "-c", self.disk, OUT / (name + ".img")], check=True)

    def cut(self):
        pid = int((BUILD / (self.name + ".pid")).read_text())
        os.kill(pid, signal.SIGKILL)  # this instance's own VM

        def gone():
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return True
        wait(gone, "power cut")

    def direct(self, line, study=None, share=False):
        cmd = [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
               "console=hvc0 driver_async_probe=virtio-pci " + line, "2048", "4", "disk=" + str(self.disk)]
        if share:
            cmd.append("share=" + str(OUT / "share"))
        env = dict(self.env, GARDEN_BUILD_PORT="0", **({"GARDEN_STUDY": study} if study else {}))
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, timeout=300,
                           stdin=subprocess.DEVNULL)
        return r.stdout + r.stderr

    def tamper(self, edit):
        out = self.direct("share=garden first=0 -- /garden/_build/apps/init.bin", edit, True)
        assert f"tamper: {edit} " in out, out[-3000:]
        slots = [dict(root=a, build=b, attempts=int(n), sealed=s == "sealed") for a, b, n, s in
                 re.findall(r"slot \d ([0-9a-f]{64}) ([0-9a-f]{64}) attempts (\d+) (sealed|unsealed)", out)]
        assert len(slots) == 3, out[-3000:]
        held = re.search(r"rows (\d+) bytes (\d+) approvals (\d+) bytes (\d+)", out)
        return slots, held and list(map(int, held.groups()))

    def close(self):
        self.cli("halt", ok=None)
        self.link.unlink(missing_ok=True)
        self.disk.unlink(missing_ok=True)
        for f in BUILD.glob(self.name + ".*"):  # keep the console with its case
            if f.suffix == ".console":
                shutil.copyfile(f, self.profile / "console")
            f.unlink()


def installation(g):
    return bytes.fromhex(re.search(r"installation ([0-9a-f]{32})", g.cli("roots"))[1])


def revision(g, n):
    session = f"edit{n}"
    g.cli("src", "open", "main", session)
    g.cli("src", "put", session, "sys.garden", stdin=f"fn revision -> int = {n}\n")
    g.cli("src", "commit", session, f"System {n}")
    return g.cli("src", "hash", "main", "sys.garden.main").split()[0]


def condition(g, root):
    return re.search(r"if=[0-9a-f]{64}", g.cli("roots", root))[0]


def choice(g):
    return re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", g.cli("roots")).groups()


def learn(ledger, g):
    for build, statement in re.findall(r"study: approve ([0-9a-f]{64}) statement ([0-9a-f]{64})", g.log()):
        ledger["statement"][build] = statement


def prepare_disks():
    began = time.monotonic()
    g = Garden("base")
    ledger = dict(statement={}, root={}, seconds={})

    def step(name):
        ledger["seconds"][name] = round(time.monotonic() - began, 1)
        print(f"{ledger['seconds'][name]:7.1f} s  {name}", flush=True)
        LEDGER.write_text(json.dumps(ledger))

    tree = g.profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    stock = tree / "sys/stock.g"
    (tree / "sys/garden.g").rename(stock)
    text = stock.read_text()
    without = text.replace("  try sendraw ready (encode (prog fs.main)) None\n", "")
    assert text != without
    stock.write_text(without)
    shutil.copyfile(ROOT / "tests/fixtures/live-stage.g", tree / "sys/garden.g")
    (tree / "studio.g").write_text('fn machines -> str = "Studio"\n')
    try:
        g.manage(True)
        panel = g.profile / "panel"
        panel.write_bytes(b"iris")
        blob = g.cli("blob", "put", panel).strip()
        with (tree / "sys/platform.g").open("a") as platform:
            platform.write(f'const PANEL str = blob "{blob}"\n')
        g.cli("src", "import", tree)
        a = g.cli("src", "hash", "main", "sys.garden.main").split()[0]
        step("imported")
        g.cli("stage", a)
        learn(ledger, g)
        step("A staged")
        g.cli("activate", a)
        wait(lambda: "current copied to good" in g.log(), "confirmed A", 300)
        learn(ledger, g)
        g.halt()
        g.snapshot("a")
        step("A confirmed")
        g.boot("mem=4096")
        b = revision(g, 2)
        g.cli("stage", b, condition(g, b))
        learn(ledger, g)
        g.halt()
        g.snapshot("staged")
        step("B staged")
        g.boot("mem=4096")
        g.cli("choose", *choice(g))
        g.halt()
        g.snapshot("chosen")
        g.boot(*OFFLINE)
        wait(lambda: "current copied to good" in g.log(), "confirmed B")
        assert no_compiler(g.log())
        g.halt()
        g.snapshot("confirmed")
        step("B confirmed offline")
        g.boot("mem=4096")
        c = revision(g, 3)
        g.cli("stage", c, condition(g, c))
        learn(ledger, g)
        g.halt()
        g.snapshot("pending")
        # A gateway the owner edits and approves, and this image does not permit.
        gateway = tree / "sys/gateway.g"
        gateway.write_text(gateway.read_text().replace('"gateway: halt: "', '"gateway: my halt: "'))
        g.boot("mem=4096")
        g.cli("src", "open", "main", "gateway")
        g.cli("src", "import", "gateway", tree)
        g.cli("src", "commit", "gateway", "My gateway")
        d = g.cli("src", "hash", "main", "sys.garden.main").split()[0]
        assert d not in (a, b, c)
        g.cli("stage", d, condition(g, d))
        g.cli("choose", *choice(g))
        learn(ledger, g)
        g.halt()
        g.snapshot("other")
        ledger["root"] = dict(a=a, b=b, c=c, d=d)
        shutil.copy2(g.profile / "build-cache.key", OUT / "base.key")
        step("C pending")
    finally:
        g.close()
    return ledger


def prepare():
    ledger = prepare_disks()
    # The foreign first cell that stands for anyone who can write the disk.
    app = OUT / "tamper"
    app.mkdir()
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                    ROOT / "tools/approval-study/tamper.c", app], cwd=ROOT, check=True)
    init = OUT / "share/_build/apps/init.bin"
    init.parent.mkdir(parents=True)
    shutil.copyfile(app / "app.bin", init)
    t = Garden("inventory", "pending")
    slots, held = t.tamper("show")
    ledger["build"] = {next(k for k, v in ledger["root"].items() if v == s["root"]): s["build"] for s in slots}
    t.close()
    t = Garden("inventory3", "other")
    ledger["build"]["d"] = t.tamper("show")[0][0]["build"]
    t.close()
    t = Garden("inventory2", "a")
    ledger["build"]["a"] = t.tamper("show")[0][0]["build"]
    t.close()
    ledger["held"] = held
    LEDGER.write_text(json.dumps(ledger))
    print("rows, bytes, approvals, bytes:", held, flush=True)


def management(g, expected):
    """What an operator's connection can do. The verdict line says what init
    decided. Slots answer only on a confirmed current, cells on any boot
    whose gateway was admitted."""
    def ask():
        if re.search(r"^current: root [0-9a-f]{64}", g.cli("roots", ok=None), re.M):
            return "slots"
    until = time.monotonic() + (15 if expected else 1.5)
    while time.monotonic() < until:
        if ask():
            return "slots"
        if expected and "refused: -1" in g.cli("roots", ok=None) and "cell 0: " in g.cli("cells", ok=None):
            time.sleep(1)  # confirmation follows readiness
            return ask() or "cells"
        time.sleep(.2)
    return "nothing"


def observe(g, *words, study=None):
    """What one boot decided, what it granted and what the person still has."""
    g.boot(*words, study=study)
    # An ordinary child's own first line. The changed copy starts with H.
    wait(lambda: "ome: on screen" in g.log(), "the desktop's first frame")
    log = g.log()
    last = log[log.rindex("study: booted "):]
    build, seal, choice, expect, t1, t2 = re.match(
        r"study: booted ([0-9a-f]{64}) seal (\S+) choice (\S+) expect (\S+) ns (\d+) (\d+)", last).groups()
    services = re.findall(r"study: (\S+) rows (\w+) (granted|withheld) ns (\d+)", last)
    granted = [s[0] for s in services if s[2] == "granted"]
    answers = management(g, "#gateway" in granted)
    return dict(build=build, seal=seal, choice=choice, expect=expect,
                rows="approved" if all(s[1] == "approved" for s in services) else "refused",
                granted=granted, answers=answers, confirmed="current copied to good" in log,
                child="changed" if "Home: on screen" in log else "same",
                note=(re.findall(r"garden.txt \d+ ([a-z ]+)\n", log.replace("\r", "")) or ["-"])[-1],
                attempt=(re.findall(r"in slot (\w+), attempt (\d)", log) or [("-", "0")])[-1],
                jobs=app_jobs(log), ns=[int(t1), int(t2), sum(int(s[3]) for s in services)])


def cases(only):
    ledger = json.loads(LEDGER.read_text())
    root, build = ledger["root"], ledger["build"]
    say = {k: ledger["statement"][v] for k, v in build.items()}
    key = OUT / "base.key"

    def told(*names):
        return "expect:" + ",".join(say[n] for n in names)

    def simple(image, edit, study, *words, held=key, name=None):
        def run(label):
            g = Garden(label, image, held)
            try:
                if edit:
                    g.tamper(edit)
                return observe(g, *words, study=study)
            finally:
                g.close()
        return run

    def rollback(edit):
        """The return, then an ordinary restart. A typed system=previous gets no key."""
        def run(label):
            g = Garden(label, "confirmed", key)
            try:
                if edit:
                    g.tamper(edit)
                if edit == "child":  # a boot without the key cannot check, and confirms it
                    seen = observe(g, *OFFLINE, study="choice")
                    assert seen["confirmed"] and seen["child"] == "changed", seen
                    g.halt()
                first = observe(g, "system=previous", study="choice")
                g.halt()
                return dict(before=first, after=observe(g, study="choice"))
            finally:
                g.close()
        return run

    def fallback(label, edit=None):
        g = Garden(label, "chosen", key)
        try:
            if edit:
                g.tamper(edit)
            out = g.direct("")  # no GPU: both attempts of B end before readiness
            assert "attempt 2" in out and "booting good" in out, out[-3000:]
            return observe(g, study="choice")
        finally:
            g.close()

    def altered(label):
        """A changed selection with the key present runs out of attempts."""
        g = Garden(label, "confirmed", key)
        try:
            g.tamper("child")
            for attempt in "12":
                seen = observe(g, study="choice")
                assert seen["child"] == "changed" and not seen["confirmed"] and not seen["granted"], seen
                assert seen["attempt"] == ("current", attempt), seen
                g.halt()
            return observe(g, study="choice")
        finally:
            g.close()

    def unconfirmed(label, edit=None):
        for again in range(5):  # a clone that was ready before the cut proves nothing
            g = Garden(f"{label}-{again}", "chosen", key)
            try:
                if edit:
                    g.tamper(edit)
                g.cli("boot", "offscreen=1", "network=0", "service=0", study="choice")
                g.cut()
                if "init: G root ready" in g.log():
                    continue
                seen = observe(g, study="choice")
                assert seen["attempt"][1] == "2", seen
                return seen
            finally:
                g.close()
        raise RuntimeError("never interrupted before readiness")

    def unprepared(label):
        """The owner chooses a staged selection whose prepared tag is gone."""
        g = Garden(label, "pending", key)
        try:
            g.tamper("unprepare")
            assert observe(g, study="choice")["build"] == build["b"]
            said = g.cli("choose", *choice(g), ok=False)
            assert "changed" in said, said
            g.halt()
            return observe(g, study="choice")
        finally:
            g.close()

    def cut_choice(delay):
        def run(label):
            g = Garden(label, "pending", key)
            try:
                g.boot(study="choice")
                chosen, approval = choice(g)
                record = struct.pack("<II", 37, 64) + bytes.fromhex(chosen + approval[3:])
                with socket.socket(socket.AF_UNIX) as s:
                    s.connect(str(BUILD / (g.name + ".sock")))
                    s.sendall(record)
                    time.sleep(delay / 1000)
                    g.cut()
                return observe(g, study="choice")
            finally:
                g.close()
        return run

    def cut_stage(delay):
        """Remove every approval, then stage A again and lose power on either side of the commit."""
        def run(label):
            g = Garden(label, "pending", key)
            try:
                g.tamper("unseal")
                g.boot("mem=4096", study="rows")
                args = [BUILD / "garden", "stage", "-n", g.name, root["a"], condition(g, root["a"])]
                p = subprocess.Popen(args, cwd=ROOT, env=g.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                time.sleep(delay / 1000)
                said = "study: approve" in g.log()
                g.cut()
                p.wait(timeout=60)
                slots, held = g.tamper("show")
                trial = slots[2]
                staged = trial["root"] == root["a"]
                assert not staged or trial["sealed"], (trial, held)
                return dict(staged=staged, sealed=trial["sealed"], approvals=held[2], said=said)
            finally:
                g.close()
        return run

    def restore_keyless(label):
        """A disk without its key: the person's files, then a way back to management."""
        g = Garden(label, "confirmed", None)
        try:
            first = observe(g, study="choice")
            g.halt()
            began = time.monotonic()
            g.manage(True)
            g.cli("stage", root["b"])
            g.cli("activate", root["b"])
            wait(lambda: "init: G root ready" in g.log(), "restored B", 400)
            seconds = round(time.monotonic() - began, 1)
            g.halt()
            return dict(before=first, after=observe(g, study="choice"), recovery_seconds=seconds)
        finally:
            g.close()

    def worker(label):
        """No installation, no selection and no key: pushed bytes, started by hash."""
        g = Garden(label)
        try:
            g.cli("boot", "offscreen=1", "network=0", "service=0", "gateway=0", *OFFLINE, "_build/apps/gateway.g.bin")
            app = BUILD / "tests/hello.bin"
            pushed = sha256(app.read_bytes()).hexdigest()
            assert pushed in g.cli("push", app)
            g.cli("start", pushed, "work")
            wait(lambda: "hello" in g.log().lower(), "worker output")
            g.halt()
            slots, held = g.tamper("show")
            assert not any(s["sealed"] for s in slots) and held[0] == held[2] == 0, held
            return dict(pushed=True, rows=held[0], approvals=held[2])
        finally:
            g.close()

    ways = ("rows", "seal", "choice", told("b", "a"))
    table = {}
    for study in ways:
        short = study.split(":")[0]
        table["control, " + short] = simple("confirmed", None, study)
        table["compiled rows gone, " + short] = simple("confirmed", "rows", study)
        table["changed child, " + short] = simple("confirmed", "child", study)
        table["added edge, " + short] = simple("confirmed", "edge", study)
        table["changed gateway, " + short] = simple("confirmed", "gateway", study)
        table["older disk, same key, " + short] = simple("a", None, study)
        table["disk copied without key, " + short] = simple("confirmed", None, study, held=None)
        table["staged but not chosen, " + short] = simple("pending", "swap", study)
    table.update({
        "chosen edit": simple("chosen", None, "choice"),
        "approved trial": simple("pending", None, "choice", "system=" + root["c"]),
        "authorized rollback": rollback(None),
        "rollback without rows": rollback("rows"),
        "return after a changed child": rollback("child"),
        "edited gateway, rows": simple("other", None, "rows"),
        "edited gateway, choice": simple("other", None, "choice"),
        "prepared tag used as chosen": simple("pending", "promote", "choice"),
        "changed child, key present": altered,
        "choice without a prepared tag": unprepared,
        "fallback without rows": lambda label: fallback(label, "rows"),
        "interrupted confirmation without rows": lambda label: unconfirmed(label, "rows"),
        "fallback to good": fallback,
        "interrupted confirmation": unconfirmed,
        "missing approval": simple("confirmed", "unseal", "choice"),
        "digest beside the slot": simple("confirmed", "forge", "choice"),
        "approval moved": simple("confirmed", "transplant", "choice"),
        "no key grant": simple("confirmed", None, "choice", *OFFLINE),
        "runner told late": simple("chosen", None, told("a")),
        "runner told early": simple("staged", None, told("b", "a")),
        "older disk, runner past it": simple("a", None, told("c", "b")),
        "disk without key": restore_keyless,
        "keyless worker": worker,
    })
    for delay in (0, 4, 15, 30, 60, 120):
        table[f"power cut {delay} ms after choose"] = cut_choice(delay)
    for delay in (100, 200, 260, 290, 310, 330, 350, 370, 390, 420, 600, 1000):
        table[f"power cut {delay} ms into a stage"] = cut_stage(delay)
    # The seal and rows columns, then what the grants followed.
    all3, clip = ["#gateway", "#clipboard", "vault"], ["#clipboard"]
    seals = {"control": "approved", "compiled rows gone": "approved", "changed child": "missing",
             "added edge": "missing", "changed gateway": "missing", "older disk, same key": "approved",
             "disk copied without key": "refused", "staged but not chosen": "approved"}
    grants = {"rows": {"compiled rows gone": [], "changed gateway": clip, "disk copied without key": []},
              "seal": {k: [] for k, v in seals.items() if v != "approved"},
              "choice": {k: [] for k, v in seals.items() if v != "approved" or k == "staged but not chosen"},
              "expect": {k: [] for k in ("changed child", "added edge", "changed gateway", "staged but not chosen")}}
    want = {f"{k}, {m}": dict(seal=v, granted=grants[m].get(k, all3)) for m in grants for k, v in seals.items()}
    for name, who in want.items():  # what the person sees, and what was made good
        who["child"] = "changed" if name.startswith("changed child") else "same"
        held = name.startswith(("control", "compiled", "older", "disk"))
        who["confirmed"] = not held and not (name.endswith("choice") and who["granted"] == [])
    offline = dict(granted=[], confirmed=True, choice="no-key", answers="nothing")
    want.update({
        "chosen edit": dict(build="B", granted=all3, confirmed=True),
        "approved trial": dict(build="C", choice="missing", granted=all3, confirmed=False, answers="cells"),
        "authorized rollback": dict(build="A", granted=all3, before=offline),
        "rollback without rows": dict(build="A", granted=all3, rows="refused", before=offline),
        "return after a changed child": dict(build="B", granted=all3, before=offline),
        "edited gateway, rows": dict(build="D", granted=clip),
        "edited gateway, choice": dict(build="D", choice="approved", granted=clip),
        "prepared tag used as chosen": dict(build="C", seal="approved", choice="refused", granted=[], confirmed=False),
        "choice without a prepared tag": dict(build="B", choice="approved", granted=all3),
        "changed child, key present": dict(build="B", granted=all3, child="same"),
        "fallback to good": dict(build="A", granted=all3, confirmed=False),
        "fallback without rows": dict(build="A", granted=all3, rows="refused", confirmed=False),
        "interrupted confirmation": dict(build="B", granted=all3, confirmed=True),
        "interrupted confirmation without rows": dict(build="B", granted=all3, rows="refused", confirmed=True),
        "missing approval": dict(seal="missing", choice="missing", granted=[]),
        "digest beside the slot": dict(seal="refused", choice="refused", granted=[], child="changed", confirmed=False),
        "approval moved": dict(seal="refused", choice="refused", granted=[], child="changed", confirmed=False),
        "no key grant": dict(seal="no-key", granted=[]),
        "runner told late": dict(build="B", granted=[], confirmed=True),
        "runner told early": dict(build="A", granted=all3),
        "older disk, runner past it": dict(build="A", granted=[]),
        "disk without key": dict(granted=all3, before=dict(seal="refused", granted=[]))})
    want.update({k: dict(choice="approved", granted=all3) for k in table if k.endswith("after choose")})
    if only:
        table = {k: v for k, v in table.items() if any(o in k for o in only)}
    results = OUT / "results.jsonl"
    # A stage cut and the worker check themselves.
    assert set(want) >= {k for k in table if not k.endswith("into a stage") and k != "keyless worker"}
    names = {v: k.upper() for k, v in build.items()}

    def one(item):
        i, (name, run) = item
        try:
            r = run(f"c{i}-{uuid.uuid4().hex[:4]}")
            for part in (r, r.get("before", {}), r.get("after", {})):
                if "build" in part:
                    part["build"] = names.get(part["build"], "changed")
                    assert part["note"].startswith("irises"), part  # never lost
                    assert part["jobs"] == 0, part  # nothing was compiled to start it
                    assert (part["answers"] == "nothing") == ("#gateway" not in part["granted"]), part
            last = r.get("after", r)
            expected = dict(want.get(name, {}))
            first = expected.pop("before", {})
            wrong = {k: last[k] for k, v in expected.items() if last[k] != v}
            wrong.update({"first " + k: r["before"][k] for k, v in first.items() if r["before"][k] != v})
            if name.endswith("after choose") and last["build"] not in "BC":
                wrong["build"] = last["build"]
            assert not wrong, (wrong, r)
        except Exception as e:  # keep the other questions running
            r = dict(error=repr(e)[-3000:])
        with results.open("a") as f:
            f.write(json.dumps(dict(case=name, **r)) + "\n")
        print(name, json.dumps(r), flush=True)
        return "error" not in r

    with ThreadPoolExecutor(3) as pool:  # three small guests, on a shared Mac
        good = list(pool.map(one, enumerate(table.items())))
    print(sum(good), "of", len(good), "cases ran")
    return all(good)


def control(patched):
    """The same edits against an unmodified Garden. Only the foreign first cell
    comes from the patched tree, on the stopped disk."""
    global ROOT, BUILD
    mine = BUILD
    prepare_disks()
    failed = False
    for edit in (None, "child", "edge", "gateway"):
        g = Garden("k" + (edit or "none"), "confirmed", OUT / "base.key")
        try:
            if edit:
                BUILD = patched / "_build"
                g.tamper(edit)
                BUILD = mine
            g.boot()
            wait(lambda: "ome: on screen" in g.log(), "the desktop's first frame")
            assert "study:" not in g.log()
            answers = management(g, edit != "gateway")
            child = "changed" if "Home: on screen" in g.log() else "same"
            print("unmodified init,", edit or "no edit", "| child", child, "| gateway answers", answers,
                  "| confirmed", "current copied to good" in g.log(), flush=True)
            failed |= (answers == "nothing") != (edit == "gateway") or (child == "changed") != (edit == "child")
        finally:
            BUILD = mine
            g.close()
    return not failed


if __name__ == "__main__":
    if sys.argv[1] == "control":
        OUT.mkdir()
        shutil.copytree(Path(sys.argv[3]).resolve() / "share", OUT / "share")
        sys.exit(0 if control(Path(sys.argv[4]).resolve()) else 1)
    if sys.argv[1] == "prepare":
        OUT.mkdir()
        prepare()
    else:
        sys.exit(0 if cases(sys.argv[3:]) else 1)
