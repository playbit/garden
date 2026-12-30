"""Compare guest-built Hello and Home with the pinned Mac helper. Run gmake test-compiler-parity."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile
import time

from compiler_checks import app_jobs, check_program
from desktop.recovery import program_output, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CASES = {"hello": "tests.hello.main", "home": "sys.home.main"}


def build_references(directory, helper, objects):
    # The helper's baked include paths are relative to its working directory.
    (directory / "cell").symlink_to(ROOT / "cell")
    includes = directory / "lib"
    includes.mkdir()
    (includes / "clang").symlink_to(helper.parent / "lib/clang")
    for header in (ROOT / "lib").glob("*.h"):
        (includes / header.name).symlink_to(header)
    for case, program in CASES.items():
        source = directory / (case + ".c")
        obj = source.with_suffix(".o")
        with source.open("wb") as f:
            subprocess.run([BUILD / "lang", "build", ROOT / "src", program],
                           cwd=ROOT, stdout=f, check=True)
        subprocess.run([helper, "cc", "-c", source, "-o", obj], cwd=directory, env={}, check=True)
        subprocess.run([helper, "link", *objects, obj, "-o", source.with_suffix(".bin")],
                       cwd=helper.parent, env={}, check=True)


def exercise(helper, objects):
    name = "cc" + secrets.token_hex(4)
    socket = BUILD / (name + ".sock")
    results = Path(tempfile.mkdtemp(prefix="compiler-parity-", dir=BUILD))
    print("Results", results, flush=True)
    references = results / "mac"
    references.mkdir()
    build_references(references, helper, objects)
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
                    for case, program in CASES.items():
                        binary = results / (case + ".bin")
                        if boot == "cold":
                            offset = console.stat().st_size
                            started = time.monotonic()
                            data = export(program)
                            elapsed = time.monotonic() - started
                            binary.write_bytes(data)
                            check_program(data, (references / binary.name).read_bytes())
                            wait(lambda: app_jobs(console.read_bytes()[offset:].decode(errors="replace")) == 1,
                                 f"{program}'s job on the console")
                            log = console.read_bytes()[offset:].decode(errors="replace")
                            assert app_jobs(log) == 1 and "native: checking frozen application" in log, log
                            assert re.search(r"native: build " + data[-132:-100].hex() + r" [0-9a-f]{64}", log), log
                            print(program, "matching interface", len(data), hashlib.sha256(data).hexdigest(),
                                  f"{elapsed:.2f}s", flush=True)
                        offset = console.stat().st_size
                        if export(program) != binary.read_bytes():
                            raise RuntimeError(f"{boot}: {program} cached export differs")
                        assert app_jobs(console.read_bytes()[offset:].decode(errors="replace")) == 0
                    _, code = re.findall(r"[0-9a-f]{64}", cli("src", "hash", "main", CASES["hello"]))
                    labels = ("first-start", "warm-start") if boot == "cold" else ("persistent",)
                    for label in labels:
                        offset = console.stat().st_size
                        if "exited with 0" not in cli("start", "-w", "100", code, label):
                            raise RuntimeError(label)
                        program_output(console, offset, label)
                    # Run the Mac helper's Hello on the same guest as the native one.
                    if boot == "cold":
                        offset = console.stat().st_size
                        hello = references / "hello.bin"
                        if "exited with 0" not in cli("load", "-w", "100", hello):
                            raise RuntimeError("Mac reference failed")
                        program_output(console, offset, f"/garden/{hello.relative_to(ROOT)}")
                    log = console.read_text(errors="replace")
                    assert app_jobs(log) == (len(CASES) if boot == "cold" else 0), log
                    for marker in ("hello from cell", "sync: 1000000 ops", "batched: 1000000 ops"):
                        assert log.count(marker) == len(labels) + int(boot == "cold"), log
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
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("helper", type=Path)
    p.add_argument("objects", nargs="+", type=Path)
    args = p.parse_args()
    exercise(args.helper.resolve(), [path.resolve() for path in args.objects])
