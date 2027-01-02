#!/usr/bin/env python3
"""Exercise host/firecracker/run.py with the media of `gmake firecracker`.

python3 tests/firecracker/test.py [--vmm PROGRAM] [--kvm] [--staged STORE LINE] [CASE...]

On a Mac PROGRAM is standin.swift, built here. It checks the runner, the
guest's vsock ports and the store, not Firecracker. On a Linux parent pass
--vmm firecracker, and --kvm where there is no Nitro.
"""
import argparse
import asyncio
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
STORE = 256 << 20
ROOTS = ["tests.hello.main", "tests.ping.main"]
COMPILER = "peer=0 first=1 -- /batch /first"  # LINE of tools/native-build.py
GATEWAY = "gateway=0 first=1 -- /gateway /start"


# In Firecracker's place it says what it is told to and ends, or stays.
SCRIPTED = """#!%s
import json, signal, socket, sys, time
config = json.load(open(sys.argv[-1]))
said, stays, last, agent = json.loads(config["boot-source"]["boot_args"].split("async_probe=virtio-pci ", 1)[1])
peer = socket.socket(socket.AF_UNIX)
if last:
    time.sleep(1)  # a client may come first
    peer.connect(config["vsock"]["uds_path"] + "_7002")
    peer.sendall(b"x" * last)
sys.stdout.write(said); sys.stdout.flush()
if agent:
    port = socket.socket(socket.AF_UNIX)
    port.connect(config["vsock"]["uds_path"] + "_7001")
    if port.recv(8, socket.MSG_WAITALL) == b"\\x08" + bytes(7):
        print("bedrock: halt", flush=True)
        sys.exit()
time.sleep(stays)
""" % sys.executable


def build_standin():
    out = ROOT / "_build/firecracker/standin"
    source = Path(__file__).with_name("standin.swift")
    if not out.exists() or out.stat().st_mtime < source.stat().st_mtime:
        out.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["xcrun", "swiftc", "-O", "-target", "arm64-apple-macosx27.0", "-swift-version", "5", source, "-o", out], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements",
                        ROOT / "host/macos/Garden.entitlements", out], check=True, stderr=subprocess.DEVNULL)
    return out


class Bench:
    def __init__(self, args, tmp):
        self.args, self.tmp, self.count = args, tmp, 0

    def store(self, name, size=STORE):
        path = self.tmp / name
        with path.open("xb") as f:
            f.truncate(size)
        return path

    def command(self, store, image, line="", memory=256, timeout=120):
        self.count += 1
        run = self.tmp / f"r{self.count}"
        command = [sys.executable, self.args.bundle / "run.py", "--dir", run, "--store", store,
                   "--memory", str(memory), "--timeout", str(timeout), "--firecracker", self.args.vmm]
        if self.args.kvm:
            command.append("--kvm")
        return run, [*command, self.args.bundle / "Image", self.args.bundle / image, line]

    def boot(self, *args, **options):
        run, command = self.command(*args, **options)
        done = subprocess.run(command, capture_output=True, text=True, timeout=180)
        state = json.loads((run / "state.json").read_text()) if (run / "state.json").exists() else {}
        log = (run / "console.log").read_text(errors="replace") if (run / "console.log").exists() else ""
        return done.returncode, state, log, done.stdout + done.stderr


def check(what, value, evidence):
    if not value:
        sys.exit(f"FAIL {what}\n{str(evidence)[-4000:]}")
    print("ok  ", what, flush=True)


def wait_for(path, stage, seconds=60):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            state = json.loads(path.read_text())
            if stage in state["stages"]:
                return state
        except (FileNotFoundError, ValueError):
            pass
        time.sleep(.05)
    return None


def hello(bench):
    code, state, log, out = bench.boot(bench.store("hello"), "hello.cpio", "-- /hello")
    check("G Hello exits 0", code == 0 and state["cells"] == {"0": 0} and "hello from cell" in log
          and "batched: 1000000 ops" in log, log + out)
    print("    ", json.dumps(state["stages"]))


def failures(bench):
    small = bench.store("small", 1 << 20)
    link = bench.tmp / "link"
    link.symlink_to(bench.store("linked"))
    for what, path in (("a missing store", bench.tmp / "none"), ("a small store", small), ("a linked store", link)):
        code, state, log, out = bench.boot(path, "hello.cpio", "-- /hello")
        check(f"{what} is refused before a VM starts", code == 2 and not state and "store:" in out, out)

    code, state, log, out = bench.boot(bench.store("empty"), "root.cpio")
    check("a store without a system ends in Bedrock", code == 2 and "bedrock" in state["stages"]
          and state["cells"] == {}, log + out)

    code, state, log, out = bench.boot(bench.store("panic"), "hello.cpio", "rdinit=/missing -- /hello")
    check("a kernel that finds no init never reaches Bedrock", code == 2 and "kernel" in state["stages"]
          and state["outcome"] == "Bedrock never started", log + out)

    code, state, log, out = bench.boot(bench.store("absent"), "hello.cpio", "-- /absent")
    check("a missing binary fails the boot", code == 2 and "bedrock" in state["stages"], log + out)


def outcomes(bench):
    """Every end that the runner tells apart, from a VMM with a script, since
    a healthy guest shows few of them."""
    vmm = bench.tmp / "scripted"
    vmm.write_text(SCRIPTED)
    vmm.chmod(0o755)
    store = bench.store("scripted.store")

    def command(said, stays=0, last=0, timeout=30, agent=False):
        run, words = bench.command(store, "hello.cpio", json.dumps([said, stays, last, agent]), timeout=timeout)
        words[words.index("--firecracker") + 1] = vmm
        return run, words

    kernel, started = "[    0.1] Run /init\n", "bedrock: cell 0: /a, 9 bytes at 0x4, 0 shared\n"
    up = kernel + started + started.replace("cell 0", "cell 1")
    good, everyone = "bedrock: cell 0: exit 0: exits=1 wall=1 ms\n", "bedrock: all cells exited\n"
    second = good.replace("cell 0", "cell 1")
    init, ended = up + "bedrock: cell 0 is init: every root capability\n", "bedrock: init of the root 1f ended: the run ends\n"
    for what, said, stays, outcome, code in (
            ("all cells exit 0", up + good + second + everyone, 0, "completed", 0),
            ("a last word without a newline", kernel + started + "bye" + good + everyone, 0, "completed", 0),
            ("a cell exits 1", up + good + second.replace("exit 0", "exit 1") + everyone, 0, "a cell failed", 1),
            ("and says so without a newline", up + good + "3 of 7" + second.replace("exit 0", "exit 1") + everyone, 0,
             "a cell failed", 1),
            ("a cell faults", up + good + "bedrock: cell 1: fault: x\n" + everyone, 0, "a cell failed", 1),
            ("Bedrock ends a cell", up + good + "bedrock: cell 1: ended at a store to 0x1\n" + everyone, 0,
             "a cell failed", 1),
            ("init ends the run and leaves a cell", init + good + ended, 0, "completed", 0),
            ("the same after a cell failed, which was init's to judge",
             init + good + second.replace("exit 0", "exit 1") + ended, 0, "completed", 0),
            ("init exits 1", init + good.replace("exit 0", "exit 1") + ended, 0, "a cell failed", 1),
            ("a cell's end that comes late", up + "bedrock: halt\n" + good, 0, "halted", 0),
            ("a last flush that fails", up + good + second + everyone + "bedrock: store: write failed\n", 0,
             "Bedrock ended before its cells did", 2),
            ("the same in a halt", up + "bedrock: halt\nbedrock: store: write failed\n", 0,
             "Bedrock ended before its cells did", 2),
            ("Bedrock ends init", init + "bedrock: cell 0: terminated: x\n" + ended, 0, "a cell failed", 1),
            ("a deadlock", up + good + "bedrock: deadlock: every live cell is waiting\n", 0,
             "Bedrock ended before its cells did", 2),
            ("Bedrock dies after a cell's end", up + good + "bedrock: bug: x\n", 0,
             "Bedrock ended before its cells did", 2),
            ("a client halts it", up + good.replace("exit 0", "exit 1") + "bedrock: halt\n", 0, "halted", 0),
            ("a panic that ends the VM", up + good + "[    1.0] Kernel panic - not syncing: x\n", 0,
             "the guest reset itself", 2),
            ("a panic that hangs it", up + good + "[    1.0] Kernel panic - not syncing: x\n", 60,
             "the guest reset itself", 2),
            ("a number too long to be one", up + "bedrock: cell 0: exit " + "9" * 5000 + ":\n" + everyone, 0,
             "a cell failed", 1)):
        run, words = command(said, stays)
        done = subprocess.run(words, capture_output=True, text=True, timeout=40)
        state = json.loads((run / "state.json").read_text())
        check(f"{what}: {outcome}, {code}", (state.get("outcome"), done.returncode) == (outcome, code), done)

    sys.path.insert(0, str(ROOT / "host/firecracker"))
    from run import CELLS_MAX, Boot
    boot = Boot(argparse.Namespace(dir=bench.tmp / "many"))
    boot.run.mkdir()
    boot.began = 0
    for cell in range(3 * CELLS_MAX):
        boot.read_line(b"bedrock: cell %d: exit 0: exits=1" % cell)
    boot.read_line(b"bedrock: all cells exited")
    check("a guest that names cells forever fills no memory and does not complete",
          len(boot.state["cells"]) == CELLS_MAX + 1 and boot.judge(0) == ("a cell failed", 1), len(boot.state["cells"]))

    async def lives():
        for _ in range(40):
            boot.opened("agent", boot)
            await asyncio.sleep(.01)
        return len(os.listdir("/dev/fd"))
    boot.guest, before = None, len(os.listdir("/dev/fd"))
    check("a guest that starts itself again and again uses up no sockets", asyncio.run(lives()) < before + 10
          and len(list(boot.run.glob("*.sock"))) == 1, "")

    # More than a socket holds and less than the runner does, so that the VM is
    # gone while its last bytes are still in the runner.
    run, words = command(up + good + second + everyone, stays=2, last=150_000)
    vm = subprocess.Popen(words, stdout=subprocess.DEVNULL)
    wait_for(run / "state.json", "peer")
    got = 0
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as slow:
        slow.connect(str(run / "peer.sock"))
        wait_for(run / "state.json", "ended")
        time.sleep(1)
        while data := slow.recv(65536):
            got += len(data)
    check("a slow client gets the peer's last bytes", got == 150_000 and vm.wait(timeout=30) == 0, got)

    run, words = command(up)
    words[words.index("--firecracker") + 1] = "./none"
    done = subprocess.run(words, capture_output=True, text=True, timeout=40)
    check("a missing Firecracker is refused and leaves no RUN", done.returncode == 2 and not run.exists(), done)

    run, words = command(up, stays=60, last=3_000_000, timeout=3)
    vm = subprocess.Popen(words, stdout=subprocess.DEVNULL)
    wait_for(run / "state.json", "started")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stuck:
        stuck.connect(str(run / "peer.sock"))
        check("a client that never reads does not keep the runner", vm.wait(timeout=30) == 3, "")

    run, words = command(up, stays=60, timeout=0)
    vm = subprocess.Popen(words, stdout=subprocess.DEVNULL)
    pid = wait_for(run / "state.json", "bedrock")["vm_pid"]
    vm.kill()
    vm.wait()
    _, words = command("")
    done = subprocess.run(words, capture_output=True, text=True)
    os.kill(pid, signal.SIGKILL)
    check("a VM keeps its store when its runner is killed", done.returncode == 2 and "in use by another boot" in done.stderr, done)

    run, words = command(up, stays=60, timeout=0, agent=True)
    vm = subprocess.Popen(words, stdout=subprocess.PIPE, text=True, start_new_session=True)
    wait_for(run / "state.json", "agent")
    os.killpg(vm.pid, signal.SIGTERM)
    check("a signal to the runner's group is the runner's alone", "halted" in vm.communicate(timeout=30)[0], "")


def service(bench):
    """The compiler image waits for its peer: a running system with no agent."""
    store = bench.store("service")
    run, command = bench.command(store, "compiler.cpio", COMPILER, memory=2048, timeout=0)
    first = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        state = wait_for(run / "state.json", "peer")
        log = (run / "console.log").read_text(errors="replace")
        check("a service without an agent is up and says so", state and "agent" not in state["stages"]
              and "outcome" not in state, log)
        code, _, _, out = bench.boot(store, "hello.cpio", "-- /hello")
        check("a second boot of the same store is refused", code == 2 and "in use by another boot" in out, out)

        one = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        one.settimeout(30)
        one.connect(str(run / "peer.sock"))
        check("the peer stream reaches the cell", one.recv(1) == b"S", "")
        two = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        two.settimeout(30)
        two.connect(str(run / "peer.sock"))
        check("a second client of one stream is turned away", two.recv(1) == b"", "")

        first.send_signal(signal.SIGTERM)
        out, _ = first.communicate(timeout=60)
        check("SIGTERM without a gateway kills the VM and says so", first.returncode == 2 and "killed" in out, out)
    finally:
        if first.poll() is None:
            first.kill()
            first.wait()
    code, state, log, out = bench.boot(store, "hello.cpio", "-- /hello")
    check("the store is free again after the kill", code == 0, log + out)


def push_and_start(bench, run):
    """The CLI hands the worker a program and starts it by the hash of its
    bytes. That names an executable. It says nothing of its source."""
    program = ROOT / "_build/firecracker/programs/tests.hello.main.bin"
    if not (ROOT / "_build/garden").exists() or not program.exists():
        print("     skipped: no garden CLI here")
        return
    link = ROOT / "_build" / f"{bench.tmp.name}.sock"  # where the CLI looks for an instance of this name
    link.symlink_to(run / "agent.sock")

    def garden(op, *words):
        done = subprocess.run([ROOT / "_build/garden", op, "-n", link.stem, "-w", "60", *words], cwd=ROOT, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
        check(f"garden {op}", done.returncode == 0, done.stdout)
        time.sleep(.2)  # the stream takes one client at a time
        return done.stdout

    try:
        digest = hashlib.sha256(program.read_bytes()).hexdigest()
        check("the worker keeps the program by its bytes' hash", digest in garden("push", str(program)), digest)
        out = garden("start", digest, "hello")
        check("Hello exits 0 in the worker", "exited with 0" in out, out)
        out = garden("cells")
        check("the worker has a gateway and no Source or Home", "gateway" in out and "source" not in out
              and "home" not in out, out)
    finally:
        link.unlink()


def halt(bench):
    """A worker, init and a gateway, answers over the boot's agent stream, runs
    a program it is given and halts in order."""
    run, command = bench.command(bench.store("halt"), "service.cpio", GATEWAY, timeout=0)
    vm = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        state = wait_for(run / "state.json", "agent")
        check("the agent stream opens", state and "outcome" not in state, state)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(30)
            client.connect(str(run / "agent.sock"))
            client.sendall(struct.pack("<II8s", 1, 8, b"a boot's"))  # AGENT_PING
            pong = client.recv(16, socket.MSG_WAITALL)
        check("the gateway answers a ping", pong == struct.pack("<II8s", 101, 8, b"a boot's"), pong)
        push_and_start(bench, run)
        time.sleep(.5)  # the runner sees the client go
        vm.send_signal(signal.SIGTERM)
        out, _ = vm.communicate(timeout=60)
        log = (run / "console.log").read_text(errors="replace")
        check("SIGTERM halts the system in order", vm.returncode == 0 and "halted" in out
              and "bedrock: halt" in log, log + out)

        run, command = bench.command(bench.store("halt2"), "service.cpio", GATEWAY, timeout=60)
        vm = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        wait_for(run / "state.json", "agent")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.connect(str(run / "agent.sock"))
            client.sendall(struct.pack("<II", 8, 0))  # AGENT_HALT
            out, _ = vm.communicate(timeout=60)
        check("a client's halt is an orderly end too", vm.returncode == 0 and "halted" in out, out)
    finally:
        if vm.poll() is None:
            vm.kill()
            vm.wait()


def timeout(bench):
    code, state, log, out = bench.boot(bench.store("slow"), "compiler.cpio", COMPILER, memory=2048, timeout=8)
    check("--timeout ends a boot that does not", code == 3 and state["outcome"] == "timeout", log + out)


def visits(bench):
    """A staged G root counts its boots in the one store it is given."""
    if not bench.args.staged:
        print("     skipped: no --staged STORE system=ROOT")
        return
    source, line = bench.args.staged
    store = bench.tmp / "staged"
    shutil.copyfile(source, store)
    for visit in (1, 2):
        code, state, log, out = bench.boot(store, "root.cpio", line)
        root = line.split("=")[1]
        # One self-report, or the store's Bedrock ran in place of the image's.
        check(f"the staged root boots, visit {visit}", code == 0 and f"hosted root visit {visit}\n" in log.replace("\r", "")
              and log.count("this is Bedrock ") == 1 and f"the root {root} in slot trial" in log, log + out)
        print("    ", json.dumps(state["stages"]))
    code, state, log, out = bench.boot(store, "root.cpio", "system=" + "0" * 64)
    check("an unknown root is refused", code == 2 and "hosted root" not in log, log + out)


def uefi(bench):
    """What the stand-in lacks and a sandbox has: UEFI, ACPI and a 16550 on
    PCI. Not Firecracker either. A line with binaries would not do, since
    EDK II's own initrd= lands behind them."""
    qemu = shutil.which("qemu-system-aarch64")
    if not qemu:
        print("     skipped: no qemu-system-aarch64")
        return
    firmware = Path(qemu).resolve().parents[1] / "share/qemu/edk2-aarch64-code.fd"
    done = subprocess.run(
        [qemu, "-machine", "virt,accel=hvf,gic-version=3,acpi=on", "-cpu", "host", "-m", "256", "-no-reboot",
         "-display", "none", "-monitor", "none", "-nic", "none", "-serial", "none", "-chardev", "stdio,id=c",
         "-device", "pci-serial,chardev=c", "-device", "virtio-rng-pci", "-bios", firmware,
         "-drive", f"if=none,id=d,format=raw,file={bench.store('uefi')}", "-device", "virtio-blk-pci,drive=d",
         "-kernel", bench.args.bundle / "Image", "-initrd", bench.args.bundle / "root.cpio",
         "-append", "console=ttyS0 panic=1"],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=90)
    for what, text in (("UEFI", "efi: EFI v2"), ("ACPI's PCIe root", "ACPI: MCFG table detected"),
                       ("ttyS0 on PCI", "[ttyS0] enabled"), ("Bedrock and its store", "bedrock: store: formatted"),
                       ("power off", "reboot: Power down")):
        check(f"{what}, in QEMU", done.returncode == 0 and text in done.stdout, done.stdout + done.stderr)


def batch(bench):
    """The ordinary batch driver through the runner's peer socket, against
    the same batch in its own VM on this Mac."""
    driver = [sys.executable, ROOT / "tools/native-build.py", "--jobs", "1", "--tree", ROOT / "src",
              "--inputs", ROOT / "_build/native"]
    run, command = bench.command(bench.store("batch"), "compiler.cpio", COMPILER, memory=2048, timeout=180)
    vm = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        # The driver comes before the guest opens its port and has to wait.
        check("the runner is up", wait_for(run / "state.json", "started"), "")
        subprocess.run([*driver, "--connect", run / "peer.sock", "--out", bench.tmp / "hosted", *ROOTS], check=True)
        out, _ = vm.communicate(timeout=30)
        check("the compiler image finishes in order", vm.returncode == 0, out)
    finally:
        if vm.poll() is None:
            vm.kill()
            vm.wait()
    subprocess.run([*driver, "--out", bench.tmp / "local", *ROOTS], check=True)
    for root in ROOTS:
        hosted, local = ((bench.tmp / where / f"{root}.bin").read_bytes() for where in ("hosted", "local"))
        check(f"{root}: {len(hosted)} bytes, the same as built locally", hosted == local, "")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--vmm")
    parser.add_argument("--kvm", action="store_true")
    parser.add_argument("--bundle", type=Path, default=ROOT / "_build/firecracker/bundle")
    parser.add_argument("--staged", nargs=2, metavar=("STORE", "LINE"), help="what stage.py made and printed")
    parser.add_argument("case", nargs="*", help="one or more of the functions above. All if none.")
    args = parser.parse_args()
    args.vmm = args.vmm or build_standin()
    cases = {"hello": hello, "failures": failures, "outcomes": outcomes, "service": service, "timeout": timeout,
             "halt": halt, "visits": visits, "batch": batch, "uefi": uefi}
    # A Unix socket's path is short, and TMPDIR's on a Mac is not.
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gfc-") as tmp:
        bench = Bench(args, Path(tmp))
        for name in args.case or cases:
            print(name, flush=True)
            cases[name](bench)


if __name__ == "__main__":
    main()
