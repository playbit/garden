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
    # A normal Mac build gets /cc-service from the pinned guest archive.
    # Changing the header alone would leave its old deadline in the image.
    defines = subprocess.check_output(["xcrun", "clang", "-E", "-dM", "cell/build.h"],
                                      cwd=ROOT, text=True)
    seconds = re.search(r"^#define BUILD_SECONDS (\d+)$", defines, re.M)[1]
    name = "cc" + secrets.token_hex(4)
    socket = BUILD / (name + ".sock")
    results = Path(tempfile.mkdtemp(prefix="compiler-parity-", dir=BUILD))
    print("Results", results, flush=True)
    references = results / "mac"
    references.mkdir()
    build_references(references, helper, objects)
    with tempfile.TemporaryDirectory(prefix="cc-profile-", dir=results) as tmp:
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

        line = ("console=hvc0 driver_async_probe=virtio-pci "
                "gateway=0 source=1 first=2 -- /apps/gateway.g.bin /apps/source.bin /apps/init.bin")
        for boot in ("cold", "reboot"):
            console = results / (boot + ".log")
            with console.open("wb") as log:
                vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", image, line, "2048",
                                       "4", "disk=" + str(disk), "agent=" + str(socket)],
                                      env=env, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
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
                    def jobs():
                        return console.read_text(errors="replace").count("cc-service: build ")
                    if boot == "cold":
                        cli("src", "import", tree)
                        for case, program in CASES.items():
                            before = jobs()
                            started = time.monotonic()
                            out = Path(cli("src", "build", program).splitlines()[-1])
                            elapsed = time.monotonic() - started
                            data = out.read_bytes()
                            binary = results / (case + ".bin")
                            binary.write_bytes(data)
                            reference = references / binary.name
                            if data != reference.read_bytes():
                                raise RuntimeError(f"{binary} differs from {reference}")
                            if jobs() != before + 1:
                                raise RuntimeError(f"{program}: expected one guest build; see {console}")
                            if f"limit={seconds}s" not in console.read_text():
                                raise RuntimeError(f"expected {seconds}s worker limit, check deps/llvm/guest-package")
                            print(program, "MATCH", len(data), hashlib.sha256(data).hexdigest(), f"{elapsed:.2f}s", flush=True)
                        phases = re.findall(r"cc-service: (cc|link) pid=(\d+) status=0", console.read_text())
                        if ([kind for kind, _ in phases] != ["cc", "link"] * len(CASES)
                                or len({pid for _, pid in phases}) != len(phases)):
                            raise RuntimeError(f"expected fresh compiler and linker processes, got {phases}")
                        _, code = re.findall(r"[0-9a-f]{64}", cli("src", "hash", "main", CASES["hello"]))
                        for label, expected in (("first-start", 0), ("warm-start", 0)):
                            before = jobs()
                            if "exited with 0" not in cli("start", "-w", "100", code, label):
                                raise RuntimeError(label)
                            count = jobs() - before
                            if count != expected:
                                raise RuntimeError(f"{label}: expected {expected} build(s), observed {count}")
                            print(label, "new worker jobs", count, flush=True)
                    else:
                        out = Path(cli("src", "build", CASES["hello"]).splitlines()[-1])
                        if out.read_bytes() != (results / "hello.bin").read_bytes() or jobs():
                            raise RuntimeError("cached export after reboot")
                        if "exited with 0" not in cli("start", "-w", "100", code, "persistent"):
                            raise RuntimeError("cached start")
                        if jobs():
                            raise RuntimeError("rebuilt on reboot")
                        print("persistent start after reboot: zero compiler jobs", flush=True)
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
