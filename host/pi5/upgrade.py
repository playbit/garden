"""Prepare one installed Pi desktop upgrade on a private copy, from the Mac."""
from contextlib import contextmanager
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

from standalone import assets, check_trial, digest, require

build = Path("_build")
sha = r"[0-9a-f]{64}"


def selection(text, root, running):
    """Accept only a source desktop with an exact confirmed selection."""
    match = re.search(r"^installation ([0-9a-f]{32})$", text, re.M)
    require(match, "Missing installation")
    current = re.search(
        rf"^current: root ({sha}), attempts 0( \(running\))?\n"
        rf"  bedrock ({sha}), \d+ bytes; init ({sha}), \d+ bytes\n"
        rf"  G root code and binary: ({sha}) ({sha})\n  build ({sha})$", text, re.M)
    require(current and current[1] == root and bool(current[2]) == running,
            "Expected the confirmed main desktop")
    block = current[0].replace(" (running)", "")
    require(block.replace("current:", "good:") in text,
            "The desktop has no matching good build")
    if not running:
        require("trial: empty" in text or block.replace("current:", "trial:") in text,
                "Finish the pending desktop trial before upgrading")
    return dict(installation=match[1], root=root, bedrock=current[3], init=current[4],
                code=current[5], binary=current[6], binding=current[7])


@contextmanager
def machine(profile, installed=False, desktop=None):
    # Own the child directly. Even a candidate without a working gateway
    # cannot leave a detached Mac VM holding the private profile open.
    name = "piupdate" + uuid.uuid4().hex[:10]
    env = dict(os.environ, GARDEN_PROFILE=str(profile), TMPDIR=str(profile))
    env.pop("GARDEN_BUILD_PORT", None)
    console = profile / "console"
    socket = build.resolve() / (name + ".sock")
    line = "console=hvc0 share=garden driver_async_probe=virtio-pci"
    if desktop is not None:
        require(re.fullmatch(sha, desktop), "Expected a desktop identity")
        line += " desktop=" + desktop
    if not installed:
        line += (" gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin"
                 " /garden/_build/apps/source.bin /garden/_build/apps/init.bin")
    # The runner authenticates cached builds with the installed profile key
    # only if the disk is the profile's disk.img outside the shared tree.
    args = [build / "vzrun", build / "linux/Image", build / "initramfs.cpio", line, "4096", "4",
            f"share={Path.cwd()}", f"disk={profile}/disk.img", f"agent={socket}",
            f"peer={profile}/peer", f"vault={profile}/vault", "gpu=1"]

    def garden(command, *args, stdin=None):
        return subprocess.check_output([build / "garden", command, "-n", name, *args],
                                       env=env, text=True, input=stdin, timeout=600).strip()

    with console.open("wb") as log, subprocess.Popen(
            args, stdout=log, stderr=subprocess.STDOUT, env=env) as vm:
        try:
            deadline = time.monotonic() + 90
            while not socket.exists() or subprocess.run(
                    [build / "garden", "ping", "-n", name], capture_output=True, env=env, timeout=10).returncode:
                require(vm.poll() is None and time.monotonic() < deadline, "Profile VM failed to start")
                time.sleep(0.1)
            # The gateway answers ping before the installed desktop has
            # finished wiring its operator and accepting root queries.
            while installed and "init: G root ready" not in console.read_text(errors="replace"):
                require(vm.poll() is None and time.monotonic() < deadline, "Desktop did not start")
                time.sleep(0.1)
            yield garden, console
            garden("halt")
            require(vm.wait(timeout=30) == 0, "Profile VM failed to shut down")
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)


def inspect(profile, expected, probe=False):
    # Cold boot the actual selection. The bootstrap gateway used during
    # migration could mask a desktop that lost management after a restart.
    with machine(profile, installed=True) as (garden, console):
        root = garden("src", "hash", "main", "sys.garden.main").split()[0]
        require(selection(garden("roots"), root, True) == expected, "Unexpected running desktop")
        frame = garden("src", "hash", "main", "sys.home.frame.main").split()[1]
        if probe:
            garden("run", "sys.home.frame.main", "main", "client")
            require(f"native: build {frame} " in console.read_text(errors="replace"),
                    "Frame sample already cached. A fresh build is required before staging.")
        return frame


def preflight(profile, selected):
    # A warm cache cannot demonstrate local compilation. Test a throwaway
    # copy so the probe itself never warms the candidate's cache.
    with tempfile.TemporaryDirectory(dir=profile) as tmp:
        probe = Path(tmp)
        for name in ("disk.img", "build-cache.key"):
            shutil.copyfile(profile / name, probe / name)
        inspect(probe, selected, probe=True)


def migrate(profile, allow_current=False):
    def root():
        return garden("src", "hash", "main", "sys.garden.main").split()[0]

    with machine(profile) as (garden, console):
        old = selection(garden("roots"), root(), False)
        print("Original", old["root"], flush=True)
        name = "update" + uuid.uuid4().hex[:10]
        garden("src", "open", "upstream", name)
        imported = garden("src", "import", name, "src")
        if imported.startswith("unchanged "):
            release = imported.split()[1]
        else:
            release = garden("src", "commit", name, "Upgrade the Pi foundation")
        require(re.fullmatch(sha, release), "Expected a source commit")
        garden("src", "abort", name)
        garden("src", "merge", "main", release, name)
        new = root()
        if allow_current and new == old["root"]:
            return old
        require(new != old["root"], "No change to the desktop root")
        garden("stage", new)
        garden("activate", new)
        deadline = time.monotonic() + 90
        while "current copied to good" not in console.read_text(errors="replace"):
            require(time.monotonic() < deadline, "New desktop did not confirm")
            time.sleep(0.2)
        # A new Home can display without an authorized management gateway.
        # Query the restarted gateway, not just the log.
        result = selection(garden("roots"), new, True)
        require(result["installation"] == old["installation"]
                and result["bedrock"] == digest(build / "bedrock")
                and result["init"] == digest(build / "apps/init.bin"),
                "Wrong installation or foundation")
        return result


def remote(action):
    script = Path(__file__).with_name("standalone.py").read_text()
    return ["ssh", "-oBatchMode=yes", os.environ.get("PI5_HOST", "rpi5.local"),
            shlex.join(["sudo", "-n", "python3", "-c", script, action])]


def download(profile, action):
    with subprocess.Popen(remote(action), stdout=subprocess.PIPE) as process:
        header = process.stdout.readline(4096).strip()
        with gzip.GzipFile(fileobj=process.stdout) as stream:
            for name, size in (("build-cache.key", 32), ("disk.img", 1 << 30)):
                with (profile / name).open("xb") as out:
                    while size:
                        data = stream.read(min(size, 1 << 20))
                        require(data, "Incomplete profile")
                        out.write(data)
                        size -= len(data)
            require(not stream.read(1), "Unexpected profile size")
        require(process.wait() == 0, "Profile transfer failed")
    return header.decode()


def check_image(image):
    # Compare the actual packed files, in linux/build.sh archive order,
    # with the toolchain about to build the candidate desktop.
    data = subprocess.check_output(["/opt/homebrew/bin/zstd", "-dc", image / "garden.cpio"])
    packed = subprocess.check_output(["tar", "-xOf", "-", "init", "cc-sdk", "build-grants"], input=data)
    expected = b"".join((build / n).read_bytes() for n in ("bedrock", "cc-files.digest", "build-grants"))
    require(packed == expected, "Rebuild pi5-kms with the current toolchain")
    check_trial((image / "tryboot.txt").read_text().splitlines())


def trial_command(command):
    require(command.split().count("store=/sd/garden-dev/store") == 1
            and not any(word.startswith("garden_trial=") for word in command.split()),
            "Build the installed image first")
    if "pi5debug=1" not in command.split() and "watchdog.open_timeout=0" not in command.split():
        command = command.rstrip() + " watchdog.open_timeout=0\n"
    # The firmware prints this line. Its digest in the receipt
    # distinguishes even two trials of otherwise identical images.
    command = command.replace("/sd/garden-dev/store", "/sd/garden-dev-b/store")
    return command.rstrip() + " garden_trial=" + uuid.uuid4().hex + "\n"


def stage(profile, image):
    (profile / "garden.txt").write_text(trial_command((image / "garden.txt").read_text()))
    paths = [profile / n if n == "garden.txt" else image / n for n in assets]
    files = {p.name: (p.stat().st_size, digest(p)) for p in paths}
    check_image(image)
    base = download(profile, "snapshot")
    require(re.fullmatch(sha, base), "Unknown installation")
    original = digest(profile / "disk.img")
    key = digest(profile / "build-cache.key")
    selected = migrate(profile)
    preflight(profile, selected)
    check_image(image)
    require(digest(profile / "build-cache.key") == key, "Profile key changed")
    print("Candidate", selected["root"], flush=True)
    info = dict(files=files, base=base, original=original, key=key,
                copy=digest(profile / "disk.img"), selection=selected)
    with subprocess.Popen(remote("stage-upgrade"), stdin=subprocess.PIPE) as process:
        with gzip.GzipFile(fileobj=process.stdin, mode="wb", compresslevel=1) as stream:
            stream.write(json.dumps(info).encode() + b"\n")
            for path in [profile / "disk.img", *paths]:
                with path.open("rb") as f:
                    shutil.copyfileobj(f, stream, 1 << 20)
        process.stdin.close()
        require(process.wait() == 0, "Upgrade staging failed")


def check_boot(log, selected, frame, command):
    # A trusted operator supplies the physical debug probe's capture.
    # Check one continuous boot through starting the compiled frame sample.
    require(log.count("RPi: BOOTSYS") == 1 and log.count("bedrock: this is Bedrock ") == 1
            and log.count("bedrock: boot: the root ") == 1,
            "Expected one boot without restart or fallback")
    require(re.search(r" garden_trial=[0-9a-f]{32}$", command), "Missing trial ID")
    steps = [
        "Read tryboot.txt", "Loading 'garden-b/garden.cpio'",
        "Read command line from file 'garden-b/garden.txt':", f"'{command}'",
        "Loading 'garden-b/garden8.img'", "set_reboot_arg1 47", "Booting Linux",
        f"bedrock: this is Bedrock {selected['bedrock']}, /init",
        f"the root {selected['root']} in slot current, declared good",
        f"its Bedrock {selected['bedrock']},", f"its init {selected['init']},",
        f"G root code {selected['code']}, binary {selected['binary']}",
        "home: on screen", "panel: KMS frame 1,", "panel: KMS frame 2,",
        f"native: build {frame} ", "native us parse ",
        ".starter.frame,", "home: no gateway on the line: the sample's data", "home: on screen",
    ]
    offset = 0
    for step in steps:
        pos = log.find(step, offset)
        require(pos >= 0, f"Missing boot evidence for {step}")
        offset = pos + len(step)
    # The presenter logs after acknowledging scanout. Init can report
    # readiness on either side of those lines.
    before, job = log.split(f"native: build {frame} ", 1)
    require("init: G root ready" in before, "Missing desktop readiness")
    job = job.split("native: build ", 1)[0]
    result = re.search(r"native us parse .* bytes (\d+)", job)
    require(result and f".starter.frame, {result[1]} bytes" in log,
            "Missing compiler output for the frame sample")


def review(profile, capture, approval):
    selected, receipt, command = json.loads(download(profile, "inspect"))
    # Opening the snapshot can itself change it. Bind the original bytes.
    copy = digest(profile / "disk.img")
    frame = inspect(profile, selected)
    check_boot(capture.read_text(errors="replace"), selected, frame, command)
    data = json.dumps(dict(receipt=receipt, copy=copy)).encode()
    token = hashlib.sha256(data).hexdigest()
    print("Reviewed desktop", selected["root"])
    if approval is None:
        print("To adopt this firmware and profile, supply", token)
        return
    require(approval == token, "The reviewed firmware or profile changed")
    subprocess.run(remote("adopt"), input=data, check=True)


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        profile = Path(tmp).resolve()
        require(not profile.is_relative_to(Path.cwd()), "Use a private directory outside the checkout")
        if sys.argv[1:] in (["stage"], ["stage", "debug"]):
            image = build / "linux-pi5"
            stage(profile, (image / "debug" if len(sys.argv) == 3 else image) / "boot")
        elif len(sys.argv) == 3 and sys.argv[1] == "review":
            review(profile, Path(sys.argv[2]), None)
        elif len(sys.argv) == 4 and sys.argv[1] == "adopt":
            review(profile, Path(sys.argv[2]), sys.argv[3])
        elif sys.argv[1:] == ["cancel"]:
            subprocess.run(remote("cancel"), check=True)
        else:
            raise SystemExit("Expected stage [debug], review LOG, adopt LOG DIGEST or cancel")
