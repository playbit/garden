"""After gmake full, run python3 tests/prepare.py. No compiler or launcher changes between editors."""
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import tempfile
import time

from compiler_checks import app_jobs

BUILD = Path("_build")
LAUNCHER = BUILD / "tests/prepare.g.bin"


def seed(tmp, disk, env):
    name = f"prepare{os.getpid()}"
    link = BUILD / (name + ".store.img")
    link.symlink_to(disk)

    def cli(cmd, *args):
        return subprocess.check_output([BUILD / "garden", cmd, "-n", name, *args],
                                       env=env, text=True, timeout=180)

    try:
        cli("boot", "service=0", "network=0", "offscreen=1", "gateway=0", "source=1",
            BUILD / "apps/gateway.g.bin", BUILD / "apps/source.bin")
        tree = tmp / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
        text = Path("tests/fixtures/prepared-editor.g").read_text()

        def retain(app, tag):
            (tree / (app + ".g")).write_text(text.replace("report 11", f"report {tag}"))
            cli("src", "import", tree)
            h, p = cli("src", "hash", "main", app + ".main").split()[:2]
            result = cli("src", "add", h)
            assert "installed locally" in result, result
            return bytes.fromhex(h), p

        first, a = retain("first", 11)
        second, b = retain("second", 22)
        revised, c = retain("first", 33)
        assert len({a, b, c}) == 3
        text = text.replace("fn main", "-- New source, identical code.\nfn main")
        dropped, same = retain("first", 33)
        assert same == c and dropped != revised
        cli("src", "drop", dropped.hex())
        assert cli("src", "status", dropped.hex()).startswith("absent ")
        contract = tree / "std/open_file.g"
        contract.write_text("-- Different declaration, same structure.\n" + contract.read_text())
        wrong, d = retain("first", 33)
        assert d == c and wrong not in (revised, dropped)
        return first + second + revised + wrong + dropped
    finally:
        try:
            cli("halt")
        finally:
            link.unlink()


def launch(tmp, disk, env, choices, collect, launcher, build, native):
    path = tmp / "agent"
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci "
            f"gateway=0 source=1 first=2 -- /garden/{launcher} "
            "/garden/_build/apps/source.bin /garden/_build/apps/init.bin")
    with tempfile.TemporaryFile() as log, socket.socket(socket.AF_UNIX) as port:
        vm = subprocess.Popen([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
                               line, "2048", "4", f"share={Path.cwd()}", f"disk={disk}",
                               f"agent={path}"], env=env, stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 60
            port.settimeout(30)
            while True:
                try:
                    port.connect(str(path))
                    break
                except (FileNotFoundError, ConnectionRefusedError):
                    if vm.poll() is not None or time.monotonic() > deadline:
                        raise
                    time.sleep(.05)
            payload = choices + struct.pack("<Q", collect)
            port.sendall(struct.pack("<II", 22, len(payload)) + payload)
            status = vm.wait(timeout=180)
            assert status == 0, status
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            log.seek(0)
            console = log.read().decode(errors="replace")
            print(console, flush=True)
    assert f"bedrock: cell 0: /garden/{launcher}," in console
    assert "prepare passed" in console and ": fault:" not in console
    assert "source: FAILED:" not in console
    if collect:
        assert "collected 6 before first launch" in console
    # Cancelled and retried first, second, abandoned and warm first, revised.
    stages = console.split("prepare 0 in ")
    assert len(stages) == 5, console
    if native:
        return [app_jobs(stage) for stage in stages]
    assert "native: " not in console
    return [stage.count("cc-service: build ") for stage in stages]


def exercise(launcher=LAUNCHER, *, source_build=BUILD, native=True):
    with tempfile.TemporaryDirectory(dir="/tmp") as name:
        tmp = Path(name).resolve()
        disk = tmp / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        env = dict(os.environ, GARDEN_PROFILE=str(tmp))
        choices = seed(tmp, disk, env)
        cold = [2, 2, 0, 2, 0]

        def check(profile, collect, expected):
            jobs = launch(tmp, disk, profile, choices, collect, launcher, source_build, native)
            assert jobs == expected, jobs

        check(env, False, cold)
        assert (tmp / "build-cache.key").exists()
        check(env, True, [0] * 5)
        # Collection removed the stored results. Live Programs survived it.
        check(env, False, cold)
        # The same disk outside its profile gets a fresh key.
        transient = dict(env, GARDEN_PROFILE=str(tmp / "other"))
        check(transient, True, cold)


if __name__ == "__main__":
    exercise()
