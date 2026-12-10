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
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HEX = r"[0-9a-f]{64}"


def relay_until_close(listener, publisher, truncate):
    """Close in the second PACK or immediately after forwarding END."""
    listener.settimeout(60)
    with listener.accept()[0] as dest, socket.socket(socket.AF_UNIX) as src, selectors.DefaultSelector() as poll:
        src.connect(str(publisher))
        poll.register(src, selectors.EVENT_READ)
        poll.register(dest, selectors.EVENT_READ)
        buf = bytearray()
        packs = 0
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
                    kind = frame.replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")[2:4]
                    if kind == bytes([2, 4]):
                        packs += 1
                        if truncate and packs == 2:
                            dest.sendall(frame[:16])
                            return
                    dest.sendall(frame + b"\xc0")
                    if kind == bytes([2, 5]):
                        return


def exercise(tmp, package):
    a, b = ["g4" + x + uuid.uuid4().hex[:6] for x in ("a", "b")]
    publisher = BUILD / (a + ".peer.sock")
    console = BUILD / (b + ".console")
    env = dict(os.environ, GARDEN_PROFILE=str(tmp), GARDEN_SOURCE_PEER=str(publisher))
    tree = tmp / "src"
    shutil.copytree(ROOT / "tests/fixtures/g4", tree)
    supervisor = sha256((BUILD / "sv").read_bytes()).hexdigest()
    (tree / "platform.g").write_text(f'const SV str = "{supervisor}"\n')
    child = tree / "child.g"
    root = tree / "system.g"

    def garden(n, op, *args, ok=True, peer=None):
        r = subprocess.run([BUILD / "garden", op, "-n", n, *map(str, args)], cwd=ROOT,
                           env=env if peer is None else dict(env, GARDEN_SOURCE_PEER=str(peer)),
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
        assert (r.returncode == 0) == ok, (op, n, args, r.stdout)
        return r.stdout

    def manage(n):
        garden(n, "boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1", "peer=1",
               "_build/apps/gateway.bin", "_build/apps/source.bin")

    def import_tree(n):
        garden(n, "src", "import", tree)
        return re.findall(HEX, garden(n, "src", "hash", "main", "system.main"))[0]

    def boot(h, *args, **options):
        log = garden(b, "boot", *args, h, **options)
        for line in log.splitlines():
            if any(s in line for s in ("garden:", "no slot holds", "G4 child:", "G root", "chosen by system=", "trial: root")):
                print(line, flush=True)
        return log

    def packaged_boot(h, *args):
        r = subprocess.run([package / "Contents/MacOS/garden", "boot", *args, h],
                           env=dict(env, GARDEN_PROFILE=str(tmp / "packaged")), cwd=tmp,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
        assert r.returncode == 0 and "init: G root ready" in r.stdout, r.stdout
        print("Packaged profile:", next(line for line in r.stdout.splitlines() if "G4 child:" in line))
        return r.stdout

    def builds():
        m = re.findall(r"sv: port: build: (\d+) bytes in, (\d+) out", console.read_text(errors="replace"))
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
        (tree / "edition.g").write_text('fn value -> str = "orchard 731"\nfn message -> str = value ()\n')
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
            task = workers.submit(relay_until_close, listener, publisher, False)
            log = boot(remote, peer=finished)
            task.result()
        assert f"system={remote}: no slot holds" in log and f"trial: root {remote}, attempts 0" in log
        assert re.search(r"verified transfer: installed [1-9]\d* objects [1-9]\d* bytes", log)
        assert "G4 child: orchard 731" in log and "init: G root ready" in log and builds()[1] > 1
        if package:
            log = packaged_boot(remote)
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
        (tree / "platform.g").write_text(f'const SV str = "{"ee" * 32}"\n')
        incompatible = import_tree(a)
        garden(a, "src", "publish", incompatible)
        log = boot(incompatible, ok=False)
        assert "verified transfer" in log and "source stage failed" in log and "supervisor" in log
        manage(b)
        assert garden(b, "roots") == after
        garden(b, "halt")

        (tree / "platform.g").write_text(f'const SV str = "{supervisor}"\n')
        root.write_text(root.read_text().replace("  try send ready 1",
                        '  if cpuTicks () > 0 then panic "unready"\n  try send ready 1'))
        edition = tree / "edition.g"
        edition.write_text(edition.read_text().replace("orchard 731", "late harvest"))
        bad = import_tree(a)
        garden(a, "src", "publish", bad)
        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(1) as workers:
            cut = tmp / "cut.sock"
            listener.bind(str(cut))
            listener.listen()
            task = workers.submit(relay_until_close, listener, publisher, True)
            partial = boot(bad, peer=cut, ok=False)
            task.result()
        assert re.search(r"interrupted: fetching [1-9]\d* objects [1-9]\d* bytes", partial), partial
        manage(b)
        assert garden(b, "roots") == after
        garden(b, "halt")

        log = boot(bad)
        assert re.search(r"verified transfer: installed [1-9]\d* objects [1-9]\d* bytes", log), log
        assert "fault: BRK" in log and "booting good" not in log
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
    finally:
        for n in (b, a):
            subprocess.run([BUILD / "garden", "halt", "-n", n], cwd=ROOT, env=env, capture_output=True)
        for path in disks:
            path.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, help="also test a new profile of this packaged Garden.app")
    package = parser.parse_args().package
    with tempfile.TemporaryDirectory(dir="/private/tmp") as directory:
        exercise(Path(directory), package.resolve() if package else None)
