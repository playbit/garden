"""Boot only what a selected root needs: a batch compiler, a bare G test and a managed worker.

Run after gmake and gmake native-seed. Each image holds Bedrock, the cell launcher and the
programs its line names. No root gets a share, a build manifest, Source or an installation key.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
SEED = BUILD / "native/seed"
FOUNDATION = """dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
file /init _build/bedrock 0755 0 0
file /cell _build/cell-launcher 0755 0 0
"""


def image(path, programs):
    rows = path.with_suffix(".list")
    rows.write_text(FOUNDATION + "".join(f"file /{name} {file} 0644 0 0\n" for name, file in programs.items()))
    with path.open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", rows], cwd=ROOT, check=True, stdout=out)
    print(path.stem, "initramfs bytes", path.stat().st_size, flush=True)
    return path


def vm(tmp, ramdisk, line, *more):
    disk = ramdisk.with_suffix(".img")
    with disk.open("xb") as f:
        f.truncate(256 << 20)
    # This runner's bundle has no image manifest, as on a host that is not a Mac.
    return [SEED / "vzrun", BUILD / "linux/Image", ramdisk, "console=hvc0 " + line, "256", "1", f"disk={disk}", *more]


def check(log):
    for word in ("init has the installation", "mounted share", "native: ", "desktop", ": fault:"):
        assert word not in log, (word, log[-2000:])


def main():
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="roots") as name:
        tmp = Path(name).resolve()
        env = dict(os.environ, GARDEN_PROFILE=str(tmp))
        assert re.findall(r"^file (\S+)", (SEED / "image.list").read_text(), re.M) == ["/init", "/cell", "/batch", "/first"]
        subprocess.run(["python3", "tools/native-build.py", "--jobs", "1", "--tree", "src", "--out", tmp / "out",
                        "tests.hello.main"], cwd=ROOT, env=env, check=True)
        hello, = (tmp / "out").rglob("*.bin")

        log = subprocess.run(vm(tmp, image(tmp / "bare.cpio", {"hello": hello}), "-- /hello", "timeout=60"),
                             cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True).stdout
        assert "hello from" in log and "bedrock: cell 0: exit 0" in log, log[-2000:]
        check(log)

        ramdisk = image(tmp / "worker.cpio", {"gateway": BUILD / "apps/gateway.g.bin", "first": BUILD / "apps/init.bin"})
        sock = BUILD / (tmp.name + ".sock")  # where the CLI looks for an instance of this name
        with (tmp / "console").open("w+") as console:
            p = subprocess.Popen(vm(tmp, ramdisk, "gateway=0 first=1 -- /gateway /first", f"agent={sock}", "timeout=60"),
                                 cwd=ROOT, env=env, stdout=console, stderr=subprocess.STDOUT)
            try:
                def garden(*args, ok=True):
                    r = subprocess.run([BUILD / "garden", args[0], "-n", tmp.name, "-w", "20", *args[1:]], cwd=ROOT, env=env,
                                       text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
                    assert (r.returncode == 0) == ok, (args, r.stdout, (tmp / "console").read_text()[-2000:])
                    return r.stdout
                until = time.monotonic() + 30
                while not sock.exists() and p.poll() is None and time.monotonic() < until:
                    time.sleep(.05)
                binary = re.search(r"\b[0-9a-f]{64}\b", garden("push", str(hello)))[0]
                assert "exited with 0" in garden("start", binary, "hello")
                cells = garden("cells")
                assert "gateway" in cells and "source" not in cells and "home" not in cells, cells
                garden("src", "log", "main", ok=False)  # there is no Source to ask
            finally:
                p.kill()
                p.wait()
                sock.unlink(missing_ok=True)
        check((tmp / "console").read_text())
        assert not list(tmp.rglob("build-cache.key"))
    print("batch compiler, bare test and managed worker ran on their own")


if __name__ == "__main__":
    main()
