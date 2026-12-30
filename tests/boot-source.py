#!/usr/bin/env python3
"""Local G4 acceptance on a disposable Mac profile and disk, after gmake."""
from hashlib import sha256
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import uuid
from concurrent.futures import ThreadPoolExecutor

from compiler_checks import no_compiler
from desktop.recovery import HOME, program_output, show_home, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HEX = r"[0-9a-f]{64}"


def hash_only_activation(name, env):
    """A gateway can list a source slot but accept only the old ACTIVATE."""
    digest = bytes(range(32))
    trial = struct.pack("<II8sII24x32s1208x", 2, 0, b"GRDNSLOT", 3, 1, digest)
    path = BUILD / (name + ".sock")
    try:
        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as jobs:
            listener.bind(str(path))
            listener.listen(1)
            listener.settimeout(10)
            for confirmed in (True, False):
                cmd = [BUILD / "garden", "activate", "-n", name, digest.hex()]
                run = jobs.submit(subprocess.run, cmd, cwd=ROOT, env=env, capture_output=True,
                                  text=True, timeout=15, check=True)
                with listener.accept()[0] as client, client.makefile("rb") as stream:
                    client.settimeout(5)
                    assert stream.read(8) == struct.pack("<II", 1, 8)  # PING
                    client.sendall(struct.pack("<II", 101, 8) + stream.read(8))
                    assert stream.read(8) == struct.pack("<II", 19, 0)  # ROOTS
                    for slot in (0, 1):
                        client.sendall(struct.pack("<III1284x", 112, 1288, slot))
                    client.sendall(struct.pack("<II", 112, len(trial)) + trial)
                    client.sendall(struct.pack("<IIIIq", 107, 16, 19, 0, 3))
                    assert stream.read(44) == struct.pack("<II32sI", 17, 36, digest, 1)
                    client.sendall(struct.pack("<6I", 108, 16, 17, 36, 2, 0))  # AGENT_E_SIZE
                    assert stream.read(40) == struct.pack("<II32s", 17, 32, digest)
                    if confirmed:
                        client.sendall(struct.pack("<IIIIq", 107, 16, 17, 0, 0))
                        expected = f"committed {digest.hex()} to current for restart"
                    else:
                        client.sendall(struct.pack("<6I", 108, 16, 17, 0, 6, 0))  # AGENT_E_CLOSED
                        expected = f"sent activation for {digest.hex()}; commit unconfirmed"
                    assert stream.read(1) == b""  # No receipt on a hash-only turn.
                output = run.result().stdout
                assert expected in output, output
    finally:
        path.unlink(missing_ok=True)


def exercise(tmp, name, packaged):
    disk = BUILD / (name + ".store.img")
    image = tmp / "disk"
    with image.open("xb") as f:
        f.truncate(512 << 20)
    disk.symlink_to(image)
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))
    console = BUILD / (name + ".console")

    def garden(op, *args, ok=True):
        cmd = ["_build/garden", op, "-n", name, *map(str, args)]
        print(shlex.join(cmd), flush=True)
        r = subprocess.run(cmd, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=240)
        assert (r.returncode == 0) == ok, r.stdout
        return r.stdout

    def manage():
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    builds = {}

    def stage():
        garden("src", "import", tree)
        digest, code = re.findall(HEX, garden("src", "hash", "main", "system.main"))
        trial = garden("stage", digest)
        assert f"trial: root {digest}, attempts 0" in trial and code in trial, trial
        compiled = re.search(r"G root code and binary: (" + HEX + ") (" + HEX + ")", trial)
        assert compiled and compiled[1] == code and len({digest, code, compiled[2]}) == 3, trial
        builds[digest] = (code, compiled[2])
        print(trial, end="", flush=True)
        return digest

    def wait_off():
        pidfile = BUILD / (name + ".pid")
        until = time.monotonic() + 30
        while pidfile.exists():
            try:
                os.kill(int(pidfile.read_text()), 0)
            except (FileNotFoundError, ProcessLookupError):
                break
            if time.monotonic() >= until:
                raise RuntimeError(console.read_text()[-3000:])
            time.sleep(.05)
        return console.read_text(errors="replace")

    def select(digest, slot, edition=None, trial=True, ready=True):
        op = "try" if trial else "boot"
        log = garden(op, "console=1", "buildport=0", digest if trial else "system=" + digest,
                     ok=slot is not None and ready)
        if slot:
            assert f"the root {digest} in slot {slot}, chosen by system=" in log, log
            code, binary = builds[digest]
            assert f"G root code {code}, binary {binary}" in log, log
        else:
            assert f"system={digest}: no slot holds that root" in log, log
        if edition:
            assert f"G4 child: {edition} edition" in log and "init: G root ready" in log, log
            assert "current copied to good" not in log, log
        return log

    def report(log):
        print("\n".join(line for line in log.splitlines() if any(marker in line for marker in (
            "G4 ", "G root", "home: on screen", "compositor: frame 1 ", "bedrock: boot: the root", "no slot holds", "fault: BRK"))), flush=True)

    try:
        hash_only_activation(name + "-legacy", env)
        tree = tmp / "src"
        shutil.copytree(ROOT / "tests/fixtures/g4", tree)
        shutil.copyfile(ROOT / "src/sys/platform.g", tree / "platform.g")
        manage()
        gateway = packaged / "apps/gateway.g.bin"
        if not gateway.exists():
            gateway = packaged / "apps/gateway.bin"
        parts = (f"bedrock={packaged}/bedrock", f"init={packaged}/apps/init.bin",
                 f"gateway={gateway}")
        legacy = garden("stage", *parts)
        old = re.search(r"trial: root (" + HEX + ")", legacy)[1]
        garden("halt")
        refused = garden("boot", "console=1", "buildport=0", "system=" + old, ok=False)
        assert "a role without its port" in refused and "could not start G root" in refused, refused
        garden("boot", "offscreen=1", "service=0", "buildport=0", "system=" + old)
        # Let that system's own init write the v2 slot which this image boots next.
        assert f"trial: root {old}" in garden("stage", *parts)
        garden("halt")
        manage()
        garden("try", "offscreen=1", "buildport=0", old)
        other = name + "-try"
        subprocess.run([BUILD / "garden", "halt", "-n", other], cwd=ROOT, env=env, check=True)
        # A stored Bedrock carries the runtime its init and gateway
        # were linked against. Promote that complete root offline.
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0", "system=" + old)
        garden("activate", old)
        assert f"good: root {old}, attempts 0" in garden("roots")
        garden("halt")
        manage()
        # Both siblings start the same self-referencing worker and each other.
        child = tree / "child.g"
        shutil.copyfile(ROOT / "tests/fixtures/g4-selection.g", child)
        cyclic = stage()
        garden("collect")
        report(select(cyclic, "trial", "cyclic"))
        shutil.copyfile(ROOT / "tests/fixtures/g4/child.g", child)
        first = stage()
        report(select(first, "trial", "first"))
        # Activate offline with this build's management cells. An archived
        # pre-G4 init recognizes v2 slots only and cannot select a G root.
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "gateway=0", "_build/apps/gateway.g.bin")
        assert f"trial: root {first}" in garden("roots")
        activation = garden("activate", first)
        print(activation, end="", flush=True)
        assert f"committed {first} to current for restart" in activation, activation
        log = wait_off()
        report(log)
        assert f"the root {first} in slot current" in log, log
        assert "current copied to good" in log and log.count("G4 child: first edition") == 1, log

        manage()
        assert f"good: root {first}, attempts 0" in garden("roots")
        assert f"committed {first} to current for restart" in garden("activate", first)
        assert "G4 child: first edition" in wait_off()

        manage()
        child.write_text(child.read_text().replace("first edition", "second edition"))
        second = stage()
        assert second != first
        assert builds[second][0] != builds[first][0]
        garden("collect")
        garden("halt")
        report(select(second, "trial", "second", trial=False))
        report(select(first, "good", "first", trial=False))
        report(select("ff" * 32, None))
        manage()
        # Return with no desktop, gateway or compiler. The CLI must
        # distinguish the owner's boot from the subsequent attempt.
        assert f"committed {second} to current" in garden("activate", second)
        assert "current copied to good" in wait_off()
        returned = garden("boot", "console=1", "network=0", "buildport=0", "system=previous")
        report(returned)
        assert f"{first} in slot current, attempt 1" in returned, returned
        assert "G4 child: first edition" in returned and "current copied to good" in returned
        assert no_compiler(returned)
        # A packaged owner can leave the old first -> second entry.
        # Reconfirming exactly first must forget that stale choice.
        manage()
        assert old in garden("stage", *parts)
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "gateway=0", "_build/apps/gateway.g.bin")
        garden("activate", old)
        assert f"good: root {old}" in garden("roots")
        garden("halt")
        manage()
        # Name now points at the second source. Stage the first closure again by S.
        assert first in garden("stage", first)
        assert f"committed {first} to current" in garden("activate", first)
        assert "current copied to good" in wait_off()
        refused = garden("boot", "console=1", "network=0", "buildport=0", "system=previous", ok=False)
        assert "no previous build for good" in refused and "G4 child:" not in refused, refused
        manage()
        # All three slots now carry S. A trial must exercise the staged build.
        report(select(first, "trial", "first"))
        # Neither executable identity is a source selector.
        for executable in builds[first]:
            assert "source stage failed" in garden("stage", executable, ok=False)
        # Only the child changed between these two builds. Now fault the root
        # itself before it signals readiness, after acquiring its startup end.
        root = tree / "system.g"
        root.write_text(root.read_text().replace("  try send ready 1",
                        '  if cpuTicks () > 0 then panic "G4 root fault before good"\n  try send ready 1'))
        failed = stage()
        explicit = select(failed, "trial", ready=False)
        report(explicit)
        assert "fault: BRK" in explicit and "booting good" not in explicit, explicit
        call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": {"name": "garden_activate", "arguments": {"instance": name, "root": failed}}}
        mcp = subprocess.run([BUILD / "garden", "mcp"], cwd=ROOT, env=env, text=True,
                             input=json.dumps(call) + "\n", capture_output=True, check=True, timeout=30)
        accepted = next(r["result"] for line in mcp.stdout.splitlines()
                        if (r := json.loads(line)).get("id") == 1)
        assert accepted.get("structuredContent") == {"committed": True, "root": failed}, accepted
        fallback = wait_off()
        report(fallback)
        expected = [f"the root {failed} in slot current, attempt 1", "fault: BRK",
                    f"the root {failed} in slot current, attempt 2", "fault: BRK",
                    "booted 2 times and not declared good: booting good",
                    f"the root {first} in slot good", "G4 child: first edition"]
        for marker in expected:
            assert marker in fallback, marker + "\n" + fallback
            fallback = fallback.split(marker, 1)[1]
        manage()
        slots = garden("roots")
        print(slots, end="")
        assert f"current: root {failed}, attempts 2" in slots
        assert f"good: root {first}, attempts 0" in slots
        assert f"trial: root {failed}, attempts 0" in slots
        assert "source stage failed" in garden("stage", "ff" * 32, ok=False)
        child_text = child.read_text()
        child.write_text('const PRIVATE str = blob "BGgw4WRqbECb2hXL66k8wkk7bUb4DbRgQko9mEDAQRKF"\n\n'
                         + child_text.replace('  write "G4', '  write PRIVATE\n  write "G4'))
        garden("src", "import", tree)
        needs_blob = re.findall(HEX, garden("src", "hash", "main", "system.main"))[0]
        assert "public boot catalog" in garden("stage", needs_blob, ok=False)
        assert garden("roots") == slots
        child.write_text(child_text)
        (tree / "platform.g").write_text('const BEDROCK str = "' + "ee" * 32 + '"\n')
        garden("src", "import", tree)
        wrong_bedrock, wrong_code = re.findall(HEX, garden("src", "hash", "main", "system.main"))
        for label in ("cold", "warm"):
            assert "different Bedrock" in garden("run", "system.main", ok=False)
            assert "different Bedrock" in garden("start", wrong_code, label, ok=False)
        assert "pin app/system.main@main:" not in garden("binaries")
        garden("src", "build", "system.main")  # Export for another Bedrock is still valid.
        assert "Bedrock" in garden("stage", wrong_bedrock, ok=False)
        assert garden("roots") == slots
        shutil.copyfile(ROOT / "src/sys/platform.g", tree / "platform.g")
        root_text = (ROOT / "tests/fixtures/g4/system.g").read_text()
        root.write_text("persist witness int in shared\n" + root_text.replace(
            "  try send ready 1", "  try send ready witness"))
        garden("src", "import", tree)
        bound = re.findall(HEX, garden("src", "hash", "main", "system.main"))[0]
        assert "external namespace bindings" in garden("stage", bound, ok=False)
        assert garden("roots") == slots

        # This parent owns the table and supplies the child's external binding.
        # The ordinary app named system keeps its own value across the boot.
        root.write_text("persist witness int\n" + root_text.replace(
            "  let report", "  assert witness == 0\n  witness = 7\n  commit witness\n  let report"
        ).replace("child.main report", 'child.main "reader" report in shared') + """
fn app = {
  bedrock platform.BEDROCK
  if witness == 0 then {
    witness = 41
    commit witness
    write "G4 app initialized\\n"
  } else {
    assert witness == 41
    write "G4 app retained 41\\n"
  }
}
""")
        child.write_text("persist witness int in shared\n" + child_text.replace("send report 7", "send report witness"))
        isolated = stage()
        app = re.findall(HEX, garden("src", "hash", "main", "system.app"))[1]
        start = console.stat().st_size
        assert "exited with 0" in garden("start", "-w", "100", app, "system")
        assert "G4 app initialized" in program_output(console, start, "system")
        garden("halt")
        report(select(isolated, "trial", "second", trial=False))
        manage()
        start = console.stat().st_size
        assert "exited with 0" in garden("start", "-w", "100", app, "system")
        assert "G4 app retained 41" in program_output(console, start, "system")

        # Each definition fits one graph object. The child needs a second
        # block, then a third. Keep the working trial on the second stage.
        root.write_text(root_text)

        def large_child(blocks):
            calls = []
            for i in range(34 * blocks):
                # A tab emits as one decimal digit in C. Keep the generated
                # functions below the G emitter’s separate 13 MiB code limit.
                data = f"{i:02}" + "\t" * ((2 << 20) // 34)
                (tree / f"part{i}.g").write_text(f'fn emit = write "{data}"\n')
                calls.append(f"    part{i}.emit ()\n")
            body = "  if cpuTicks () == 0 then {\n" + "".join(calls) + "  }\n"
            child.write_text(child_text.replace("  try send report", body + "  try send report"))

        large_child(1)
        big = stage()
        garden("halt")
        log = select(big, "trial", "second", trial=False)
        report(log)
        assert any(2 << 20 < int(n) <= 4 << 20 for n in re.findall(r", (\d+) bytes at ", log)), log
        manage()
        slots = garden("roots")
        large_child(2)
        garden("src", "import", tree)
        large = re.findall(HEX, garden("src", "hash", "main", "system.main"))[0]
        refused = garden("stage", large, ok=False)
        assert "4 MiB" in refused, refused
        assert garden("roots") == slots

        # An old packaged current cannot promote a replacement it hasn't booted.
        packaged_slot = garden("stage", "bedrock=_build/bedrock", "init=_build/apps/init.bin",
                               "gateway=_build/apps/gateway.g.bin", "source=_build/apps/source.bin")
        packaged_hash = re.search(r"trial: root (" + HEX + ")", packaged_slot)[1]
        garden("activate", packaged_hash)
        assert first in garden("stage", first)
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(35)
            client.connect(str(BUILD / (name + ".sock")))
            client.sendall(struct.pack("<II32sI", 17, 36, bytes.fromhex(first), 1))
            with client.makefile("rb") as stream:
                kind, length = struct.unpack("<II", stream.read(8))
                assert kind == 107 and length == 16
                assert struct.unpack("<IIq", stream.read(16)) == (17, 0, 0)
            with socket.socket(socket.AF_UNIX) as other_client:
                other_client.settimeout(5)
                other_client.connect(str(BUILD / (name + ".sock")))
                other_client.sendall(struct.pack("<II", 17, 0))
                with other_client.makefile("rb") as stream:
                    assert struct.unpack("<IIIIq", stream.read(24)) == (107, 16, 17, 0, -1)
            # Disconnect after reading the durable commit, before sending the receipt.
        garden("activate", "ff" * 32, ok=False)
        assert "-7" in garden("good", ok=False)
        pending = garden("roots")
        assert f"current: root {first}, attempts 0" in pending, pending
        assert f"good: root {packaged_hash}, attempts 0 (booted from it)" in pending, pending
        assert "(running)" not in pending, pending
        garden("roots", first, ok=False)
        # Keep the socket open with all 16 inbox slots occupied. Its receipt
        # completes the active turn while those ordinary requests still wait.
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(35)
            client.connect(str(BUILD / (name + ".sock")))
            client.sendall(struct.pack("<II32sI", 17, 36, bytes.fromhex(first), 1))
            with client.makefile("rb") as stream:
                assert struct.unpack("<IIIIq", stream.read(24)) == (107, 16, 17, 0, 0)
            client.sendall(struct.pack("<II", 19, 0) * 16 + struct.pack("<II", 17, 0))
            restarted = wait_off()
        assert f"the root {first} in slot current" in restarted, restarted
        assert "G4 child: first edition" in restarted and "current copied to good" in restarted, restarted
        report(restarted)

        # A root that takes no grants leaves the operator port with init.
        root.write_text("""fn main ready wchan int = {
  bedrock platform.BEDROCK
  try send ready 1
  select { until (monotime () + 10000000000) => exit 1 }
}
""")
        manage()
        minimal = stage()
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0", "system=" + minimal)
        garden("ping")
        garden("halt")
        log = wait_off()
        assert "G root ready" in log and "source: the source graph" not in log, log

        # The timer belongs to this test alone. A normal desktop runs until
        # its window closes. Only the display owner's first present can
        # release the root's readiness send.
        for part in tree.glob("part*.g"):
            part.unlink()
        shutil.copytree(ROOT / "src", tree, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns("tests", "c", ".base"))
        root.write_text("""fn main ready wchan int = {
  bedrock sys.platform.BEDROCK
  let _ = spawn coro finish ()
  sys.garden.main ready
}

fn finish = {
  select { until (monotime () + 6000000000) => exit 0 }
}
""")
        child.write_text(child_text)
        source = (ROOT / "src/c/source.binary.g").read_text().strip()
        assert source == sha256((BUILD / "apps/source.bin").read_bytes()).hexdigest()
        platform = tree / "sys/platform.g"
        # Force an installed range access on the mounted desktop. An empty
        # descriptor alone also returns zero bytes, but never reaches fs.
        home = tree / "sys/home/drawings.g"
        home.write_text(home.read_text().replace("  let boot, control, ready, display, model = receive start",
            '  print "G4 font bytes " std.text.noto.FONT.len "\\n"\n'
            '  let boot, control, ready, display, model = receive start'))
        shared = tree / "sys/fs/shared.g"
        shared.write_text(shared.read_text().replace("    if mounted == fs.Ok && state != fs.Ok then {",
            '    print "G4 installed page " size "\\n"\n'
            '    if mounted == fs.Ok && state != fs.Ok then {'))
        # Ask for the tree at Home's selected ref alongside the namespace.
        # Record the full hashes behind Home's abbreviated inspector values.
        real = tree / "sys/home/real.g"
        real.write_text(real.read_text().replace("fn listed full str, result int = {",
            'fn listed full str, result int = {\n'
            '  if data.same full "child" then assert ask AskHash 0 ""').replace(
            "fn readhash full str, t str = {",
            'fn readhash full str, t str = {\n'
            '  if full.len == 0 then print "G4 tree: " t').replace(
            "  let code = look.unhex t[65..129]",
            '  if data.same full "child.main" then print "G4 Home: " data.entries[i].source " " t[0..129] "\\n"\n'
            '  let code = look.unhex t[65..129]'))
        manage()
        garden("src", "import", tree)
        revision = garden("src", "hash", "main")
        definition = garden("src", "hash", "main", "child.main").split()
        desktop = garden("src", "hash", "main", "system.main").split()[0]
        garden("halt")
        cold = garden("boot", "network=0", "offscreen=1", desktop)
        assert f"system={desktop}: no slot holds" in cold and "init: G root ready" in cold, cold
        assert "home: on screen" in cold and "compositor: frame 1 composited" in cold, cold
        report(cold)

        manage()
        garden("collect")
        listing = garden("binaries")
        images = re.findall(r"binary (" + HEX + r"): (\d+) bytes", listing)
        # The cache also holds the reachable font catalog.
        # Match Home to the size of the actual cell from the cold boot.
        home_size = int(re.search(r"#display, (\d+) bytes", cold)[1])
        homes = [h for h, size in images if int(size) == home_size]
        assert len(homes) == 1 and home_size <= 4 << 20, listing
        assert source in listing, listing
        print("Home after collection", homes[0], home_size, flush=True)
        garden("halt")
        headless = garden("boot", "network=0", "buildport=0", desktop, ok=False)
        assert "needs a GPU port" in headless and "G root ready" not in headless, headless
        warm = garden("boot", "network=0", "offscreen=1", "buildport=0", desktop)
        assert "home: on screen" in warm and "init: G root ready" in warm, warm
        assert no_compiler(warm) and "no slot holds" not in warm, warm

        def activate_offline(digest, halt=False):
            garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
                   "gateway=0", "_build/apps/gateway.g.bin")
            assert f"committed {digest} to current" in garden("activate", digest)
            if halt:
                # The management gateway is gone. Halt the running desktop
                # through the same socket before the fixture timer fires.
                until = time.monotonic() + 5
                while "init: G root ready, current copied to good" not in console.read_text(errors="replace"):
                    if time.monotonic() >= until:
                        raise RuntimeError(console.read_text()[-3000:])
                    time.sleep(.05)
                cells = garden("cells")
                home = re.search(rf"cell (\d+): {re.escape(HOME)}, .*holds the Display", cells)
                gateway = re.search(r"cell (\d+): #gateway,", cells)
                assert home and gateway, cells
                # Only the filesystem and display can be restarted. The
                # live filesystem can occupy the gateway's binary index.
                init = re.search(r"cell (\d+): /garden/_build/apps/init\.bin,", cells)
                assert init, cells
                handles = garden("caps", init[1])
                assert len(re.findall(r": (?:Program|kind 13) ", handles)) == 2, handles
                grants = garden("caps", gateway[1])
                assert "Instance READ," in grants and "Input WRITE," in grants, grants
                assert "Instance" not in garden("caps", home[1])
                show_home(garden)
                while True:
                    scene = garden("tree")
                    row = re.search(rf'cell/{home[1]}/node/.* visible ([\d.]+),([\d.]+) .*"#gateway"', scene)
                    if row or time.monotonic() >= until:
                        break
                    time.sleep(.05)
                assert row, scene
                x, y = (round(float(v)) + 4 for v in row.groups())
                garden("input", f"move {x} {y}", "down left", "up left")
                while '"Instance"' not in (scene := garden("tree")):
                    assert time.monotonic() < until, scene
                    time.sleep(.05)
                assert '"Capabilities"' in scene and '"Read"' in scene, scene
                graph = re.search(r"cell (\d+): source,", cells)
                assert graph and "Instance" not in garden("caps", graph[1]), cells
                assert garden("src", "hash", "main") == revision
                assert garden("src", "hash", "main", "child.main").split() == definition
                assert definition[0] in garden("src", "list", "main", "child")
                assert "second edition" in garden("src", "show", "main", "child.main")
                assert "builds need a verified installation" in garden("src", "build", "child.main", ok=False).lower()

                def click(text, after=0, before=1280):
                    while True:
                        scene = garden("tree")
                        for x, y in re.findall(rf'cell/{home[1]}/node/.* visible ([\d.]+),([\d.]+) .*"{text}"', scene):
                            if after < float(x) < before and float(y) >= 32:  # below the caption
                                garden("input", f"move {round(float(x))+4} {round(float(y))+4}", "down left", "up left")
                                return float(x)
                        assert time.monotonic() < until, scene
                        time.sleep(.05)

                # The gateway inspector also has a field labelled Source.
                click("Source", before=256)
                column = click("child", after=256)
                click("main", column)
                expected = f"G4 Home: {definition[0]} {definition[0]} {definition[1]}"
                while True:
                    log = console.read_text(errors="replace")
                    scene = garden("tree")
                    if expected in log and "G4 tree: " + revision.strip() in log and "second edition" in scene:
                        break
                    assert time.monotonic() < until, console.read_text()[-2000:] + scene
                    time.sleep(.05)
                print("Home and CLI", *definition, revision.strip(), flush=True)
                garden("good", ok=False)
                garden("halt")
            return wait_off()

        activated = activate_offline(desktop, halt=True)
        assert "home: on screen" in activated and "current copied to good" in activated, activated
        assert "G4 installed page " in activated, activated
        assert "gateway: halt:" in activated and "home: no gateway" not in activated, activated

        # Only Home changes. Observe both the pointer's effect on the
        # disclosure and the keyboard's text inside the actual composer.
        # Home draws the sidebar before the composer consumes a key, so
        # the final Left redraws the field with the complete draft.
        # Give the compositor a cursor-only frame before the UI starts.
        # That frame must not release the root's readiness send.
        window = tree / "sys/home.g"
        window.write_text(window.read_text().replace('  toggle SOURCEROW',
            '  select { until (monotime () + 1200000000) => print "G4 Home: drawing\\n" }\n'
            '  toggle SOURCEROW', 1))
        sidebar = tree / "sys/home/sidebar.g"
        sidebar.write_text(sidebar.read_text().replace('    ui.text "Source" look.colors.text',
            '''    ui.text "Garden source" look.colors.text
    if data.live && data.cellsstate == data.Filled && !isclosed SOURCEROW && data.same drafttext[0..draft.len] "garden" then print "G4 Home: expanded Source and typed garden\\n"'''))
        manage()
        changed = stage()
        assert changed != desktop
        garden("halt")
        garden("boot", "service=0", "network=0", "buildport=0", "offscreen=1",
               "input=tests/boot-home.input", "system=" + changed)
        show_home(garden)
        garden("input", "move 16 71", "down left", "up left")
        garden("input", "move 1096 764", "down left", "up left")
        keys = (34, 30, 19, 32, 18, 49)  # garden
        garden("input", *(f"key {key} {event}" for key in keys for event in ("down", "up")))
        wait(lambda: '"garden"' in garden("tree"), "the typed draft")
        garden("input", "key 105 down", "key 105 up")
        log = wait_off()
        assert f"the root {changed} in slot trial" in log, log
        assert "G4 Home: expanded Source and typed garden" in log, log
        first_frame = log.index("compositor: frame 1 composited")
        assert first_frame < log.index("G4 Home: drawing") < log.index("init: G root ready"), log
        report(log)

        # While the delayed UI has no frame in flight, lose the relay.
        # Its exit must abort the root even though Home is waiting for input.
        relay = tree / "sys/gpu.g"
        relay_text = relay.read_text()
        relay.write_text(relay_text.replace("  let notify, inbox = channel Event 16",
            "  let _ = spawn coro crash ()\n  let notify, inbox = channel Event 16")
            + '\nfn crash = { select { until (monotime () + 400000000) => panic "G4 lost relay" } }\n')
        manage()
        failed_gpu = stage()
        garden("halt")
        lost = activate_offline(failed_gpu)
        report(lost)
        assert lost.count("desktop: GPU stream ended") == 2, lost
        assert "booting good" in lost and f"{desktop} in slot good" in lost, lost
        relay.write_text(relay_text)

        # Losing the gateway while Home is still starting must also
        # abort both trials without confirming a desktop with no operator.
        gateway = tree / "sys/gateway.g"
        original = gateway.read_text()
        gateway.write_text(original.replace("        let _, rx = std.mailbox.split arr byte reader",
            "        let _, rx = std.mailbox.split arr byte reader\n        let _ = spawn coro crash ()")
            + '\nfn crash = { select { until (monotime () + 400000000) => panic "G4 lost gateway" } }\n')
        manage()
        failed_gateway = stage()
        garden("halt")
        lost = activate_offline(failed_gateway)
        report(lost)
        assert lost.count("desktop: gateway ended") == 2, lost
        assert "booting good" in lost and f"{desktop} in slot good" in lost, lost
        gateway.write_text(original)

        # A valid content address alone cannot claim Source's store.
        manage()
        slots = garden("roots")
        original_platform = platform.read_text()
        wrong = garden("push", "_build/tests/hello.bin")
        other = re.search(HEX, wrong)[0]
        platform.write_text(original_platform.replace(source, other))
        garden("src", "import", tree)
        impostor = garden("src", "hash", "main", "system.main").split()[0]
        assert impostor != changed
        assert "unsupported executable" in garden("stage", impostor, ok=False)
        assert garden("roots") == slots
        platform.write_text(original_platform)
        garden("halt")

        # Break the actual service before Home can confirm either attempt.
        gateway.write_text(original.replace("          sourceport state device",
            '          sourceport state device\n'
            '          if let tx = state.service.sourceTx then { try sendraw tx "bad" None }'))
        manage()
        failed_source = stage()
        garden("halt")
        lost = activate_offline(failed_source)
        report(lost)
        assert lost.count("Source ended") == 2, lost
        assert "booting good" in lost and f"{desktop} in slot good" in lost, lost
        gateway.write_text(original)

        # Fail between the first presentation and confirmation. Both
        # attempts and the return to good use the same VM without the compiler.
        program = tree / "sys/desktop/root.g"
        confirm = "    if !send ready 1 then return cell.STOPPED"
        assert program.read_text().count(confirm) == 1
        healthy = program.read_text()
        program.write_text(healthy.replace(confirm,
            '    if cpuTicks () > 0 then panic "G4 failed after present"\n' + confirm))
        manage()
        broken = stage()
        assert broken != changed
        garden("halt")
        fallback = activate_offline(broken)
        report(fallback)
        for marker in (f"{broken} in slot current, attempt 1", "home: on screen", "fault: BRK",
                       f"{broken} in slot current, attempt 2", "home: on screen", "fault: BRK",
                       "booting good", f"{desktop} in slot good", "home: on screen", "init: G root ready"):
            assert marker in fallback, marker + "\n" + fallback
            fallback = fallback.split(marker, 1)[1]

        # Mix a retained local body with the installed font. The file
        # service itself cannot wait for its own page reply.
        program.write_text(healthy)
        panel = tmp / "panel"
        panel.write_bytes(b"iris")
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1", "fs=2",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/fs.g.bin")
        ident = garden("blob", "put", panel).strip()
        home.write_text(f'const PANEL str = blob "{ident}"\n' +
                        home.read_text().replace('  print "G4 font bytes "',
                            '  assert PANEL.len == 4 && PANEL[0] == 105\n  print "G4 font bytes "'))
        shared.write_text(shared.read_text().replace('    print "G4 installed page "',
            '    assert std.text.noto.FONT.len == 0\n    print "G4 installed page "'))
        mixed = stage()
        garden("halt")
        served = activate_offline(mixed)
        assert "G4 installed page " in served and "current copied to good" in served, served
        print("mixed retained payload and installed range served", flush=True)
    finally:
        for n in (name, name + "-try"):
            subprocess.run([BUILD / "garden", "halt", "-n", n], cwd=ROOT, env=env,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--packaged-build", type=Path, default=BUILD,
                        help="earlier version 2 build compatible with the store and asset catalog")
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory), "g4" + uuid.uuid4().hex[:8], parser.parse_args().packaged_build)
