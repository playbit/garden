"""Exercise build admission and backend failure through garden src on disposable boots."""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def exercise(directory, runner, image, case):
    name = f"g2test{os.getpid()}"
    socket = Path("_build", name + ".sock").resolve()
    line = "console=hvc0 share=garden driver_async_probe=virtio-pci "
    if case == "unavailable":
        line += "loglevel=4 "  # outside the runner's trusted boot profile
    line += "gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin"
    with tempfile.TemporaryFile() as log:
        # The VM size every boot uses (run.sh, the CLI, Garden.app): an explicit build must fit
        # the source cell's share at that size.
        vm = subprocess.Popen([runner, "_build/linux/Image", image, line,
                               "2048", "4", "share=.", "disk=" + str(directory / "disk"), "agent=" + str(socket)],
                              stdout=log, stderr=subprocess.STDOUT)

        def cli(op, *args):
            return subprocess.run(["_build/garden", op, "-n", name, *args], capture_output=True,
                                  text=True, timeout=70)

        try:
            until = time.monotonic() + 20
            while not socket.exists() or cli("ping").returncode:
                if vm.poll() is not None or time.monotonic() >= until:
                    log.seek(0)
                    raise RuntimeError(log.read().decode())
                time.sleep(0.05)
            if case == "diagnostic":
                cli("src", "import", directory / "src").check_returncode()
            elif case == "native":
                runtime = directory / "src/sys/runtime.g"
                original = runtime.read_text()
                runtime.write_text(original.replace("src[i]", "src[i + 1]"))
                cli("src", "import", directory / "src").check_returncode()
                refused = cli("src", "runtime")
                assert refused.returncode == 2 and not refused.stdout, refused
                assert "stage 1 status 1" in refused.stderr, refused
                assert "unsupported runtime arithmetic" in refused.stderr, refused
                runtime.write_text(original)
                cli("src", "import", directory / "src").check_returncode()
                cli("src", "runtime").check_returncode()
            hello = cli("src", "build", "tests.hello.main")
            if case == "native":
                hello.check_returncode()
            else:
                assert hello.returncode == 2 and not hello.stdout, hello
            if case == "unavailable":
                assert "build port unavailable" in hello.stderr, hello.stderr
            elif case == "boundary":
                assert "stage 1 status 1" in hello.stderr and "file not found" in hello.stderr, hello.stderr
            elif case == "diagnostic":
                assert "stage 1 status 1 (diagnostic truncated)" in hello.stderr, hello.stderr[:300]
                assert "G2 diagnostic" in hello.stderr and len(hello.stderr.encode()) < 8400
                clicker = cli("src", "build", "tests.clicker.main")
                assert clicker.returncode == 0, clicker.stderr
            cli("halt").check_returncode()
            assert vm.wait(timeout=10) == 0
            log.seek(0)
            output = log.read()
            if case in ("native", "unavailable"):
                assert b"cc-service: build " not in output
                assert output.count(b"native: build ") == int(case == "native")
                assert output.count(b"native: runtime") == (2 if case == "native" else 0)
            else:
                assert b"native: " not in output
                jobs = 2 if case == "diagnostic" else 1
                assert output.count(b"cc-service: build ") == jobs
                # The pinned worker can carry an older deadline than its header.
                defines = subprocess.check_output(["xcrun", "clang", "-E", "-dM", "cell/build.h"])
                seconds = re.search(rb"^#define BUILD_SECONDS (\d+)$", defines, re.M)[1]
                assert output.count(b"limit=" + seconds + b"s") == jobs
                phases = re.findall(rb"cc-service: (cc|link) pid=(\d+)", output)
                assert [kind for kind, _ in phases] == [b"cc"] + [b"cc", b"link"] * (jobs - 1)
                assert len({pid for _, pid in phases}) == len(phases)
        except Exception:
            log.seek(0)
            print(log.read().decode(), flush=True)
            raise
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)


def llvm(directory):
    sys.path.insert(0, "tests/compiler")
    import source

    subprocess.run([*source.MAKE, "guest-llvm"], check=True)
    with source.private_build() as build:
        source.image(build, source.MAC, "llvm")
        image = build / "initramfs.cpio"
        header = directory / "obj.h"
        outside = directory / "outside.h"
        outside.write_text("#error worker read outside its SDK\n")
        manifest = (build / "image.list").read_text()
        for case in ("diagnostic", "boundary"):
            extra = ('#define f_report _Pragma("GCC error \\"G2 diagnostic ' + 'x' * 9000 +
                     '\\"") f_report\n' if case == "diagnostic" else '#include "/outside.h"\n')
            header.write_text(Path("cell/obj.h").read_text() + "\n" + extra)
            # Each fixture has its own verified image and SDK identity.
            sdk = directory / "sdk"
            sdk.write_bytes(hashlib.sha256(Path("_build/llvm-files.digest").read_bytes()
                                           + header.read_bytes()).digest())
            listing = directory / "fixture.list"
            listing.write_text(manifest.replace("/cc/cell/obj.h cell/obj.h ", f"/cc/cell/obj.h {header} ")
                               .replace("/cc-sdk _build/llvm-files.digest ", f"/cc-sdk {sdk} ")
                               + f"\nfile /outside.h {outside} 0444 0 0\n")
            with image.open("wb") as f:
                subprocess.run(["_build/linux/gen_init_cpio", listing], stdout=f, check=True)
            source.sign(build)
            exercise(directory, build / "vzrun", image, case)
        print("LLVM control: bounded diagnostic, retry and guest filesystem boundary")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--llvm", action="store_true", help="exercise the separate LLVM worker and SDK")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="_build") as tmp:
        directory = Path(tmp).resolve()
        with (directory / "disk").open("wb") as disk:
            disk.truncate(16 << 30)
        shutil.copytree("src", directory / "src", ignore=shutil.ignore_patterns(".base"))
        if args.llvm:
            llvm(directory)
        else:
            for case in ("native", "unavailable"):
                exercise(directory, "_build/vzrun", "_build/initramfs.cpio", case)
            print("Native compiler: diagnostic, retry and unavailable compiler")
