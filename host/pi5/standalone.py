"""Run under Raspberry Pi OS after staging the four persistent KMS trial files."""
import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

boot = Path("/boot/firmware")
slot = boot / "garden"
config = boot / "config.txt"
trial = boot / "tryboot.txt"
original = slot / "pi-os.txt"
saved_trial = slot / "tryboot.txt"
candidate = slot / "standalone.txt"
assets = ("garden8.img", "garden.cpio", "garden.txt")
marker = 71  # G. See Raspberry Pi config.txt, boot_arg1 and set_reboot_arg1.
dt = Path("/proc/device-tree/chosen/bootloader")


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def publish(path, data):
    # No firmware file refers to the new image until all its bytes are synced.
    with tempfile.NamedTemporaryFile(dir=boot, delete=False) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)
    os.sync()
    require(path.read_bytes() == data, f"Readback failed for {path}")


def firmware(base, garden):
    # Keep Pi OS settings verbatim. Reuse the existing KMS overlay.
    lines = [line.strip() for line in base.decode().splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    require(lines.count("dtoverlay=vc4-kms-v3d") == 1 and "arm_64bit=1" in lines
            and not any(s.startswith(("include ", "kernel=", "cmdline=", "initramfs ",
                                      "set_reboot_", "[boot_", "os_prefix=", "kernel_watchdog_"))
                        for s in lines), "Expected stock 64-bit Pi OS config.txt")
    # A filter or include here could silently disable the recovery branch.
    require(garden == [
        "arm_64bit=1", "enable_uart=1", "dtparam=cooling_fan=on",
        "kernel=garden8.img", "cmdline=garden.txt", "initramfs garden.cpio followkernel",
        "max_framebuffers=0", "display_auto_detect=0", "disable_fw_kms_setup=1",
        "dtoverlay=vc4-kms-v3d",
        "dtoverlay=vc4-kms-dsi-ili9881-7inch,invx,swapxy",
    ], "Expected the KMS tryboot.txt from linux/build.sh")
    extra = [s for s in garden if s not in lines]
    block = "\n".join(extra).replace("=garden8.img", "=garden/garden8.img")
    block = block.replace("=garden.txt", "=garden/garden.txt")
    block = block.replace("initramfs garden.cpio ", "initramfs garden/garden.cpio ")
    return base + f"""
# Garden Pi 5. Restore garden/pi-os.txt as config.txt for permanent recovery.
[all]
[boot_arg1={marker}]
set_reboot_arg1=0
[all]
[boot_arg1=0]
set_reboot_arg1={marker}
kernel_watchdog_timeout=15
auto_initramfs=0
{block}
[all]
""".encode()


def standalone_command(line):
    # With no binary list, Bedrock starts the desktop selected in the
    # store. Its compiler key stays beside the store on ext4.
    require(len(line.splitlines()) == 1, "Expected one kernel command line")
    words, sep, programs = line.partition(" -- ")
    args = words.split()
    stores = [s for s in args if s.startswith("store=")]
    require("--" not in args and "panel=2" in args and "buildworker=1" in args,
            "Expected a KMS desktop")
    if stores == ["store=/sd/garden-dev/store"] and not sep:
        # Explicit trials and Bedrock's internal handoff bypass automatic selection.
        require('"' not in line and not any(s.startswith(("system=", "slot=", "restart=")) for s in args),
                "Expected an automatic installed desktop boot")
        directory = Path("/garden-dev")
        st = directory.lstat()
        require(st.st_mode == stat.S_IFDIR | 0o700 and st.st_uid == st.st_gid == 0,
                "Expected a private installed profile")
        key = (directory / "build-cache.key").lstat()
        require(key.st_mode == stat.S_IFREG | 0o600 and key.st_uid == key.st_gid == 0
                and key.st_size == 32 and key.st_nlink == 1 and key.st_blocks >= 1,
                "Expected the installed compiler key")
        store = directory / "store"
    else:
        require(stores == ["store=/sd/garden.store"] and programs.strip(),
                "Build pi5-kms with PI5_STORE=installed or PI5_STORE=1")
        store = Path("/garden.store")
    st = store.lstat()
    require(st.st_mode == stat.S_IFREG | 0o600 and st.st_uid == st.st_gid == 0
            and st.st_nlink == 1 and st.st_size == 1 << 30 and st.st_blocks >= 1 << 21,
            f"Provision {store} first")
    if "pi5debug=1" in args or "watchdog.open_timeout=0" in args:
        return line
    # Without the paired helper Linux keeps servicing the firmware watchdog.
    return words.rstrip() + " watchdog.open_timeout=0" + sep + programs.rstrip() + "\n"


def stage():
    require(not slot.exists(), "A Garden installation already exists")
    line = (boot / "garden.txt").read_text()
    command = standalone_command(line)
    data = firmware(config.read_bytes(), trial.read_text().splitlines())
    size = sum((boot / name).stat().st_size for name in assets)
    require(shutil.disk_usage(boot).free > size + (1 << 20), "Insufficient free space for Garden")
    slot.mkdir()
    shutil.copyfile(config, original)
    shutil.copyfile(trial, saved_trial)
    for name in assets:
        shutil.copyfile(boot / name, slot / name)
        require(digest(boot / name) == digest(slot / name), f"Copy failed for {name}")
    if command != line:
        (slot / "garden.txt").write_text(command)
    candidate.write_bytes(data)
    files = [original, saved_trial, candidate, *[slot / name for name in assets]]
    (slot / "checksums").write_text("".join(f"{digest(p)}  {p.name}\n" for p in files))
    os.sync()
    require(config.read_bytes() == original.read_bytes() and trial.read_bytes() == saved_trial.read_bytes(),
            "Boot settings changed during staging")
    publish(trial, data)
    print("Pi OS remains the default. Test once with sudo reboot '0 tryboot'.")


def switch(enable):
    # Recovery must still work if the kernel or initramfs was damaged.
    files = [original, saved_trial, candidate]
    if enable:
        files.extend(slot / name for name in assets)
    checks = (slot / "checksums").read_text().splitlines()
    for path in files:
        require(f"{digest(path)}  {path.name}" in checks, f"Checksum failed for {path}")
    old, new = original.read_bytes(), candidate.read_bytes()
    saved = saved_trial.read_bytes()
    development = saved.rstrip(b"\n") + f"\nset_reboot_arg1={marker}\n".encode()
    if enable:
        require(config.read_bytes() == old and trial.read_bytes() in (new, development),
                "Unexpected boot settings. Refusing to enable.")
        line = (slot / "garden.txt").read_text()
        require(standalone_command(line) == line, "Expected a standalone watchdog setting")
        # First tryboot runs Garden. A second uses the marker from
        # Garden's reboot to exercise the Pi OS side of the same file.
        require((dt / "arg1").read_bytes() == marker.to_bytes(4, "big")
                and (dt / "tryboot").read_bytes() == (1).to_bytes(4, "big"),
                "Run the recovery trial with sudo reboot '0 tryboot' first")
        # A later development trial should still return to Pi OS.
        publish(trial, development)
        publish(config, new)
    else:
        require(config.read_bytes() in (new, old), "config.txt changed. Check garden/pi-os.txt manually.")
        publish(config, old)
        if trial.exists() and trial.read_bytes() in (new, development):
            publish(trial, saved)
    print("Next boot:", "Garden" if enable else "Pi OS")


if __name__ == "__main__":
    require(os.geteuid() == 0 and boot.is_mount() and not (boot / "autoboot.txt").exists()
            and Path("/proc/device-tree/model").read_bytes().startswith(b"Raspberry Pi 5 Model B"),
            "Run as root on a Pi 5 with the regular Pi OS firmware partition")
    require(len(sys.argv) == 2 and sys.argv[1] in ("stage", "enable", "restore"),
            "Expected stage, enable or restore")
    if sys.argv[1] == "stage":
        require(subprocess.check_output(["findmnt", "-no", "SOURCE,FSTYPE", "/"]).split()
                == [b"/dev/mmcblk0p2", b"ext4"], "Expected the Pi OS root on /dev/mmcblk0p2")
        stage()
    else:
        switch(sys.argv[1] == "enable")
