"""Compile one private copy as Garden's build does. Run the observer twice."""
from pathlib import Path
import subprocess
import sys
import tempfile


def build(tree, entry, dest):
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", dest, "--inputs", "_build/native",
                    "--tree", tree, entry + "=app.bin"], check=True)
    binary = dest / "app.bin"
    print(entry, binary, binary.stat().st_size, "bytes", flush=True)
    return binary


def selection(binary, index=0):
    command = [sys.executable, "tools/selection.py", str(index), binary]
    if "sys.home.checked.worker" in binary.with_suffix(".deps").read_text():
        worker = binary.parent.parent / "worker/app.bin"
        command.extend(["--bind", f"sys.home.checked.worker={worker}"])
    return subprocess.check_output(command, text=True).strip()


def observe(binary):
    with tempfile.TemporaryDirectory(dir="_build") as tmp:
        disk = Path(tmp) / "fresh.img"
        with disk.open("xb") as f:
            f.truncate(256 << 20)
        for ids in ("fsids=1000-1999", ""):
            boot = (f"console=hvc0 share=garden driver_async_probe=virtio-pci {ids} fs=0 fsclient=1 first=2 {selection(binary, 1)} "
                    f"-- /garden/_build/apps/fs.g.bin /garden/{binary} /garden/_build/apps/init.bin")
            log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
                                           boot, "2048", "4", f"share={Path.cwd()}", f"disk={disk}",
                                           "timeout=60"], text=True)
            print(log)
            assert "observe: ok" in log and ": fault:" not in log
