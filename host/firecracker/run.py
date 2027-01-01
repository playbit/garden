#!/usr/bin/env python3
"""Boot one Garden with Firecracker and report how it ended.

python3 run.py --dir RUN --store STORE [--kvm] KERNEL INITRAMFS [LINE]

Runs on the Linux parent with its stock Python (3.9 or later). It is the
only owner of the VM. Without --kvm the VM is a Nitro Sandbox in direct mode:
the parent can read its memory. Use it for our own trusted jobs only.

RUN is a new directory, private to this boot:
  console.log   everything the guest printed
  state.json    when the guest reached each stage, then the outcome
  agent.sock    the guest's agent stream, raw cell/agent.h records
  peer.sock     the guest's peer stream, bytes the cells frame themselves
  <life>.sock   the same two, each for one life of the guest alone. A guest
                that starts itself again gets others, named in state.json.
  lock          held while this runner lives
The agent stream is shared by up to 32 clients (agentport.py), the peer stream
has one at a time. Both go with the boot, so a client of an earlier boot
cannot reach a later one. Who must not reach a later life of the same boot
either connects to <life>.sock.

STORE is an existing raw file or block device. It stays locked while any
process of this boot lives. LINE is Bedrock's options, then -- and binaries,
in one argument: "peer=0 first=1 -- /batch /first".

Exit 0 when Bedrock ran and every cell exited 0, 1 when a cell did not,
2 when the boot failed or the host could not run it and 3 at --timeout.
SIGTERM asks a gateway to halt the system before it kills the VM. SIGUSR1
kills it at once.
"""
import argparse
import asyncio
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import sys
import time

from agentport import AgentPort

AGENT, PEER = 7001, 7002  # PORT_VSOCK + the port's number, bedrock/port.c
STORE_MIN = 65536 * 4096  # OSTORE_DEVICE_MIN pages, lib/ostore.h
HALT_SECONDS = 10
CONSOLE_MAX = 64 << 20  # a guest that prints forever cannot fill the parent's disk
CELLS_MAX = 8192  # cell numbers noted, about 3.5 GiB of live cells: any cell can print such lines
KERNEL = re.compile(rb"^\[ *\d+\.\d+\] ")
# A sandbox goes away when its guest powers off. Its reset, which also follows
# a panic, left the VM hanging on Firecracker 1.19, so the runner ends that one.
RESET = re.compile(rb"^\[ *\d+\.\d+\] (Kernel panic - not syncing|reboot: Restarting system)")
RESET_SECONDS = 2  # for the rest of the kernel's report, after panic=1
# Bedrock's lines can follow a cell's own last words on one line. A cell that
# started and has no exit line was ended by Bedrock, for one of many reasons.
CELL_START = re.compile(rb"bedrock: cell (\d{1,9}): .+, \d+ bytes at 0x")
CELL_EXIT = re.compile(rb"bedrock: cell (\d{1,9}): exit (-?\d{1,9}): exits=")
CELL_INIT = re.compile(rb"bedrock: cell (\d{1,9}) is init: ")
BEDROCK_END = re.compile(rb"bedrock: (halt|all cells exited|init (?:of .+ )?ended: the run ends)$")
BEDROCK_AGAIN = re.compile(rb"bedrock: [^:]+: restarting$")
DRAIN_SECONDS = 10  # for a client to read the guest's last bytes


class Failure(Exception):
    """The host cannot start this boot."""


class PeerPort:
    """The guest's peer stream, for one client at a time. The guest's end stays
    open for the whole boot: Bedrock takes a closed port for a host that will be
    back and polls it."""

    def __init__(self, on_open):
        self.on_open = on_open
        self.guest = self.client = None
        self.changed = asyncio.Condition()
        self.done = asyncio.Event()  # no guest's stream is on, and its client has the rest
        self.done.set()

    async def wake(self):
        async with self.changed:
            self.changed.notify_all()

    async def from_guest(self, reader, writer):
        # A Bedrock that starts itself again connects again. A client of its
        # last life must not go on with the new one. One that came before the
        # guest's first is waiting for this.
        if self.guest and self.client:
            self.client.close()
            self.client = None
        self.guest = writer
        self.done.clear()
        self.on_open()
        await self.wake()
        try:
            while True:
                data = await reader.read(65536)
                if not data:
                    break
                async with self.changed:
                    await self.changed.wait_for(lambda: self.client or self.guest is not writer)
                if self.guest is not writer:
                    break
                client = self.client
                try:
                    client.write(data)
                    await client.drain()
                except (AttributeError, ConnectionError):
                    pass  # it left with this in flight, as on vzrun's ports
        except ConnectionError:
            pass
        finally:
            writer.close()
            last, client = self.guest is writer, self.client
            if last:
                self.guest = None
                if client:
                    client.close()
        # Not in the finally: a runner that ends waits for nobody here.
        if last:
            if client:
                await asyncio.gather(client.wait_closed(), return_exceptions=True)
            self.done.set()

    async def from_client(self, reader, writer):
        if self.client:
            writer.close()
            return
        self.client = writer
        await self.wake()
        try:
            while not self.guest:  # early, and it may leave again before the guest is there
                if reader.at_eof():
                    return
                await asyncio.sleep(.05)
            while True:
                data = await reader.read(65536)
                if not data or self.client is not writer or not self.guest:
                    break
                self.guest.write(data)
                await self.guest.drain()
        except ConnectionError:
            pass
        finally:
            writer.close()
            if self.client is writer:
                self.client = None


async def drain(port):
    """What the guest sent last is still on its way to a slow client."""
    if isinstance(port, PeerPort) and not port.client:
        return  # what nobody has read, nobody will
    try:
        await asyncio.wait_for(port.done.wait(), DRAIN_SECONDS)
    except asyncio.TimeoutError:
        pass


def open_store(path):
    """Open the one store and lock it. Firecracker inherits the descriptor,
    so the lock outlives a killed runner for as long as its VM does."""
    try:
        fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError as error:
        raise Failure(f"store: {error}") from None
    kind = os.fstat(fd).st_mode
    if not stat.S_ISREG(kind) and not stat.S_ISBLK(kind):
        raise Failure(f"store: {path} is neither a file nor a block device")
    size = os.lseek(fd, 0, os.SEEK_END)
    if size < STORE_MIN:
        raise Failure(f"store: {path} has {size} bytes, Garden needs {STORE_MIN}")
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise Failure(f"store: {path} is in use by another boot") from None
    return fd


def configuration(args, run):
    """https://github.com/firecracker-microvm/firecracker/blob/main/docs/nitro-sandboxes/features.md"""
    config = {
        "boot-source": {
            "kernel_image_path": str(args.kernel.resolve()),
            "initrd_path": str(args.initramfs.resolve()),
            # panic=1: a kernel that cannot go on ends the VM instead of hanging it.
            "boot_args": ("console=ttyS0 panic=1 driver_async_probe=virtio-pci " + args.line).strip(),
        },
        "machine-config": {"vcpu_count": args.cpus, "mem_size_mib": args.memory},
        # The default cache type drops the guest's flushes, and with them
        # every promise Bedrock makes about a commit.
        "drives": [{
            "drive_id": "store", "path_on_host": str(args.store.resolve()),
            "is_root_device": False, "is_read_only": False, "cache_type": "Writeback",
        }],
        "vsock": {"guest_cid": 3, "uds_path": str(run / "v.sock")},
        "entropy": {},
    }
    if not args.kvm:
        # A sandbox has a console only in debug mode, and confidential mode
        # needs virtio drivers this kernel does not have.
        config["enclave"] = {"direct_mode": True, "debug_mode": True}
    return config


class Boot:
    def __init__(self, args):
        self.args, self.run = args, args.dir.resolve()
        self.state = {"runner_pid": os.getpid(), "stages": {}, "cells": {}, "lives": {}}
        self.listeners = {}
        self.vm = None
        self.stopping = None
        self.end = None  # Bedrock's last word, one of BEDROCK_END's, or reset for the kernel's
        self.init = None

    def stage(self, name):
        stages = self.state["stages"]
        if name not in stages:
            stages[name] = round(time.monotonic() - self.began, 4)
            self.save()

    def opened(self, name, stream):
        """The guest opened a port, so this is a life of its own. The socket
        accepts for this one stream: when that ends, it reaches nobody."""
        guest, life = stream.guest, os.urandom(16).hex()

        async def client(reader, writer):
            if stream.guest is guest:
                await stream.from_client(reader, writer)
            else:
                writer.close()

        if last := self.listeners.get(name):
            last.add_done_callback(lambda task: task.result().close())
            (self.run / f"{self.state['lives'][name]}.sock").unlink()
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(self.run / f"{life}.sock"))
        listener.listen()
        self.listeners[name] = asyncio.ensure_future(asyncio.start_unix_server(client, sock=listener))
        self.state["lives"][name] = life
        self.save()
        self.stage(name)

    def save(self):
        part = self.run / ".state.json"
        part.write_text(json.dumps(self.state, indent=1) + "\n")
        part.replace(self.run / "state.json")

    async def console(self, stream):
        """Keep the console and note what it says. The guest's exit status
        does not leave the VM any other way."""
        size, line = 0, b""
        with (self.run / "console.log").open("wb") as log:
            while True:
                data = await stream.read(65536)
                if not data:
                    break
                if size < CONSOLE_MAX:
                    log.write(data[:CONSOLE_MAX - size])
                    log.flush()
                size += len(data)
                *lines, line = (line + data).split(b"\n")
                line = line[-4096:]
                for text in lines:
                    self.read_line(text.strip(b"\r"))

    def read_line(self, text):
        if KERNEL.match(text):
            self.stage("kernel")
            if RESET.match(text) and self.end != "reset":
                self.end = "reset"
                asyncio.get_running_loop().call_later(RESET_SECONDS, self.stop, "reset")
        if b"bedrock: " not in text:
            return
        self.stage("bedrock")
        # A line after the last one tells of a flush that failed. A cell's own
        # end takes no lock in Bedrock and may come late.
        if self.end != "reset" and b"bedrock: cell " not in text:
            self.end = None
        cells = self.state["cells"]
        if start := CELL_START.search(text):
            self.note(start[1].decode(), "started")
        elif ended := CELL_EXIT.search(text):
            self.note(ended[1].decode(), int(ended[2]))
        elif init := CELL_INIT.search(text):
            self.init = init[1].decode()
        elif end := BEDROCK_END.search(text):
            self.end = end[1].decode()
        elif BEDROCK_AGAIN.search(text):
            cells.clear()

    def note(self, cell, what):
        cells = self.state["cells"]
        if cell in cells or len(cells) < CELLS_MAX:
            cells[cell] = what
        else:
            cells["more"] = "started"  # nobody knows how those ended, so this run does not complete

    def stop(self, why):
        if not self.stopping or why == "cut":  # which does not wait for a halt
            self.stopping = why
            if self.vm:  # else main does it, once there is one
                asyncio.ensure_future(self.end_vm())

    async def end_vm(self):
        """Halt in order through the gateway if there is one, else kill."""
        if self.stopping == "halt" and self.agent.halt():
            try:
                await asyncio.wait_for(asyncio.shield(self.vm.wait()), HALT_SECONDS)
                return
            except asyncio.TimeoutError:
                pass
        self.state["killed"] = True
        if self.vm.returncode is None:
            self.vm.kill()

    async def start(self):
        args, run = self.args, self.run
        if args.until and time.time() >= args.until:
            raise Failure("--until: that time is over")
        if len(str(run / f"{'0' * 32}.sock")) > 100:
            raise Failure(f"--dir: {run} is too long for a Unix socket")
        for path in (args.kernel, args.initramfs):
            if not path.is_file():
                raise Failure(f"{path}: no such file")
        if not shutil.which(args.firecracker):
            raise Failure(f"{args.firecracker}: no such program")
        store = open_store(args.store)
        try:
            run.mkdir(mode=0o700)
        except OSError as error:
            raise Failure(f"--dir: {error}") from None
        self.save()  # who holds the lock, before it is held
        self.lock = open(run / "lock", "w")
        fcntl.flock(self.lock, fcntl.LOCK_EX)
        config = run / "config.json"
        config.write_text(json.dumps(configuration(args, run), indent=1) + "\n")
        self.agent = AgentPort(lambda: self.opened("agent", self.agent))
        self.peer = PeerPort(lambda: self.opened("peer", self.peer))
        # The guest finds these when it opens its ports, so they come first.
        for port, name, stream in ((AGENT, "agent", self.agent), (PEER, "peer", self.peer)):
            await asyncio.start_unix_server(stream.from_guest, run / f"v.sock_{port}")
            await asyncio.start_unix_server(stream.from_client, run / f"{name}.sock")
        self.began, self.state["began"] = time.monotonic(), time.time()
        try:
            self.vm = await asyncio.create_subprocess_exec(
                # The kernel's virtio is on PCI, which a sandbox always has.
                args.firecracker, *(["--enable-pci"] if args.kvm else []), "--no-api", "--config-file", str(config),
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT, pass_fds=(store,),
                start_new_session=True)  # a Ctrl-C is for the runner, which halts the guest
        except OSError as error:
            raise Failure(f"{args.firecracker}: {error}") from None
        finally:
            os.close(store)
        self.state["vm_pid"] = self.vm.pid
        self.stage("started")

    async def main(self):
        loop = asyncio.get_running_loop()
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            if signal.getsignal(number) != signal.SIG_IGN:  # as nohup leaves SIGHUP
                loop.add_signal_handler(number, self.stop, "halt")
        loop.add_signal_handler(signal.SIGUSR1, self.stop, "cut")
        await self.start()
        turns = asyncio.ensure_future(self.agent.watch())
        try:
            if self.stopping:
                asyncio.ensure_future(self.end_vm())
            if self.args.timeout:
                loop.call_later(self.args.timeout, self.stop, "timeout")
            if self.args.until:
                loop.call_later(max(0, self.args.until - time.time()), self.stop, "halt")
            # A console that cannot be kept ends the boot too.
            _, status = await asyncio.gather(self.console(self.vm.stdout), self.vm.wait())
            self.stage("ended")
            await asyncio.gather(drain(self.agent), drain(self.peer))
            outcome, code = self.judge(status)
            self.state.update(outcome=outcome, vmm_status=status)
            self.save()
            return outcome, code
        finally:
            turns.cancel()
            if self.vm.returncode is None:
                self.vm.kill()

    def judge(self, status):
        """Firecracker ends with 0 whenever the guest powers off, and Bedrock
        powers off after a failure too. Only its own last line says that the
        cells had their end."""
        cells = self.state["cells"]
        if self.end and self.end.startswith("init "):  # its word alone, as in Bedrock's own code
            cells = {name: end for name, end in cells.items() if name == self.init}
        if self.stopping == "timeout":
            return "timeout", 3
        if self.state.get("killed") and self.stopping != "reset":
            return "killed", 2
        if "bedrock" not in self.state["stages"]:
            return "Bedrock never started", 2
        if self.end == "reset":
            return "the guest reset itself", 2
        if status:
            return "Firecracker failed", 2
        if self.end == "halt":
            return "halted", 0
        if self.end is None or not cells:
            return "Bedrock ended before its cells did", 2
        if any(cells.values()):
            return "a cell failed", 1
        return "completed", 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", type=Path, required=True, help="a new directory for this boot")
    parser.add_argument("--store", type=Path, required=True)
    parser.add_argument("--memory", type=int, default=256, help="MiB, which a sandbox reserves whole")
    parser.add_argument("--cpus", type=int, default=1, choices=range(1, 5), help="4 is CONFIG_NR_CPUS")
    parser.add_argument("--timeout", type=float, default=120, help="seconds, 0 for a service")
    parser.add_argument("--until", type=float, help="when the guest halts in order, in seconds since 1970")
    parser.add_argument("--kvm", action="store_true", help="a microVM on /dev/kvm, for a test without Nitro")
    parser.add_argument("--firecracker", default="firecracker")
    parser.add_argument("kernel", type=Path)
    parser.add_argument("initramfs", type=Path)
    parser.add_argument("line", nargs="?", default="")
    args = parser.parse_args()
    boot = Boot(args)
    try:
        outcome, code = asyncio.run(boot.main())
    except (Failure, OSError) as error:
        print(f"run.py: {error}", file=sys.stderr)
        return 2
    print(f"run.py: {outcome}, {json.dumps(boot.state)}")
    return code


if __name__ == "__main__":
    raise SystemExit(main())
