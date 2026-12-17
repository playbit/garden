"""Stage the counter in a private Mac VM. Run only from _build/boot-study."""

import os
import shutil
import subprocess
import tempfile
import time
import uuid
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path

build = Path("..").resolve()
M = 1 << 20
if not __debug__ or Path.cwd() != build / "boot-study" or build.name != "_build":
    raise RuntimeError("Use a fresh _build/boot-study with Python assertions enabled")


@contextmanager
def machine(disk):
    name = "study" + uuid.uuid4().hex[:8]
    link = build / (name + ".store.img")
    env = dict(os.environ, GARDEN_PROFILE=str(disk.parent))
    env.pop("GARDEN_BUILD_PORT", None)

    def garden(op, *args, stdin=None):
        r = subprocess.run(
            [build / "garden", op, "-n", name, *args],
            check=False,
            input=stdin,
            env=env,
            cwd=build.parent,
            capture_output=True,
            text=True,
            timeout=210,
        )
        if r.returncode:
            raise RuntimeError(r.stdout[-2000:] + r.stderr[-2000:])
        return r.stdout + r.stderr

    link.symlink_to(disk)
    try:
        yield garden, build / (name + ".pid"), build / (name + ".console")
    finally:
        if link.is_symlink() and link.readlink() == disk:
            link.unlink()


def stage(garden, revision, first=None):
    garden(
        "boot",
        "offscreen=1",
        "service=0",
        "network=0",
        "gateway=0",
        "source=1",
        "_build/apps/gateway.g.bin",
        "_build/apps/source.bin",
    )
    try:
        if revision == 1:
            garden("src", "import", Path("src").resolve())
        else:
            garden("src", "open", "main", f"edit{revision}")
            garden(
                "src",
                "put",
                f"edit{revision}",
                "system",
                stdin=f"fn revision -> int = {revision}\n",
            )
            garden("src", "commit", f"edit{revision}", f"Revision {revision}")
        root = garden("src", "hash", "main", "system.main").split()[0]
        print(garden("stage", root))
        state = garden("roots")
        assert "trial: root " + root in state, state
        if first:
            assert root != first and state.count("root " + first) == 2, state
        return root
    finally:
        garden("halt")


def prepare():
    tree = Path("src")
    (tree / "std").mkdir(parents=True)
    shutil.copy(build.parent / "src/std/cell.g", tree / "std")
    h = sha256((build / "bedrock").read_bytes()).hexdigest()
    (tree / "system.g").write_text(
        """type Startup = rec ready wchan int
persist visits int

fn revision -> int = 1

fn main boot Startup = {
  bedrock "DIGEST"
  visits = visits + 1
  commit visits
  var line = copy "X root counter visit 0\\n"
  line[0] = "0ABC"[revision ()]
  line[21] = "0123456789"[visits]
  write line
  try send boot.ready 1
}
""".replace("DIGEST", h)
    )
    with tempfile.TemporaryDirectory() as tmp:
        disk = Path(tmp) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(510 * M)
        with machine(disk) as (garden, pid, console):
            first = stage(garden, 1)
            garden(
                "boot",
                "offscreen=1",
                "service=0",
                "network=0",
                "buildport=0",
                "gateway=0",
                "_build/apps/gateway.g.bin",
            )
            try:
                receipt = garden("activate", first)
                assert f"committed {first} to current" in receipt, receipt
                deadline = time.monotonic() + 45
                while pid.exists():
                    try:
                        os.kill(int(pid.read_text()), 0)
                    except (ProcessLookupError, FileNotFoundError):
                        break
                    assert time.monotonic() < deadline
                    time.sleep(0.05)
                activated = console.read_text(errors="replace")
                assert (
                    "A root counter visit 1" in activated
                    and "current copied to good" in activated
                ), activated[-1500:]
            except BaseException:
                garden("halt")
                raise
            shutil.copyfile(disk, "only-a.img")
            second = stage(garden, 2, first)
        Path("selections").write_text(first + "\n" + second + "\n")
        shutil.copyfile(disk, "prepared.img")


def restage():
    # The VM is stopped. Export only the Garden partition and change B's selection.
    with tempfile.TemporaryDirectory() as tmp:
        disk = Path(tmp) / "disk.img"
        with open("other.raw", "rb") as src, disk.open("xb") as dst:
            src.seek(4 * M)
            for i in range(510):
                dst.write(src.read(M))
        with machine(disk) as (garden, _, _):
            first, second = Path("selections").read_text().split()
            third = stage(garden, 3, first)
            assert third != second
        assert disk.stat().st_size == 510 * M
        with open("other.raw", "r+b") as dst, disk.open("rb") as src:
            dst.seek(4 * M)
            shutil.copyfileobj(src, dst)
        return third


if __name__ == "__main__":
    prepare()
