#!/usr/bin/env python3
"""Exercise the Pi upgrade gates without the board, a store or a private key."""
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "host/pi5"))
import standalone as pi
from upgrade import check_boot, selection, trial_command


def refused(f, *args):
    try:
        f(*args)
    except SystemExit:
        return
    raise AssertionError("unexpected approval")


root, bedrock, init, code, binary, binding, frame = (str(i) * 64 for i in range(7))
entry = f"""root {root}, attempts 0
  bedrock {bedrock}, 123 bytes; init {init}, 456 bytes
  G root code and binary: {code} {binary}
  build {binding}"""
slots = f"""installation {"a" * 32}
current: {entry}
good: {entry}
trial: {entry}"""
selected = selection(slots, root, False)
assert selected["binding"] == binding
active = slots.replace("attempts 0", "attempts 0 (running)", 1)
assert selection(active, root, True) == selected
refused(selection, slots, root, True)
refused(selection, slots, frame, False)
refused(selection, slots.replace("good: root " + root, "good: root " + frame), root, False)
refused(selection, slots.replace("trial: root " + root, "trial: root " + frame), root, False)
refused(selection, slots.replace("attempts 0", "attempts 1"), root, False)

# A new image names one key source, the one for its store. Only a bank that
# is installed already may have the word of before.
for args, saved, new, passes in (
    (["cachekey=saved"], True, True, True), (["cachekey=saved"], True, False, True),
    (["cachekey=new"], False, True, True), (["cachekey=new"], True, True, False),
    (["cachekey=new"], True, False, False), (["cachekey=saved"], False, True, False),
    (["cachekey=saved", "cachekey=saved"], True, True, False),
    (["cachekey=saved", "cachekey=new"], True, False, False),
    (["buildworker=1"], True, False, True), (["buildworker=1"], True, True, False),
    (["buildworker=1", "cachekey=saved"], True, False, False),
    (["buildworker=0"], True, False, False), ([], True, False, False),
):
    if passes:
        pi.installation_word(args, saved, new)
    else:
        refused(pi.installation_word, args, saved, new)

# The checks of an installed bank, for A from before cachekey= and B after it.
# This inspects files only: the header here has no digest of a manifest. Bedrock
# boots a bank only under a header made for the bank's own manifest, so an old
# and a new bank cannot share one.
with tempfile.TemporaryDirectory() as tmp:
    profile, banks = Path(tmp) / "shared", [Path(tmp) / "a", Path(tmp) / "b"]
    profile.mkdir()
    (profile / "build-cache.key").write_bytes(b"k" * 32)
    files, identities = [], []
    for image, word in zip(banks, ("buildworker=1", "cachekey=saved")):
        image.mkdir()
        for name in pi.assets:
            (image / name).write_text(image.name + name)
        line = f"store=/sd{profile}/store panel=2 {word} pi5debug=1"
        identities.append(pi.shared_identity(image, line))
        (image / "garden.txt").write_text(f"{line} desktop={identities[-1]}\n")
        files += [[(image / name).stat().st_size, pi.digest(image / name)] for name in pi.assets]
    head = b"GRDNDS01" + bytes(32) + bytes.fromhex("".join(identities))
    (profile / "store").write_bytes(head + pi.hashlib.sha256(head).digest())
    info = dict(files=files, key=pi.digest(profile / "build-cache.key"))
    kept = {profile: (pi.stat.S_IFDIR | 0o700, 0), profile / "build-cache.key": (pi.stat.S_IFREG | 0o600, 32),
            profile / "store": (pi.stat.S_IFREG | 0o600, (1 << 30) + 8192)}

    def lstat(path):  # as root's files on the board
        mode, size = kept[path]
        return SimpleNamespace(st_mode=mode, st_uid=0, st_gid=0, st_size=size, st_nlink=1, st_blocks=size // 512 + 1)

    with mock.patch.multiple(pi, images=banks, shared=profile), mock.patch.object(Path, "lstat", lstat):
        for image in banks:
            pi.check_shared(image, info)
        pi.check_shared(banks[1], info, True)
        refused(pi.check_shared, banks[0], info, True)

original = "store=/sd/garden-dev/store panel=2 cachekey=saved pi5debug=1\n"
command = trial_command(original).strip()
assert "store=/sd/garden-dev-b/store" in command.split()
assert "watchdog.open_timeout=0" in trial_command(original.replace(" pi5debug=1", "")).split()
log = f"""RPi: BOOTSYS
Read tryboot.txt
Loading 'garden-b/garden.cpio'
Read command line from file 'garden-b/garden.txt':
'{command}'
Loading 'garden-b/garden8.img'
set_reboot_arg1 47
Booting Linux
bedrock: this is Bedrock {bedrock}, /init
bedrock: boot: the root {root} in slot current, declared good
its Bedrock {bedrock}, 123 bytes; its init {init}, 456 bytes
G root code {code}, binary {binary}
home: on screen
panel: KMS frame 1, stride 2880
init: G root ready
panel: KMS frame 2, stride 2880
native: build {frame} toolchain
native us parse 10 check 20 code 30 link 40 bytes 987
home.g.bin.starter.frame, 987 bytes
home: no gateway on the line: the sample's data
home: on screen
"""
check_boot(log, selected, frame, command)
without_ready = log.replace("init: G root ready\n", "")
refused(check_boot, without_ready, selected, frame, command)
for marker in ("panel: KMS frame 1,", "native: build "):
    early_or_late = without_ready.replace(marker, "init: G root ready\n" + marker)
    check_boot(early_or_late, selected, frame, command)
refused(check_boot, log, selected, frame, trial_command(original).strip())
refused(check_boot, log, selected, frame, command.split(" garden_trial=")[0])
refused(check_boot, log + log, selected, frame, command)
for key in ("bedrock", "root", "init", "code", "binary"):
    refused(check_boot, log, dict(selected, **{key: binding}), frame, command)
for before, after in (("garden-b/", "garden/"), ("declared good", "attempt 1"),
                      ("frame 2,", "frame 1,"), (frame, binary), ("987 bytes", "986 bytes"),
                      ("home: on screen", ""), ("dev-b/store", "dev/store")):
    refused(check_boot, log.replace(before, after), selected, frame, command)


# An ordinary reset during an unconfirmed trial must reuse the default.
# A second failure in the fallback, or a clean tryboot return, reaches Pi OS.
def decision(data, arg):
    active = True
    kernel, reset = "pi-os", None
    for line in data.decode().splitlines():
        if line.startswith("[boot_arg1="):
            active = line == f"[boot_arg1={arg}]"
        elif line == "[all]":
            active = True
        elif active and line.startswith("set_reboot_arg1="):
            reset = int(line.split("=")[1])
        elif active and line.startswith("kernel="):
            kernel = line.split("=")[1].split("/")[0]
    return kernel, reset


with tempfile.TemporaryDirectory() as tmp:
    pi.original = Path(tmp) / "config"
    pi.original.write_text("arm_64bit=1\ncamera_auto_detect=1\ndtoverlay=vc4-kms-v3d\n")
    pi.saved_trial = Path(tmp) / "kms"
    pi.saved_trial.write_text("""arm_64bit=1
enable_uart=1
dtparam=cooling_fan=on
kernel=garden8.img
cmdline=garden.txt
initramfs garden.cpio followkernel
max_framebuffers=0
display_auto_detect=0
disable_fw_kms_setup=1
dtoverlay=vc4-kms-v3d
dtoverlay=vc4-kms-dsi-ili9881-7inch,invx,swapxy
""")
    a, b = pi.images
    for old, new in ((a, b), (b, a)):
        trial = pi.once(new, old)
        default = pi.permanent(old, None)
        adopted = pi.permanent(new, old)
        assert decision(pi.once(old, None), 0) == (old.name, 71)
        assert decision(default, 0) == (old.name, 71)
        assert decision(trial, 0) == (new.name, 72)
        assert decision(default, 72) == (old.name, 71)
        assert decision(adopted, 0) == (new.name, 73)
        assert decision(adopted, 72) == (new.name, 71)
        assert decision(adopted, 73) == (old.name, 71)
        assert decision(adopted, 71) == ("pi-os", 0)
        guarded = pi.guarded(old)
        assert decision(guarded, 0) == (pi.selector.name, 73)
        assert decision(guarded, 73) == (old.name, 71)
        assert decision(guarded, 71) == ("pi-os", 0)
        qualification = pi.once(pi.selector, None)
        assert decision(qualification, 0) == (pi.selector.name, 74)
        assert decision(qualification, 74) == ("pi-os", 0)
        for settings in (guarded, qualification):
            assert settings.startswith(pi.original.read_bytes())
            for section in settings.split(b"[all]"):
                assert (b"camera_auto_detect=0\n" in section) == (b"kernel=garden-selector/" in section)
        assert b"camera_auto_detect=0" not in pi.recovery()
        # Power loss after presentation, then a failed ordinary boot.
        # A clean exit from the retained bank still has tryboot=1.
        _, after_failure = decision(adopted, 0)
        _, after_return = decision(adopted, after_failure)
        assert after_return != pi.qualification_reset
        for arg in (71, 72, 73):
            assert decision(trial, arg) == decision(pi.recovery(), arg) == ("pi-os", 0)

    # A torn ticket, stale image identity or extra link cannot authorize a boot.
    from types import SimpleNamespace
    from unittest.mock import Mock, patch
    expected = binding.encode().ljust(4096, b"\0")
    state = SimpleNamespace(st_mode=0o100600, st_uid=0, st_gid=0, st_nlink=1,
                            st_size=4096, st_blocks=8)
    ticket = Mock()
    ticket.lstat.return_value = state
    with patch.object(pi.os.path, "lexists", return_value=True):
        for bad in (bytes(4096), expected[:17].ljust(4096, b"\0"),
                    bedrock.encode().ljust(4096, b"\0"), expected[:-1] + b"x"):
            ticket.read_bytes.return_value = bad
            assert not pi.armed(ticket, expected)
        ticket.read_bytes.return_value = expected
        assert pi.armed(ticket, expected)
        state.st_nlink = 2
        assert not pi.armed(ticket, expected)

base, challenge = command.rsplit(" ", 1)
paired = challenge + " " + base.replace("garden-dev-b", "garden-shared") + f" desktop={binding}"
trace = log.replace("garden-b/", "garden-shared-b/").replace("/garden.txt", "/trial.txt")
trace = trace.replace(command, paired).replace("arg1 47", "arg1 48")
trace = trace.replace("bedrock: boot: the root", f"bedrock: shared desktop {binding} B\nbedrock: boot: the root")
trace = trace.replace("home: on screen", f"bedrock: boot: desktop binding {binding}\nhome: on screen", 1)
trace += "compositor: client cell 2147483648, \n"
check_boot(trace, selected, frame, paired, "b", 72)
refused(check_boot, trace, dict(selected, binding=code), frame, paired, "b", 72)
check_boot(trace.replace(paired + "'", paired[:-32]), selected, frame, paired, "b", 72)
refused(check_boot, trace.replace(paired, paired[:-32] + "0"), selected, frame, paired, "b", 72)
refused(check_boot, trace, selected, frame, paired, "a", 72)
refused(check_boot, trace, selected, frame, paired, "b", 71)
refused(check_boot, trace.replace(binding + " B", binary + " B"), selected, frame, paired, "b", 72)
unnamed = trace.split("home: no gateway")[0].replace(".starter.frame,", ".starter#0,")
refused(check_boot, unnamed, selected, frame, paired, "b", 72, "balloons")
unnamed += "compositor: client cell 2147483648, "
check_boot(unnamed, selected, frame, paired, "b", 72, "balloons")
refused(check_boot, unnamed.replace("987 bytes", "42 bytes"), selected, frame, paired, "b", 72, "balloons")
refused(check_boot, unnamed, selected, frame, paired.replace(challenge, "garden_trial=" + "0"*32), "b", 72, "balloons")
for bad in ("2147483648 refused: every tile has a client", "2147483648 is gone", "2147483649, "):
    refused(check_boot, unnamed.replace("2147483648, ", bad), selected, frame, paired, "b", 72, "balloons")
print("Pi upgrade selection, reset paths and boot evidence passed")
