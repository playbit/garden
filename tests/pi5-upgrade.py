#!/usr/bin/env python3
"""Exercise the Pi upgrade gates without the board, a store or a private key."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "host/pi5"))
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

original = "store=/sd/garden-dev/store panel=2 buildworker=1 pi5debug=1\n"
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
print("Pi upgrade selection and boot evidence passed")
