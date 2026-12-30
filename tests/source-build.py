"""Exercise build admission and backend failure through garden src on disposable boots."""
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def exercise(directory, case):
    name = f"g2test{os.getpid()}"
    socket = Path("_build", name + ".sock").resolve()
    line = "console=hvc0 share=garden driver_async_probe=virtio-pci "
    if case == "unavailable":
        line += "loglevel=4 "  # outside the runner's trusted boot profile
    line += "gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin"
    with tempfile.TemporaryFile() as log:
        # The VM size every boot uses (run.sh, the CLI, Garden.app): an explicit build must fit
        # the source cell's share at that size.
        vm = subprocess.Popen(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", line,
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
            if case == "native":
                runtime = directory / "src/sys/runtime.g"
                original = runtime.read_text()
                runtime.write_text(original.replace("src[i]", "src[i + 1]"))
                cli("src", "import", directory / "src").check_returncode()
                refused = cli("src", "runtime")
                assert refused.returncode == 2 and not refused.stdout, refused
                assert "source: unsupported runtime arithmetic" in refused.stderr, refused
                runtime.write_text(original)
                cli("src", "import", directory / "src").check_returncode()
                cli("src", "runtime").check_returncode()
            hello = cli("src", "build", "tests.hello.main")
            if case == "native":
                hello.check_returncode()
            else:
                assert hello.returncode == 2 and not hello.stdout, hello
                assert "build port unavailable" in hello.stderr, hello.stderr
            cli("halt").check_returncode()
            assert vm.wait(timeout=10) == 0
            log.seek(0)
            output = log.read()
            assert b"cc-service: build " not in output
            assert output.count(b"native: build ") == int(case == "native")
            assert output.count(b"native: runtime") == (2 if case == "native" else 0)
        except Exception:
            log.seek(0)
            print(log.read().decode(), flush=True)
            raise
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="_build") as tmp:
        directory = Path(tmp).resolve()
        with (directory / "disk").open("wb") as disk:
            disk.truncate(16 << 30)
        shutil.copytree("src", directory / "src", ignore=shutil.ignore_patterns(".base"))
        for case in ("native", "unavailable"):
            exercise(directory, case)
        print("Native compiler: diagnostic, retry and unavailable compiler")
