#!/usr/bin/env python3
"""Offline boot of a checked source closure with public assets, including previous."""
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

sys.path.insert(0, "tools")
from blobid import base58, blob_id  # noqa: E402

BUILD = Path("_build")


def exercise(tmp):
    name = "assets" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))
    disk = tmp / "disk.img"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    link = BUILD / (name + ".store.img")
    console = BUILD / (name + ".console")
    tree = tmp / "src"
    shutil.copytree("tests/fixtures/g4", tree)
    system = tree / "system.g"
    source = system.read_text()
    font = Path("src/std/text/inter.ttf")
    ranges = Path("src/std/text/unicode/ranges.bin")
    icons = Path("src/std/ui/icons.bin")

    def edition(properties, runs):
        # The compiler numbers slots in ID order. The root contributes its
        # slots to the retained catalog before the child's panel.
        files = sorted((font, properties, runs), key=lambda p: blob_id(p.read_bytes()))
        constants = "".join(f'const {name} str = blob "{base58(blob_id(file.read_bytes()))}"\n'
                            for name, file in (("FONT", font), ("RANGES", properties), ("RUNS", runs)))
        checks = ("  assert FONT.len == 78776\n"
                  f"  assert RANGES[65] == {properties.read_bytes()[65]}\n"
                  f"  assert RUNS[0] == {runs.read_bytes()[0]}\n")
        system.write_text(constants + source.replace("  let report", checks + "  let report"))
        return files

    shutil.copyfile("src/sys/platform.g", tree / "platform.g")
    manifest = tmp / "ordinary.list"
    manifest.write_text("".join(row for row in (BUILD / "loader.list").read_text().splitlines(True)
                                if row.startswith(("dir /dev ", "nod /dev/console ", "dir /proc ",
                                                   "file /cell ", "file /init "))))
    tiny = tmp / "ordinary.cpio"
    with tiny.open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", manifest], stdout=out, check=True)

    def garden(op, *args, ok=True):
        result = subprocess.run([BUILD / "garden", op, "-n", name, *args],
                                capture_output=True, text=True, env=env, timeout=180)
        text = result.stdout + result.stderr
        assert (result.returncode == 0) == ok, (op, text, console.read_text()[-1200:])
        return text

    def manage():
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1", "fs=2",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/fs.g.bin")

    def import_root():
        garden("src", "import", tree)
        return garden("src", "hash", "main", "system.main").split()[0]

    def activate(root):
        assert f"committed {root} to current" in garden("activate", root)
        pid = BUILD / (name + ".pid")
        until = time.monotonic() + 45
        while pid.exists():
            try:
                os.kill(int(pid.read_text()), 0)
            except (ProcessLookupError, FileNotFoundError):
                break
            assert time.monotonic() < until
            time.sleep(.05)
        assert "current copied to good" in console.read_text(), console.read_text()[-1800:]

    def direct(line="", *args, archive=tiny, image=disk):
        result = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", archive,
                                 "console=hvc0 driver_async_probe=virtio-pci " + line,
                                 "256", "1", "disk=" + str(image), "timeout=30", *args],
                                env=dict(env, GARDEN_BUILD_PORT="0"), text=True,
                                capture_output=True, timeout=60, check=True)
        return result.stdout + result.stderr

    def ordinary(root, marker, previous=False):
        log = direct("system=previous" if previous else "")
        assert f"{root} in slot current" in log and marker in log, log
        assert "init: G root ready" in log and "cell 11: exit 0:" in log, log
        assert ("current copied to good" in log) == previous and "cc-service:" not in log, log
        print(tiny.stat().st_size, marker, flush=True)

    link.symlink_to(disk)
    try:
        manage()
        edition(ranges, icons)
        a = import_root()
        assert a in garden("stage", a)
        activate(a)
        ordinary(a, "first edition")
        manage()
        # Change only the ink of the first run, keeping its length.
        ink = tmp / "ink"
        data = bytearray(icons.read_bytes())
        data[0] ^= 0xf0
        ink.write_bytes(data)
        assert base58(blob_id(data)) == garden("blob", "put", ink).strip()
        files = edition(ranges, ink)
        panel = tmp / "panel"
        data = bytes(range(256)) * 256
        panel.write_bytes(data)
        assert blob_id(data) not in (BUILD / "system-assets").read_bytes()
        ident = base58(blob_id(data))
        child = tree / "child.g"
        child.write_text(f'''const PANEL str = blob "{ident}"
fn main report wchan int = {{
  assert PANEL.len == 65536
  for i in 0..PANEL.len {{ assert int PANEL[i] == i % 256 }}
  write "second panel checked\\n"
  try send report 7
}}
''')
        b = import_root()
        before = garden("roots")
        assert "public boot catalog" in garden("stage", b, ok=False)
        assert garden("roots") == before
        assert ident == garden("blob", "put", panel).strip()
        assert b in garden("stage", b)
        descriptors = tmp / "descriptors"
        descriptors.touch()
        catalog = tmp / "catalog"
        subprocess.run([sys.executable, "tools/system-assets.py", catalog, descriptors, *files, panel],
                       check=True)
        digest = sha256(catalog.read_bytes()).hexdigest()
        assert digest in garden("binaries")
        garden("collect")
        activate(b)
        ordinary(b, "second panel checked")
        ordinary(a, "first edition", previous=True)

        # Displace B from trial so only the previous receipt keeps it.
        manage()
        assert a in garden("stage", a)
        other = tmp / "garbage"
        other.write_bytes(b"unreferenced")
        garbage = sha256(other.read_bytes()).hexdigest()
        assert garbage in garden("push", other)
        assert garbage in garden("binaries")
        print(garden("collect"), flush=True)
        binaries = garden("binaries")
        assert garbage not in binaries and digest in binaries, binaries
        print("retained after collection", catalog.stat().st_size, digest)
        garden("halt")
        ordinary(b, "second panel checked", previous=True)
        ordinary(a, "first edition", previous=True)

        # Fault a stopped copy. Only the injector receives a share.
        missing = tmp / "missing.img"
        subprocess.run(["cp", "-c", disk, missing], check=True)
        target = tmp / "share/_build/apps"
        target.mkdir(parents=True)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                        Path("tests/fixtures/previous-assets-missing.c").resolve(), tmp], check=True)
        shutil.copyfile(tmp / "app.bin", target / "init.bin")
        log = direct("share=garden -- /garden/_build/apps/init.bin", "share=" + str(tmp / "share"),
                     archive=BUILD / "initramfs.cpio", image=missing)
        assert "removed catalog" in log, log
        refused = direct("system=previous", image=missing)
        assert "boot dependency missing" in refused and "init: started G root" not in refused, refused
        log = direct(image=missing)
        assert f"{a} in slot current" in log and "first edition" in log and "G root ready" in log, log
        print("missing previous catalog refused before replacing A")

        # Confirm C on the intact disk. A becomes previous and B leaves the closure.
        manage()
        first = Path("tests/fixtures/g4/child.g").read_text()
        child.write_text(first.replace("first edition", "third edition"))
        # Independently change the line class of A, retaining the original ink.
        classes = tmp / "classes"
        data = bytearray(ranges.read_bytes())
        data[65] ^= 1
        classes.write_bytes(data)
        assert base58(blob_id(data)) == garden("blob", "put", classes).strip()
        edition(classes, icons)
        c = import_root()
        assert c in garden("stage", c)
        activate(c)
        manage()
        garden("collect")
        assert digest not in garden("binaries")
        garden("halt")
        ordinary(c, "third edition")
        ordinary(a, "first edition", previous=True)
        ordinary(c, "third edition", previous=True)
        print("retired catalog collected")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], env=env, capture_output=True, timeout=30)
        link.unlink()


with tempfile.TemporaryDirectory() as directory:
    exercise(Path(directory))
