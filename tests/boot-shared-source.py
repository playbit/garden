#!/usr/bin/env python3
"""Boot an unpublished-to-this-disk G4 revision by one hash, after gmake."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import argparse
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HEX = r"[0-9a-f]{64}"
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58  # noqa: E402


def shared_hash(digest):
    return base58(bytes.fromhex(digest))


def relay_until_close(listener, publisher, mode, connected=None):
    listener.settimeout(60)
    with listener.accept()[0] as dest:
        relay_frames(dest, publisher, mode, connected)


def relay_frames(dest, publisher, mode, connected=None):
    """Relay source frames, optionally cutting the link or pacing a single object."""
    with socket.socket(socket.AF_UNIX) as src, selectors.DefaultSelector() as poll:
        src.connect(str(publisher))
        if connected:
            connected()
        poll.register(src, selectors.EVENT_READ)
        poll.register(dest, selectors.EVENT_READ)
        buf = bytearray()
        packs = 0
        delayed = 0
        while True:
            ready = poll.select(20)
            assert ready, "no source transfer"
            for key, _ in ready:
                data = key.fileobj.recv(8192)
                assert data, "transfer ended before the cut"
                if key.fileobj is dest:
                    src.sendall(data)
                    continue
                buf.extend(data)
                while 0xc0 in buf:
                    end = buf.index(0xc0)
                    frame = buf[:end]
                    del buf[:end+1]
                    raw = frame.replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")
                    kind = raw[2:4]
                    if kind == bytes([2, 4]):
                        packs += 1
                        # Two interior frames of the same definition wait over
                        # 120s in total without finishing a verified object.
                        if mode == "slow" and delayed < 2 and raw[12:] == b"x" * 4086:
                            delayed += 1
                            time.sleep(61)
                        if mode == "partial" and packs == 2:
                            dest.sendall(frame[:16])
                            return
                    if mode == "before-end" and kind == bytes([2, 5]):
                        return
                    dest.sendall(frame + b"\xc0")
                    if kind == bytes([2, 5]):
                        assert mode != "slow" or delayed == 2, "did not pace two interior PACKs"
                        return


def exercise(tmp, package):
    a, b = ["g4" + x + uuid.uuid4().hex[:6] for x in ("a", "b")]
    publisher = BUILD / (a + ".peer.sock")
    console = BUILD / (b + ".console")
    env = dict(os.environ, GARDEN_PROFILE=str(tmp), GARDEN_SOURCE_PEER=str(publisher))
    tree = tmp / "src"
    shutil.copytree(ROOT / "tests/fixtures/g4", tree)
    bedrock = sha256((BUILD / "bedrock").read_bytes()).hexdigest()
    (tree / "platform.g").write_text(f'const BEDROCK str = "{bedrock}"\n')
    child = tree / "child.g"
    root = tree / "system.g"

    def garden(n, op, *args, ok=True, peer=None, text=None):
        r = subprocess.run([BUILD / "garden", op, "-n", n, *map(str, args)], cwd=ROOT,
                           env=env if peer is None else dict(env, GARDEN_SOURCE_PEER=str(peer)),
                           input=text, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
        assert (r.returncode == 0) == ok, (op, n, args, r.stdout)
        return r.stdout

    def manage(n):
        garden(n, "boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1", "peer=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    def import_tree(n):
        garden(n, "src", "import", tree)
        return re.findall(HEX, garden(n, "src", "hash", "main", "system.main"))[0]

    def boot(h, *args, **options):
        log = garden(b, "boot", *args, h, **options)
        for line in log.splitlines():
            if any(s in line for s in ("garden:", "no slot holds", "G4 child:", "G root", "chosen by system=", "trial: root")):
                print(line, flush=True)
        return log

    def packaged_boot(h, *args, peer=publisher):
        r = subprocess.run([package / "Contents/MacOS/garden", "boot", *args, h],
                           env=dict(env, GARDEN_PROFILE=str(tmp / "selected"), GARDEN_SOURCE_PEER=str(peer)), cwd=tmp,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
        assert r.returncode == 0 and "init: G root ready" in r.stdout, r.stdout
        print("Packaged profile:", next(line for line in r.stdout.splitlines() if "G4 child:" in line))
        return r.stdout

    def builds():
        m = re.findall(r"bedrock: port: build: (\d+) bytes in, (\d+) out", console.read_text(errors="replace"))
        assert m, console.read_text()[-3000:]
        print("Preparation build port (in, out)", m[-1], flush=True)
        return tuple(map(int, m[-1]))

    def activate(h):
        assert "committed" in garden(b, "activate", h)
        until = time.monotonic() + 30
        while time.monotonic() < until:
            try:
                os.kill(int((BUILD / (b + ".pid")).read_text()), 0)
            except (FileNotFoundError, ProcessLookupError):
                break
            time.sleep(.05)
        else:
            raise AssertionError("activated Garden did not power off")
        return console.read_text(errors="replace")

    disks = []
    try:
        for n in [a, b]:
            path = BUILD / (n + ".store.img")
            image = tmp / ("disk.img" if n == b else "publisher.img")
            with image.open("xb") as f:
                f.truncate(512 << 20)
            path.symlink_to(image)
            disks.append(path)
        manage(b)
        first = import_tree(b)
        authored = garden(b, "src", "log", "main")
        garden(b, "halt")
        log = boot(first, "network=0")
        assert "no slot holds" in log and "source missing" not in log and "G4 child: first edition" in log
        assert "init: G root ready" in log and builds()[1] > 1
        manage(b)
        assert "current copied to good" in activate(first)
        manage(b)
        original = garden(b, "roots")
        assert all(f"{slot}: root {first}, attempts 0" in original for slot in ("current", "good", "trial"))
        garden(b, "halt")

        # Introduce definitions after the recipient has its own committed graph and boot slots.
        manage(a)
        (tree / ".base").unlink(missing_ok=True)
        padding = "-- " + "x" * 16384 + "\n"
        (tree / "edition.g").write_text('fn message -> str = value ()\n\n' + padding + 'fn value -> str = "orchard 731"\n')
        child.write_text(child.read_text().replace('write "G4 child: first edition\\n"',
                         'write "G4 child: "\n  write (edition.message ())\n  write "\\n"'))
        remote = import_tree(a)
        garden(a, "src", "publish", remote)
        assert "peer unavailable" in boot(remote, peer=tmp / "absent.sock", ok=False)
        manage(b)
        assert garden(b, "roots") == original
        garden(b, "halt")

        # The first CLI owns this checkout across its VM handoffs. Interrupt
        # a fetch before the publisher answers and retry on the stopped disk.
        with socket.socket(socket.AF_UNIX) as listener:
            stalled = tmp / "stalled.sock"
            listener.bind(str(stalled))
            listener.listen()
            listener.settimeout(60)
            with subprocess.Popen([BUILD / "garden", "boot", "-n", b, remote], cwd=ROOT,
                                  env=dict(env, GARDEN_SOURCE_PEER=str(stalled)),
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as cli:
                try:
                    with listener.accept()[0]:
                        pid = int((BUILD / (b + ".pid")).read_text())
                        assert "boot of " + b + " is already in progress" in garden(b, "boot", ok=False)
                        cli.send_signal(signal.SIGINT)
                        assert cli.wait(timeout=5) != 0
                finally:
                    if cli.poll() is None:
                        cli.kill()
                until = time.monotonic() + 10
                while time.monotonic() < until:
                    try:
                        os.kill(pid, 0)
                    except ProcessLookupError:
                        break
                    time.sleep(.05)
                else:
                    raise AssertionError("cancelled preparation kept its VM")
        manage(b)
        assert garden(b, "roots") == original
        garden(b, "halt")

        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as workers:
            finished = tmp / "finished.sock"
            listener.bind(str(finished))
            listener.listen()
            task = workers.submit(relay_until_close, listener, publisher, "slow")
            log = boot(shared_hash(remote), peer=finished)
            task.result()
        assert f"system={remote}: no slot holds" in log and f"trial: root {remote}, attempts 0" in log
        assert re.search(r"verified transfer: installed [1-9]\d* objects [1-9]\d* bytes", log)
        assert "G4 child: orchard 731" in log and "init: G root ready" in log and builds()[1] > 1
        if package:
            selected = tmp / "selected"
            (tmp / "packaged").mkdir()
            selected.symlink_to(tmp / "packaged")

            def switch_profile():
                alternate = tmp / "alternate"
                alternate.mkdir()
                replacement = tmp / "new-selection"
                replacement.symlink_to(alternate)
                replacement.replace(selected)
                busy = subprocess.run([package / "Contents/MacOS/garden", "boot", remote],
                                      env=dict(env, GARDEN_PROFILE=str(tmp / "packaged")), cwd=tmp,
                                      capture_output=True, text=True, timeout=10)
                assert busy.returncode and "cannot reserve profile" in busy.stderr, busy

            with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as workers:
                switched = tmp / "switch.sock"
                listener.bind(str(switched))
                listener.listen()
                task = workers.submit(relay_until_close, listener, publisher, "complete", switch_profile)
                log = packaged_boot(shared_hash(remote), peer=switched)
                task.result()
            assert not list((tmp / "alternate").iterdir())
            selected.unlink()
            selected.symlink_to(tmp / "packaged")
            assert "no slot holds" in log and "verified transfer: installed " in log and "G4 child: orchard 731" in log
        garden(a, "halt")
        if package:
            log = packaged_boot(remote, "network=0", "buildport=0")
            assert "no slot holds" not in log and "G4 child: orchard 731" in log
        log = boot(remote, "network=0", "buildport=0")
        assert "G4 child: orchard 731" in log and "init: G root ready" in log and "no slot holds" not in log

        manage(b)
        assert garden(b, "src", "log", "main") == authored
        after = garden(b, "roots")
        assert all(f"{s}: root {first}, attempts 0" in after for s in ("current", "good"))
        assert f"trial: root {remote}, attempts 0" in after
        garden(b, "stage", first)
        garden(b, "halt")
        log = boot(remote, "network=0")
        assert "no slot holds" in log and "source missing" not in log and "G4 child: orchard 731" in log
        assert builds() == (120, 1)

        manage(a)
        (tree / "platform.g").write_text(f'const BEDROCK str = "{"ee" * 32}"\n')
        incompatible = import_tree(a)
        garden(a, "src", "publish", incompatible)
        log = boot(incompatible, ok=False)
        assert "verified transfer" in log and "source stage failed" in log and "Bedrock" in log
        manage(b)
        assert garden(b, "roots") == after
        garden(b, "halt")

        (tree / "platform.g").write_text(f'const BEDROCK str = "{bedrock}"\n')
        root.write_text(root.read_text().replace("  try send ready 1",
                        '  write "init: G root ready\\n"\n  if cpuTicks () > 0 then panic "unready"\n  try send ready 1'))
        edition = tree / "edition.g"
        edition.write_text(edition.read_text().replace(padding, "").replace("orchard 731", "late harvest"))
        bad = import_tree(a)
        garden(a, "src", "publish", bad)
        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as workers:
            cut = tmp / "cut.sock"
            listener.bind(str(cut))
            listener.listen()
            task = workers.submit(relay_until_close, listener, publisher, "partial")
            partial = boot(bad, peer=cut, ok=False)
            task.result()
        assert re.search(r"interrupted: fetching 4 objects [1-9]\d* bytes", partial), partial
        manage(b)
        assert garden(b, "roots") == after
        garden(b, "halt")

        log = boot(bad, ok=False)
        assert re.search(r"verified transfer: installed 2 objects [1-9]\d* bytes", log), log
        assert "fault: BRK" in log and "G root exited before readiness" in log and "booting good" not in log
        manage(b)
        fallback = activate(bad)
        for marker in [f"{bad} in slot current, attempt 1", "fault: BRK", f"{bad} in slot current, attempt 2",
                       "fault: BRK", "booting good", f"{first} in slot good", "G4 child: first edition"]:
            assert marker in fallback, fallback
            print(marker, flush=True)
            fallback = fallback.split(marker, 1)[1]
        manage(b)
        slots = garden(b, "roots")
        print(slots)
        assert f"current: root {bad}, attempts 2" in slots and f"good: root {first}, attempts 0" in slots
        assert f"trial: root {bad}, attempts 0" in slots and garden(b, "src", "log", "main") == authored
        print("Recipient main unchanged:", authored.splitlines()[0])
        garden(b, "halt")

        # All PACKs survive a lost END. Recover the installed pin offline, and
        # let the ready system run past the runner's 120-second test deadline.
        root.write_text((ROOT / "tests/fixtures/g4/system.g").read_text().replace("  try send ready 1",
                        '  try send ready 1\n  select { until (monotime () + 121000000000) => { } }\n  write "still running\\n"'))
        lasting = import_tree(a)
        garden(a, "src", "publish", lasting)
        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as workers:
            cut = tmp / "no-end.sock"
            listener.bind(str(cut))
            listener.listen()
            task = workers.submit(boot, lasting, peer=cut, ok=False)
            relay_until_close(listener, publisher, "before-end")
            # END still owns the live install while Source drains its PACKs.
            until = time.monotonic() + 10
            while True:
                refused = garden(b, "stage", lasting, ok=False)
                if "source build or transfer is busy" in refused:
                    break
                assert "incomplete local source closure" in refused and time.monotonic() < until, refused
                time.sleep(.1)
            partial = task.result()
        assert re.search(r"interrupted: fetching [1-9]\d* objects", partial), partial
        garden(a, "halt")
        log = boot(shared_hash(lasting), "network=0")
        assert "init: G root ready" in log and "still running" in log, log
        assert "source missing" not in log, log
        manage(b)
        garden(b, "src", "collect")
        assert garden(b, "src", "status", lasting).startswith("installed ")
        print("Recovered installed pin offline; ready root ran beyond the test timeout and powered off", flush=True)

        # Race another pin against END, then recover without restarting Source.
        for h in (remote, incompatible, bad, lasting):
            garden(b, "src", "drop", h)
        garden(b, "src", "collect")
        garden(b, "src", "open", "main", "slots")
        for i in range(16):
            garden(b, "src", "put", "slots", "", text=f"fn sample = exit ({i})")
            slot = garden(b, "src", "hash", "slots", "sample").split()[0]
            if i < 15:
                garden(b, "src", "publish", slot)
        manage(a)
        with socket.socket(socket.AF_UNIX) as recipient:
            recipient.connect(str(BUILD / (b + ".peer.sock")))
            assert "fetching" in garden(b, "src", "add", remote)
            garden(b, "src", "publish", slot)
            relay_frames(recipient, publisher, "complete")
        until = time.monotonic() + 10
        while True:
            failed = garden(b, "src", "status", remote)
            if failed.startswith("failed "):
                break
            assert time.monotonic() < until, failed
            time.sleep(.05)
        assert re.match(r"failed [1-9]\d* objects [1-9]\d* bytes", failed), failed
        assert "all 16 source pin slots are in use" in failed, failed
        previous = garden(b, "roots")
        assert "could not retain" in garden(b, "stage", remote, ok=False)
        assert garden(b, "roots") == previous
        assert garden(b, "src", "status", remote) == failed
        garden(b, "src", "drop", slot)
        garden(b, "stage", remote)
        assert f"trial: root {remote}, attempts 0" in garden(b, "roots")
        installed = garden(b, "src", "status", remote)
        assert installed == failed.splitlines(keepends=True)[0].replace("failed", "installed", 1), installed
        assert garden(b, "src", "status", remote) == installed
        assert garden(b, "src", "log", "main") == authored
        print("Recovered on the same instance:", installed.strip(), flush=True)
    finally:
        for n in (b, a):
            subprocess.run([BUILD / "garden", "halt", "-n", n], cwd=ROOT, env=env, capture_output=True)
        for path in disks:
            path.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, help="also test a new profile of this packaged Garden.app")
    package = parser.parse_args().package
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory), package.resolve() if package else None)
