"""Compare guest-built Hello and Home with make's. Run gmake test-compiler-parity."""
import hashlib
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile
import time

from compiler_checks import app_jobs
from desktop.recovery import program_output, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CASES = {"tests.hello.main": BUILD / "tests/hello.g.bin", "sys.home.main": BUILD / "apps/home.g.bin"}


def exercise():
    name = "cc" + secrets.token_hex(4)
    socket = BUILD / (name + ".sock")
    results = Path(tempfile.mkdtemp(prefix="compiler-parity-", dir=BUILD))
    print("Results", results, flush=True)
    # Outside the share: a disk the guest can write gets no key that lasts a boot.
    with tempfile.TemporaryDirectory(prefix="cc-profile-") as tmp:
        profile = Path(tmp)
        env = dict(os.environ, GARDEN_PROFILE=str(profile))
        image = BUILD / "initramfs.cpio"
        disk = profile / "disk.img"
        with disk.open("xb") as f:
            f.truncate(2 << 30)
        tree = profile / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))

        def cli(op, *args):
            r = subprocess.run([BUILD / "garden", op, "-n", name, *args], env=env, cwd=ROOT,
                               capture_output=True, text=True, timeout=180)
            if r.returncode:
                raise RuntimeError(f"{op} {args}: {r.stderr} {r.stdout}")
            return r.stdout.strip()

        def export(program):
            return Path(cli("src", "build", program).splitlines()[-1]).read_bytes()

        line = ("console=hvc0 share=garden driver_async_probe=virtio-pci "
                "gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin")
        for boot in ("cold", "reboot"):
            console = results / (boot + ".log")
            with console.open("wb") as output:
                vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", image, line, "2048",
                                       "4", f"share={ROOT}", "disk=" + str(disk), "agent=" + str(socket)],
                                      env=env, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
                try:
                    until = time.monotonic() + 30
                    while time.monotonic() < until and vm.poll() is None:
                        if socket.exists():
                            try:
                                cli("ping")
                                break
                            except RuntimeError:
                                pass
                        time.sleep(.1)
                    else:
                        raise RuntimeError(f"boot failed: {console}")
                    if boot == "cold":
                        cli("src", "import", tree)
                    for program, binary in CASES.items():
                        if boot == "cold":
                            offset = console.stat().st_size
                            started = time.monotonic()
                            data = export(program)
                            elapsed = time.monotonic() - started
                            if data != binary.read_bytes():
                                (results / (program + ".bin")).write_bytes(data)
                                raise RuntimeError(f"{program}: the guest's binary is not make's")
                            wait(lambda: app_jobs(console.read_bytes()[offset:].decode(errors="replace")) == 1,
                                 f"{program}'s job on the console")
                            log = console.read_bytes()[offset:].decode(errors="replace")
                            assert app_jobs(log) == 1 and "native: checking frozen application" in log, log
                            assert re.search(r"native: build " + data[-132:-100].hex() + r" [0-9a-f]{64}", log), log
                            print(program, "same bytes", len(data), hashlib.sha256(data).hexdigest(),
                                  f"{elapsed:.2f}s", flush=True)
                        offset = console.stat().st_size
                        if export(program) != binary.read_bytes():
                            raise RuntimeError(f"{boot}: {program} cached export differs")
                        assert app_jobs(console.read_bytes()[offset:].decode(errors="replace")) == 0
                    _, code = re.findall(r"[0-9a-f]{64}", cli("src", "hash", "main", "tests.hello.main"))
                    labels = ("first-start", "warm-start") if boot == "cold" else ("persistent",)
                    for label in labels:
                        offset = console.stat().st_size
                        if "exited with 0" not in cli("start", "-w", "100", code, label):
                            raise RuntimeError(label)
                        program_output(console, offset, label)
                    log = console.read_text(errors="replace")
                    assert app_jobs(log) == (len(CASES) if boot == "cold" else 0), log
                    for marker in ("hello from cell", "sync: 1000000 ops", "batched: 1000000 ops"):
                        assert log.count(marker) == len(labels), log
                    print(boot, "cached exports and starts: zero compiler jobs", flush=True)
                    cli("halt")
                    if vm.wait(timeout=15):
                        raise RuntimeError(f"VM failed: {console}")
                finally:
                    if vm.poll() is None:
                        vm.kill()
                        vm.wait()
                    socket.unlink(missing_ok=True)


if __name__ == "__main__":
    exercise()
