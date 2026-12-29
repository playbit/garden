"""Trial and adopt two compatible Pi images with one shared profile."""
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

import upgrade
from standalone import assets, digest, require, shared_identity


def header(grants, images):
    require(len(grants) == 260 and len(images) == 2 and images[0] != images[1],
            "Expected the build manifest and two distinct images")
    data = b"GRDNDS01" + hashlib.sha256(grants).digest()
    for image in images:
        data += bytes.fromhex(image)
    require(len(data) == 104, "Bad image identity")
    # Keep both legacy front superblocks out of view, even on a VM.
    return (data + hashlib.sha256(data).digest()).ljust(8192, b"\0")


def package(image, output):
    upgrade.check_image(image)
    output.mkdir()
    for name in assets:
        shutil.copyfile(image / name, output / name)
    cmd = output / "garden.txt"
    command = cmd.read_text()
    require(command.split().count("store=/sd/garden-dev/store") == 1, "Build the installed image")
    command = command.replace("/sd/garden-dev/store", "/sd/garden-shared/store")
    if "pi5debug=1" not in command.split() and "watchdog.open_timeout=0" not in command.split():
        command = command.strip() + " watchdog.open_timeout=0"
    require("desktop=" not in command, "Expected an unpaired image")
    identity = shared_identity(output, command.strip())
    cmd.write_text(command.strip() + " desktop=" + identity + "\n")
    return identity


def confirm(profile, image, root):
    with upgrade.machine(profile, desktop=image) as (garden, log):
        garden("stage", root)
        garden("activate", root)
        deadline = time.monotonic() + 90
        while "current copied to good" not in log.read_text(errors="replace"):
            require(time.monotonic() < deadline, "Shared desktop did not confirm")
            time.sleep(0.2)
        return upgrade.selection(garden("roots"), root, True)


def prepare(profile, images):
    # The original profile never enters a VM. Merge upstream just once.
    selected = upgrade.migrate(profile, allow_current=True)
    disk = profile / "disk.img"
    with (profile / "shared").open("xb") as out, disk.open("rb") as src:
        out.write(header(Path("_build/build-grants").read_bytes(), images))
        shutil.copyfileobj(src, out, 1 << 20)
    (profile / "shared").replace(disk)
    for image in images:
        require(confirm(profile, image, selected["root"]) == selected, "Unexpected desktop")
    for image in images:
        with upgrade.machine(profile, installed=True, desktop=image) as (garden, _):
            require(upgrade.selection(garden("roots"), selected["root"], True) == selected,
                    "Shared desktop did not survive cold boot")
    print("Confirmed both images", selected["root"], flush=True)


def upload(profile, source, original):
    files = [profile / bank / name for bank in ("a", "b") for name in assets]
    disk = profile / "disk.img"
    info = dict(source=source, original=original, key=digest(profile / "build-cache.key"),
                copy=digest(disk), files=[[p.stat().st_size, digest(p)] for p in files])
    with subprocess.Popen(upgrade.remote("shared-stage"), stdin=subprocess.PIPE) as process:
        with gzip.GzipFile(fileobj=process.stdin, mode="wb", compresslevel=1) as stream:
            stream.write(json.dumps(info).encode() + b"\n")
            for path in [disk, *files]:
                with path.open("rb") as f:
                    shutil.copyfileobj(f, stream, 1 << 20)
        process.stdin.close()
        require(process.wait() == 0, "Shared staging failed")


def review(profile, name, capture, program, approval):
    data = json.loads(upgrade.download(profile, "shared-inspect-" + name, (1 << 30) + 8192))
    require(digest(profile / "disk.img") == data["copy"], "Trial copy changed")
    command = data["command"]
    image = command.split(" desktop=")[-1].split()[0]
    log = Path(capture).read_text(errors="replace")
    root = re.search(r"bedrock: boot: the root (" + upgrade.sha + r") in slot current, declared good", log)
    require(root, "Missing confirmed desktop")
    with upgrade.machine(profile, installed=True, desktop=image) as (garden, _):
        selected = upgrade.selection(garden("roots"), root[1], True)
        require(selected["bedrock"] == digest(upgrade.build / "bedrock")
                and selected["init"] == digest(upgrade.build / "apps/init.bin"), "Different foundation")
        require(re.fullmatch(r"[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*\.main", program),
                "Expected the name of the sample's main function")
        code = garden("src", "hash", "main", program).split()[1]
        upgrade.check_boot(log, selected, code, command, name, data["reset"], program.split(".")[-2])
    payload = json.dumps(data, sort_keys=True).encode()
    token = hashlib.sha256(payload).hexdigest()
    print("Reviewed", name.upper(), image, "root", selected["root"])
    if approval is None:
        print("To adopt this selection, supply", token)
        return
    require(approval == token, "The reviewed selection changed")
    subprocess.run(upgrade.remote("shared-adopt-" + name), input=payload, check=True)


if __name__ == "__main__":
    os.umask(0o077)
    if len(sys.argv) == 5 and sys.argv[1] == "stage" and sys.argv[2] in ("a", "b"):
        with tempfile.TemporaryDirectory() as tmp:
            profile = Path(tmp).resolve()
            require(not profile.is_relative_to(Path.cwd()), "Use a private directory outside the checkout")
            images = [package(Path(path), profile / name) for name, path in zip(("a", "b"), sys.argv[3:])]
            original = upgrade.download(profile, "shared-copy-" + sys.argv[2])
            require(digest(profile / "disk.img") == original, "Store copy differs")
            prepare(profile, images)
            upload(profile, sys.argv[2], original)
    elif len(sys.argv) == 3 and sys.argv[1] == "cold":
        payload = None
        if sys.argv[2] == "trial":
            files = [Path("_build/linux-pi5/selector") / name for name in assets[:2]]
            header_data = [[p.stat().st_size, digest(p)] for p in files]
            payload = json.dumps(header_data).encode() + b"\n" + b"".join(p.read_bytes() for p in files)
        subprocess.run(upgrade.remote("cold-" + sys.argv[2]), input=payload, check=True)
    elif len(sys.argv) == 2 and sys.argv[1] in ("a", "b", "restore"):
        subprocess.run(upgrade.remote("shared-" + sys.argv[1]), check=True)
    elif ((len(sys.argv) == 5 and sys.argv[1] == "review") or
          (len(sys.argv) == 6 and sys.argv[1] == "adopt")) and sys.argv[2] in ("a", "b"):
        with tempfile.TemporaryDirectory() as tmp:
            profile = Path(tmp).resolve()
            require(not profile.is_relative_to(Path.cwd()), "Use a private directory outside the checkout")
            review(profile, *sys.argv[2:5], sys.argv[5] if len(sys.argv) == 6 else None)
    else:
        raise SystemExit("Expected stage SOURCE_BANK IMAGE_A IMAGE_B, a, b, restore, "
                         "cold trial|enable|cancel|retry|retain|status, review BANK UART PROGRAM or adopt BANK UART PROGRAM TOKEN")
