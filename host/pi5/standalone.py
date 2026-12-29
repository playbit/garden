"""Run under Raspberry Pi OS after staging the four persistent KMS trial files."""
import gzip
import hashlib
import json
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
    result = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            result.update(chunk)
    return result.hexdigest()


def publish(path, data):
    # Stage on the destination filesystem and sync before making the name visible.
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)
    os.sync()
    require(path.read_bytes() == data, f"Readback failed for {path}")


def check_trial(garden):
    # A filter or include here could silently disable the recovery branch.
    require(garden == [
        "arm_64bit=1", "enable_uart=1", "dtparam=cooling_fan=on",
        "kernel=garden8.img", "cmdline=garden.txt", "initramfs garden.cpio followkernel",
        "max_framebuffers=0", "display_auto_detect=0", "disable_fw_kms_setup=1",
        "dtoverlay=vc4-kms-v3d",
        "dtoverlay=vc4-kms-dsi-ili9881-7inch,invx,swapxy",
    ], "Expected the KMS tryboot.txt from linux/build.sh")


def garden_block(base, garden, bank, incoming, outgoing, testing=False):
    # Keep Pi OS settings verbatim. Reuse the existing KMS overlay.
    lines = [line.strip() for line in base.decode().splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    require(lines.count("dtoverlay=vc4-kms-v3d") == 1 and "arm_64bit=1" in lines
            and not any(s.startswith(("include ", "kernel=", "cmdline=", "initramfs ",
                                      "set_reboot_", "[boot_", "os_prefix=", "kernel_watchdog_"))
                        for s in lines), "Expected stock 64-bit Pi OS config.txt")
    check_trial(garden)
    extra = [s for s in garden if s not in lines]
    # Pi OS probes both camera ports. The selector and the Garden kernel
    # it starts use the explicit DSI overlay and have no camera driver.
    if bank == selector.name:
        extra.append("camera_auto_detect=0")
    block = "\n".join(extra).replace("=garden8.img", f"={bank}/garden8.img")
    block = block.replace("=garden.txt", f"={bank}/garden.txt")
    block = block.replace("initramfs garden.cpio ", f"initramfs {bank}/garden.cpio ")
    if testing:
        block = block.replace("/garden.txt", "/trial.txt")
    return f"""[boot_arg1={incoming}]
set_reboot_arg1={outgoing}
kernel_watchdog_timeout=15
auto_initramfs=0
{block}
[all]
""".encode()


def firmware(base, garden, bank="garden"):
    return base + f"""
# Garden Pi 5. Restore garden/pi-os.txt as config.txt for permanent recovery.
[all]
[boot_arg1={marker}]
set_reboot_arg1=0
[all]
""".encode() + garden_block(base, garden, bank, 0, marker)


def installation_word(args, saved, new):
    # A new image names its key's source once. A bank installed before
    # cachekey= has the earlier word, and must still pass as a way back.
    words = [a for a in args if a.startswith(("cachekey=", "buildworker="))]
    require(words == ["cachekey=saved" if saved else "cachekey=new"]
            or not new and words == ["buildworker=1"], "Expected a verified installation")


def standalone_command(line, directory=Path("/garden-dev"), new=False):
    # With no binary list, Bedrock starts the desktop selected in the
    # store. The installation key stays beside the store on ext4.
    require(len(line.splitlines()) == 1, "Expected one kernel command line")
    words, sep, programs = line.partition(" -- ")
    args = words.split()
    stores = [s for s in args if s.startswith("store=")]
    require("--" not in args and "panel=2" in args, "Expected a KMS desktop")
    persistent = stores == [f"store=/sd{directory}/store"] and not sep
    installation_word(args, persistent, new)
    if persistent:
        # Explicit trials and Bedrock's internal handoff bypass automatic selection.
        require('"' not in line and not any(s.startswith(("system=", "slot=", "restart=")) for s in args),
                "Expected an automatic installed desktop boot")
        st = directory.lstat()
        require(st.st_mode == stat.S_IFDIR | 0o700 and st.st_uid == st.st_gid == 0,
                "Expected a private installed profile")
        key = (directory / "build-cache.key").lstat()
        require(key.st_mode == stat.S_IFREG | 0o600 and key.st_uid == key.st_gid == 0
                and key.st_size == 32 and key.st_nlink == 1 and key.st_blocks >= 1,
                "Expected the installation key")
        store = directory / "store"
    else:
        require(directory == Path("/garden-dev") and stores == ["store=/sd/garden.store"] and programs.strip(),
                "Build pi5-kms with PI5_STORE=installed or PI5_STORE=1")
        store = Path("/garden.store")
    size = (1 << 30) + (8192 if directory == shared else 0)
    st = store.lstat()
    require(st.st_mode == stat.S_IFREG | 0o600 and st.st_uid == st.st_gid == 0
            and st.st_nlink == 1 and st.st_size == size and st.st_blocks >= size // 512,
            f"Provision {store} first")
    if "pi5debug=1" in args or "watchdog.open_timeout=0" in args:
        return line
    # Without the paired helper Linux keeps servicing the firmware watchdog.
    return words.rstrip() + " watchdog.open_timeout=0" + sep + programs.rstrip() + "\n"


def stage():
    require(not slot.exists(), "A Garden installation already exists")
    line = (boot / "garden.txt").read_text()
    command = standalone_command(line, new=True)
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


def check_saved(include_assets):
    files = [original, saved_trial, candidate]
    if include_assets:
        files.extend(slot / name for name in assets)
    checks = (slot / "checksums").read_text().splitlines()
    for path in files:
        require(f"{digest(path)}  {path.name}" in checks, f"Checksum failed for {path}")


def switch(enable):
    # Recovery must still work if the kernel or initramfs was damaged.
    check_saved(enable)
    old, new = original.read_bytes(), candidate.read_bytes()
    saved = saved_trial.read_bytes()
    development = development_trial()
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
        # Recovery from B must not need anything from B, even its receipt.
        other = firmware(old, saved.decode().splitlines(), bank.name)
        require(config.read_bytes() in (old, other, *defaults(), *(guarded(i) for i in images)),
                "config.txt changed. Check garden/pi-os.txt manually.")
        publish(config, old)
        known = (new, development, other, recovery(), once(selector, None),
                 *(once(i, active) for i in images for active in (False, True)))
        if trial.exists() and trial.read_bytes() in known:
            publish(trial, saved)
    print("Next boot:", "Garden" if enable else "Pi OS")


# Only one candidate. Keep the original firmware, profile and recovery
# settings intact, even after a successful trial.
a = Path("/garden-dev")
b = Path("/garden-dev-b")
bank = boot / "garden-b"
proposed = bank / "standalone.txt"
receipt = b / "upgrade.json"


def development_trial():
    return saved_trial.read_bytes().rstrip(b"\n") + f"\nset_reboot_arg1={marker}\n".encode()


def check_original():
    check_saved(True)
    require(candidate.read_bytes() == firmware(original.read_bytes(), saved_trial.read_text().splitlines()),
            "Unexpected standalone configuration")
    command = (slot / "garden.txt").read_text()
    require("store=/sd/garden-dev/store" in command.split() and standalone_command(command) == command,
            "Expected an installed editable desktop")


def unoccupied():
    require(not os.path.lexists(bank) and not os.path.lexists(b), "Candidate already exists")
    require(config.read_bytes() == candidate.read_bytes() and trial.read_bytes() == development_trial(),
            "Unexpected default or pending trial")
    require(shutil.disk_usage("/").free > 2 << 30, "Need 2 GiB free for an upgrade")


def snapshot(directory):
    # Only over the trusted SSH connection. No archive paths or file modes
    # cross the wire. The profile key never enters the firmware directory.
    with gzip.GzipFile(fileobj=sys.stdout.buffer, mode="wb", compresslevel=1) as stream:
        stream.write((directory / "build-cache.key").read_bytes())
        with (directory / "store").open("rb") as f:
            shutil.copyfileobj(f, stream, 1 << 20)


def receive(stream, path, size, expected):
    with path.open("xb") as out:
        while size:
            data = stream.read(min(size, 1 << 20))
            require(data, "Incomplete upgrade")
            out.write(data)
            size -= len(data)
        out.flush()
        os.fsync(out.fileno())
    require(digest(path) == expected, f"Readback failed for {path}")


def stage_upgrade():
    unoccupied()
    with gzip.GzipFile(fileobj=sys.stdin.buffer) as stream:
        info = json.loads(stream.readline(4096))
        files = info["files"]
        require(set(files) == set(assets), "Unexpected boot files")
        size = sum(files[name][0] for name in assets)
        require(0 < size < shutil.disk_usage(boot).free - (1 << 20), "Check firmware space")
        # Publish neither name to firmware until both directories are complete.
        b.mkdir(mode=0o700)
        shutil.copyfile(a / "build-cache.key", b / "build-cache.key")
        receive(stream, b / "store", 1 << 30, info["copy"])
        bank.mkdir()
        for name in assets:
            length, expected = files[name]
            require(0 < length <= size, "Invalid asset size")
            receive(stream, bank / name, length, expected)
        require(not stream.read(1), "Trailing bytes in upgrade")
    line = (bank / "garden.txt").read_text()
    require(standalone_command(line, b, new=True) == line, "Expected installed upgrade command")
    data = firmware(original.read_bytes(), saved_trial.read_text().splitlines(), bank.name)
    proposed.write_bytes(data)
    receipt.write_text(json.dumps(info))
    os.sync()
    require(verify_upgrade() == info, "Upgrade receipt readback failed")
    require(trial.read_bytes() == development_trial(), "Another trial is pending")
    publish(trial, data)
    print("Candidate staged. The original desktop remains the default.")


def verify_upgrade():
    check_original()
    info = json.loads(receipt.read_text())
    require(config.read_bytes() == candidate.read_bytes()
            and digest(slot / "checksums") == info["base"]
            and digest(a / "store") == info["original"]
            and digest(a / "build-cache.key") == digest(b / "build-cache.key") == info["key"],
            "The original installation or compiler key changed")
    for name in assets:
        require(digest(bank / name) == info["files"][name][1], f"Changed {name}")
    line = (bank / "garden.txt").read_text()
    require(standalone_command(line, b) == line and proposed.read_bytes() ==
            firmware(original.read_bytes(), saved_trial.read_text().splitlines(), bank.name),
            "Unexpected upgrade settings")
    return info


def upgrade(action):
    check_root()
    os.umask(0o077)
    if action == "snapshot":
        check_original()
        unoccupied()
        print(digest(slot / "checksums"), flush=True)
        snapshot(a)
    elif action == "stage-upgrade":
        check_original()
        stage_upgrade()
    elif action == "cancel":
        # Do not depend on B's kernel, profile or receipts to return to A.
        check_original()
        data = firmware(original.read_bytes(), saved_trial.read_text().splitlines(), bank.name)
        require(config.read_bytes() in (data, candidate.read_bytes())
                and trial.read_bytes() in (data, development_trial()), "Unexpected boot settings")
        if trial.read_bytes() == data:
            publish(trial, development_trial())
        if config.read_bytes() == data:
            publish(config, candidate.read_bytes())
        print("Original default restored. Both profiles retained.")
    elif action in ("inspect", "adopt"):
        info = verify_upgrade()
        # A remains the default, so B's reset consumes the marker via A.
        # Both configs are regenerated from identical Pi OS bytes and
        # differ only in the three Garden paths in the argument-zero block.
        require(trial.read_bytes() == proposed.read_bytes()
                and (dt / "arg1").read_bytes() == marker.to_bytes(4, "big")
                and (dt / "tryboot").read_bytes() == bytes(4),
                "Return from the trial to Pi OS by a normal reset first")
        if action == "inspect":
            command = (bank / "garden.txt").read_text().strip()
            print(json.dumps([info["selection"], digest(receipt), command]), flush=True)
            snapshot(b)
        else:
            choice = json.loads(sys.stdin.buffer.readline(4096))
            require(choice["receipt"] == digest(receipt) and choice["copy"] == digest(b / "store"),
                    "Candidate changed since review")
            publish(trial, development_trial())
            publish(config, proposed.read_bytes())
            print("Next boot uses the upgraded desktop. A retains pre-upgrade data only.")
    else:
        raise SystemExit("Unknown installation command")


shared = Path("/garden-shared")
images = (boot / "garden-shared-a", boot / "garden-shared-b")


def shared_identity(image, command):
    content = bytes.fromhex(digest(image / "garden8.img") + digest(image / "garden.cpio"))
    return hashlib.sha256(b"GRDNPI01" + content + command.encode()).hexdigest()


def shared_source(name):
    require(name in ("a", "b"), "Expected source profile a or b")
    profile = a if name == "a" else b
    directory = slot if name == "a" else bank
    line = (directory / "garden.txt").read_text()
    require(f"store=/sd{profile}/store" in line.split(), "Expected an installed desktop")
    standalone_command(line, profile)
    return profile


def shared_settings(image):
    return firmware(original.read_bytes(), saved_trial.read_text().splitlines(), image.name)


def check_shared(image, info, new=False):
    # Check only the selected image. Returning must work if its peer is gone.
    n = images.index(image)
    for i, name in enumerate(assets):
        require(digest(image / name) == info["files"][n * len(assets) + i][1], f"Changed {name}")
    line = (image / "garden.txt").read_text()
    require(standalone_command(line, shared, new) == line, "Unexpected shared command")
    command, sep, identity = line.strip().rpartition(" desktop=")
    require(sep and "desktop=" not in command and identity == shared_identity(image, command),
            "Wrong shared image")
    with (shared / "store").open("rb") as f:
        data = f.read(136)
    require(data[:8] == b"GRDNDS01" and hashlib.sha256(data[:104]).digest() == data[104:]
            and data[40 + n * 32:72 + n * 32].hex() == identity
            and digest(shared / "build-cache.key") == info["key"], "Wrong shared profile")


def stage_shared():
    require(not any(os.path.lexists(p) for p in (shared, *images)), "Shared trial already exists")
    saved = trial.read_bytes()
    require(saved in (development_trial(), shared_settings(bank)), "Unknown pending trial")
    with gzip.GzipFile(fileobj=sys.stdin.buffer) as stream:
        info = json.loads(stream.readline(4096))
        source = shared_source(info["source"])
        require(digest(source / "store") == info["original"]
                and digest(source / "build-cache.key") == info["key"], "Source profile changed")
        files = info["files"]
        require(len(files) == len(images) * len(assets)
                and all(0 < size <= 128 << 20 for size, _ in files)
                and sum(size for size, _ in files) + (1 << 20) < shutil.disk_usage(boot).free
                and shutil.disk_usage("/").free > 2 << 30, "Check shared trial size")
        shared.mkdir(mode=0o700)
        (shared / "saved.txt").write_bytes(saved)
        shutil.copyfile(source / "build-cache.key", shared / "build-cache.key")
        receive(stream, shared / "store", (1 << 30) + 8192, info["copy"])
        entries = iter(files)
        for image in images:
            image.mkdir()
            for name in assets:
                receive(stream, image / name, *next(entries))
            check_shared(image, info, new=True)
        require(not stream.read(1), "Trailing bytes in shared trial")
    (shared / "receipt.json").write_text(json.dumps(info))
    os.sync()
    print("Shared trial staged. Boot settings unchanged.")


# The firmware consumes tryboot before starting the kernel. A plain reset
# retains arg1. A deliberate Garden exit requests tryboot, where all
# nonzero markers select Pi OS. Never chain two fallback attempts.
trial_reset = 72
default_reset = 73
# A later failed ordinary boot can reach the retained image with 71.
# Its clean exit must never qualify an earlier selector trial.
qualification_reset = 74
selector = boot / "garden-selector"


def recovery():
    return original.read_bytes() + b"\n[all]\nset_reboot_arg1=0\n"


def boot_case(image, incoming, outgoing, testing=False):
    return garden_block(original.read_bytes(), saved_trial.read_text().splitlines(),
                        image.name, incoming, outgoing, testing)


def permanent(image, previous):
    # A failed trial of the other image must land on the current default.
    result = original.read_bytes() + f"\n[all]\n[boot_arg1={marker}]\nset_reboot_arg1=0\n[all]\n".encode()
    result += boot_case(image, 0, default_reset if previous else marker)
    result += boot_case(image, trial_reset, marker)
    if previous:
        result += boot_case(previous, default_reset, marker)
    return result


def defaults():
    entries = {candidate.read_bytes(): None}
    for i, image in enumerate(images):
        entries[permanent(image, None)] = image
        entries[permanent(image, images[1 - i])] = image
    return entries


def once(image, current):
    result = original.read_bytes() + b"\n[all]\n"
    resets = (marker, trial_reset, default_reset)
    target = trial_reset if current else marker
    if image == selector:
        resets += (qualification_reset,)
        target = qualification_reset
    for arg in resets:
        result += f"[boot_arg1={arg}]\nset_reboot_arg1=0\n[all]\n".encode()
    return result + boot_case(image, 0, target, True)


def shared_review(image, current):
    require(current != image and trial.read_bytes() == once(image, current), "Expected the armed trial")
    expected = trial_reset if current else marker
    require((dt / "arg1").read_bytes() == expected.to_bytes(4, "big")
            and (dt / "tryboot").read_bytes() == (1).to_bytes(4, "big"),
            "Return directly to Pi OS from this trial")
    info = json.loads((shared / "receipt.json").read_text())
    check_shared(image, info)
    if current:
        check_shared(current, info)
    command = (image / "trial.txt").read_text().strip()
    require(command.partition(" ")[2] == (image / "garden.txt").read_text().strip(),
            "Unexpected trial command")
    return dict(command=command, config=digest(config), receipt=digest(shared / "receipt.json"),
                copy=digest(shared / "store"), reset=expected)


def shared_action(action):
    check_root()
    os.umask(0o077)
    check_saved(False)
    choices = defaults()
    active = config.read_bytes()
    require(active in choices and candidate.read_bytes() ==
            firmware(original.read_bytes(), saved_trial.read_text().splitlines()),
            "Unexpected default or Pi OS recovery")
    current = choices[active]
    if action in ("shared-copy-a", "shared-copy-b", "shared-stage"):
        require(not current, "Already using a shared profile")
        if action == "shared-stage":
            stage_shared()
        else:
            source = shared_source(action[-1])
            print(digest(source / "store"), flush=True)
            snapshot(source)
        return
    saved = (shared / "saved.txt").read_bytes()
    require(saved in (development_trial(), shared_settings(bank))
            and trial.read_bytes() in (saved, recovery(), *(once(i, current) for i in images)),
            "Unexpected pending trial")
    if action == "shared-restore":
        publish(trial, recovery() if current else saved)
        return
    op, _, name = action.rpartition("-")
    require(name in ("a", "b"), "Unknown shared image")
    image = images[name == "b"]
    if op == "shared":
        check_shared(image, json.loads((shared / "receipt.json").read_text()))
        command = (image / "garden.txt").read_text().strip()
        require("garden_trial=" not in command, "Unexpected trial id")
        publish(image / "trial.txt", f"garden_trial={os.urandom(16).hex()} {command}\n".encode())
        publish(trial, once(image, current))
        print("Selected for one boot with sudo reboot '0 tryboot'.")
    elif op == "shared-inspect":
        print(json.dumps(shared_review(image, current)), flush=True)
        snapshot(shared)
    elif op == "shared-adopt":
        require(json.load(sys.stdin) == shared_review(image, current), "Trial changed since review")
        publish(trial, recovery())
        publish(config, permanent(image, current))
        print("Next boot: shared Garden", name.upper())
    else:
        raise SystemExit("Unknown shared action")


def guarded(retained):
    # The selector never runs on a warm fallback. Even if the selector,
    # ticket or preferred image has gone missing, the recovery path is direct.
    return permanent(selector, retained)


def armed(ticket, expected):
    if not os.path.lexists(ticket):
        return False
    st = ticket.lstat()
    return (st.st_mode == stat.S_IFREG | 0o600 and st.st_uid == st.st_gid == 0
            and st.st_nlink == 1 and st.st_size == 4096 and st.st_blocks >= 8
            and ticket.read_bytes() == expected)


def cold_action(action):
    check_root()
    check_saved(False)
    os.umask(0o077)
    active = config.read_bytes()
    trying = once(selector, None)
    pending = trial.read_bytes()
    require(pending in (recovery(), trying), "Unexpected trial")
    for i, image in enumerate(images):
        retained = images[1 - i]
        protected = active == guarded(retained)
        if protected or active == permanent(image, retained):
            break
    else:
        raise SystemExit("Expected two adopted shared foundations")
    if action == "cancel":
        require(not protected, "Already protected")
        publish(trial, recovery())
        return
    if action == "retain":
        require(protected and pending == recovery(), "Expected cold protection")
        check_shared(retained, json.loads((shared / "receipt.json").read_text()))
        publish(config, permanent(retained, None))
        print("Original shared foundation restored", retained.name)
        return

    ticket = shared / "next"
    if action == "status":
        require(protected, "Cold protection is not enabled")
        # Read the selector's actual choice even if the peer is absent.
        identity = (selector / "garden.txt").read_bytes().strip().rpartition(b" preferred=")[2]
        ready = len(identity) == 64 and armed(ticket, identity.ljust(4096, b"\0"))
        print("Next cold selection:", (image if ready else retained).name)
        return
    info = json.loads((shared / "receipt.json").read_text())
    for path in images:
        check_shared(path, info)
    identity = (image / "garden.txt").read_text().strip().split(" desktop=")[-1]
    expected = identity.encode().ljust(4096, b"\0")
    # Leave the secondary cores in the firmware spin table for Garden.
    # Size the selector for the bounded boot files. Garden gets a separate
    # command line at kexec and discovers all the board's memory.
    line = ("earlycon=pl011,0x107d001000,115200n8 console=ttyAMA10,115200 loglevel=5 "
            f"nosmp mem=1G panic=5 bank={'ab'[i]} preferred={identity}\n").encode()
    if action == "trial":
        require(not protected and pending == recovery(), "Disarm the pending trial first")
        files = json.loads(sys.stdin.buffer.readline(4096))
        require(len(files) == 2 and all(0 < n <= 16 << 20 for n, _ in files)
                and sum(n for n, _ in files) + (1 << 20) < shutil.disk_usage(boot).free,
                "Check selector size")
        selector.mkdir(exist_ok=True)
        for name, (length, expected_hash) in zip(assets, files):
            data = sys.stdin.buffer.read(length)
            require(len(data) == length and hashlib.sha256(data).hexdigest() == expected_hash,
                    "Incomplete selector")
            publish(selector / name, data)
        require(not sys.stdin.buffer.read(1), "Unexpected selector data")
        publish(selector / "garden.txt", line)
        publish(selector / "trial.txt", b"qualification=1 " + line)
        publish(selector / "checksums", json.dumps(files).encode())
        publish(ticket, bytes(4096))
        publish(trial, trying)
        print("Try once with sudo reboot '0 tryboot'. Return directly from Home to Pi OS.")
        return
    require((selector / "garden.txt").read_bytes() == line
            and (selector / "trial.txt").read_bytes() == b"qualification=1 " + line
            and json.loads((selector / "checksums").read_text()) ==
            [[(selector / name).stat().st_size, digest(selector / name)] for name in assets[:2]],
            "Selector changed")
    if action == "enable":
        require(not protected and pending == trying and armed(ticket, expected)
                and (dt / "arg1").read_bytes() == qualification_reset.to_bytes(4, "big")
                and (dt / "tryboot").read_bytes() == (1).to_bytes(4, "big"),
                "Return from a successful selector trial first")
        publish(trial, recovery())
        publish(config, guarded(retained))
    elif action == "retry":
        require(protected and pending == recovery(), "Expected cold protection")
        publish(ticket, expected)
    else:
        raise SystemExit("Unknown cold boot action")
    print("Cold protection enabled for", image.name, "with fallback to", retained.name)


def check_board():
    require(os.geteuid() == 0 and boot.is_mount() and not (boot / "autoboot.txt").exists()
            and Path("/proc/device-tree/model").read_bytes().startswith(b"Raspberry Pi 5 Model B"),
            "Run as root on a Pi 5 with the regular Pi OS firmware partition")


def check_root():
    require(subprocess.check_output(["findmnt", "-no", "SOURCE,FSTYPE", "/"]).split()
            == [b"/dev/mmcblk0p2", b"ext4"], "Expected the Pi OS root on /dev/mmcblk0p2")


if __name__ == "__main__":
    check_board()
    require(len(sys.argv) == 2, "Expected one installation command")
    if sys.argv[1].startswith("shared-"):
        shared_action(sys.argv[1])
    elif sys.argv[1].startswith("cold-"):
        cold_action(sys.argv[1][5:])
    elif sys.argv[1] == "stage":
        check_root()
        stage()
    elif sys.argv[1] in ("enable", "restore"):
        switch(sys.argv[1] == "enable")
    else:
        upgrade(sys.argv[1])
