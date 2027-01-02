#!/usr/bin/env python3
"""playbit.host/1: Garden workers for accounts (docs/hosting.md).

python3 service.py HOME CONFIG SOCKET

Runs on the Linux parent with its stock Python (3.9 or later). The AP connects
to SOCKET once for each stream it opened and says whose it is. Whoever can
connect can name any account, so nothing but the AP may reach that path.

HOME has the ledger and a directory a worker. Each worker is one systemd unit
with run.py and its VM in it. The unit ends both at the deadline, whether or
not this service or run.py still lives. A service that starts again reads the
ledger, looks at the units and goes on.
"""
import asyncio
import contextlib
import fcntl
import json
import os
from pathlib import Path
import pwd
import select
import shutil
import socket
import struct
import sys
import time

from agentport import COMPLETED as AGENT_COMPLETED
from agentport import DONE as AGENT_DONE
from agentport import ERROR as AGENT_ERROR
from agentport import E_LATE, PING, PONG, RECORD_MAX, START, START_WATCH, STARTED, WAITING as AGENT_WAITING, read_record
from boots import orphan, running, state
import hosting
from hosting import (
    ACQUIRE, AGENT, ALLOCATION, BOOTING, COMPLETED, CONNECT, DONE, E_BOOTING, E_BUSY, E_ENDED, E_MALFORMED, E_NONE,
    E_REFUSED, E_STALE, EXPIRED, FAILED, GUEST, IDLE, INSPECT, INSPECTED, LAUNCH, LAUNCHED, LIST, LOST, NEVER, OK, OUTPUT,
    PEER, PENDING, READY, REFUSED, RELEASE, RELEASED, REQUESTS, STOPPING, UNKNOWN, WAITING, WATCHED, record)
from ledger import WAIT, Ledger, now, usage

HERE = Path(__file__).resolve().parent
BOUNDARY = 1  # what the AP says first, before the account
OPENED, DENIED, BUSY = b"\x41", b"\x43", b"\x44"
STREAMS_MAX = 8  # open streams of one account
# What a client sent and nobody took: a whole batch for the compiler, whose
# source comes at once. Past it the client waits, and the AP ends a stream
# that is not read for 5 s.
UNREAD_MAX = 16 << 20
# The same before the stream is a guest's, where a client has nothing to send
# ahead of an answer. One that does is ended and does not wait: what carries the
# AP's stream from another machine says that it is over only behind all its bytes.
REQUESTS_MAX = 64 << 10
BOOT_SECONDS, STOP_SECONDS = 60, 15  # run.py gives the guest 10 to halt
SEEN_SECONDS = 10  # how much of its use a parent that loses power can forget
CONSOLE_KEPT = 64 << 10  # of a worker that is gone. While it runs, run.py keeps 64 MiB.
STORE = 256 << 20  # run.py's STORE_MIN. A disposable worker's is sparse and goes with it.
# What a client may ask the worker's gateway itself. A start is a LAUNCH and an
# end a RELEASE, or this service would not know of them. The boot space, pins
# and the account's setup are nobody's on a disposable worker.
STOP, CELLS, CAPS, TREE, SPACES, PUSH, BINARIES, PAUSE, RESUME, LOG = 4, 5, 6, 7, 9, 10, 14, 30, 31, 36
PASSED = {PING, STOP, CELLS, CAPS, TREE, SPACES, PUSH, BINARIES, PAUSE, RESUME, LOG}
AGENT_E_TYPE = 1
AGENT_CELL = 102
CELLS_FREE = (0, 3)  # SYS_CELL_STATE_FREE and _DONE. A paused or waiting cell lives.
CELL_DISCARD = 4  # the one START flag a client may set. The others grant what a worker does not have.
LOG_DATA, LOG_LIVE = 127, 256  # cell/agent.h, cell/sys.h


def say(text):
    print(f"service: {text}", file=sys.stderr, flush=True)


async def tool(*words):
    process = await asyncio.create_subprocess_exec(
        *map(str, words), stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.STDOUT)
    out, _ = await process.communicate()
    return process.returncode, out.decode(errors="replace").strip()


class Incoming:
    """A client's bytes. They are read ahead, so the AP does not wait for us and
    the end of the stream is known at once, whatever else goes on."""

    def __init__(self, reader, writer):
        self.data, self.more, self.ended = bytearray(), asyncio.Event(), asyncio.Event()
        self.writer = writer
        self.guests = False  # from CONNECT's answer on
        self.poll = select.poll()
        self.poll.register(writer.get_extra_info("socket").fileno(), select.POLLHUP | getattr(select, "POLLRDHUP", 0))
        self.task = asyncio.ensure_future(self.pump(reader))

    async def pump(self, reader):
        try:
            while True:
                while self.guests and len(self.data) >= UNREAD_MAX and not self.hung_up():
                    await asyncio.sleep(.05)
                data = await reader.read(65536)
                if not data:
                    break
                self.data += data
                if not self.guests and len(self.data) > REQUESTS_MAX:
                    break
                self.more.set()
        except ConnectionError:
            pass
        self.ended.set()
        self.more.set()

    @property
    def end(self):
        return self.ended.is_set()

    async def take(self, size):
        while len(self.data) < size:
            if self.end:
                raise EOFError
            self.more.clear()
            await self.more.wait()
        data = bytes(self.data[:size])
        del self.data[:size]
        return data

    async def some(self):
        return await self.take(1) + await self.take(min(len(self.data), 65536))

    async def record(self, most):
        kind, size = struct.unpack("<II", await self.take(8))
        if size > most:
            raise EOFError  # nothing after it could be told apart
        return kind, await self.take(size)

    def left(self):
        """The AP closes a stream whose account is no longer admitted. What it
        had sent before may still be here, and must not have an effect."""
        return self.end or self.writer.is_closing() or self.hung_up()

    def hung_up(self):
        return bool(self.poll.poll(0))


BROKEN = (EOFError, OSError, ValueError, OverflowError, struct.error)  # a guest that ended, or that speaks no sense


class Guest:
    """A connection to the agent port of one life of a guest."""

    @classmethod
    async def open(cls, run, life):
        self = cls()
        self.reader, self.writer = await asyncio.open_unix_connection(str(run / f"{life}.sock"))
        return self

    def send(self, kind, payload=b""):
        self.writer.write(hosting.record(kind, payload))

    async def read(self):
        while True:
            kind, data = await read_record(self.reader)
            if data is None:
                raise EOFError
            if kind != AGENT_WAITING:
                return kind, data[8:]

    async def ping(self):
        self.send(PING, b"hosting\0")
        return await self.read() == (PONG, b"hosting\0")

    async def cells(self):
        """The live cells, {struct agent_target: name}. The gateway answers in
        turn, so what a START before this made is among them."""
        self.send(CELLS)
        live = {}
        while True:
            kind, part = await self.read()
            if kind == AGENT_CELL:
                index, state_, _, _, _, incarnation, name = struct.unpack_from("<IIqQQQ192s", part)
                if state_ not in CELLS_FREE:
                    live[struct.pack("<IIQ", index, 0, incarnation)] = hosting.text(name)
            elif kind == AGENT_DONE:
                return live
            else:
                raise EOFError

    async def log(self, target):
        """struct sys_log_header and the cell's last output, or None once
        the guest has dropped it (docs/m6.md 6). It outlives the cell."""
        self.send(LOG, target)
        data = b""
        while True:
            kind, part = await self.read()
            if kind == LOG_DATA:
                data += part
            elif kind in (AGENT_DONE, AGENT_ERROR):
                good = kind == AGENT_DONE and struct.unpack_from("<q", part, 8)[0] == len(data) >= 16
                return data if good else None

    def close(self):
        self.writer.close()


class Service:
    def __init__(self, home, config):
        self.home, self.config = home, config
        self.ledger = Ledger(home / "ledger", config)
        self.changed = asyncio.Event()
        self.streams = {}  # account: how many are open
        self.pushed = {}  # allocation: when a client last gave it a part of a binary
        self.quiet = {}  # allocation: its boot, how often it was launched in, and since when it has no work
        self.clients = {}  # allocation: the writers of the streams connected to its guest
        self.tasks = set()

    def spawn(self, work):
        task = asyncio.ensure_future(work)
        self.tasks.add(task)
        task.add_done_callback(self.finished)

    def finished(self, task):
        self.tasks.discard(task)
        if not task.cancelled() and task.exception():
            # A keeper or a watch that is gone leaves its record behind. A new
            # service picks it up, this one would not.
            say(f"ends, {task.exception()!r}")
            os._exit(1)

    def notify(self):
        self.changed.set()
        self.changed = asyncio.Event()

    def recover(self):
        for row in self.ledger.held():
            self.spawn(self.keep(row["id"], fresh=False))
        for launch in self.ledger.unsettled():
            self.spawn(self.watch(launch))
        self.spawn(self.sweep())

    # ---- one worker ----

    def run(self, allocation):
        return self.home / allocation.hex() / "r"

    @staticmethod
    def unit(allocation):
        return f"garden-{allocation.hex()}.service"

    async def boot(self, row):
        """Ask systemd for the worker. False if there was no answer that it runs."""
        home, system = self.home / row["id"].hex(), self.config["systems"][row["system"]]
        home.mkdir(mode=0o700)
        if "instance" in system:
            disk = system["instance"]["store"]  # it stays, and run.py refuses one that is in use
        else:
            disk = home / "store"
            with open(disk, "xb") as store:
                store.truncate(STORE)
        left = (row["deadline"] - now()) / 1000
        if left <= 0:
            return False
        # run.py halts the guest at the deadline, which flushes, and starts none
        # after it. RuntimeMaxSec is for a run.py that does not. It counts from
        # when systemd got to start the unit. KillMode=mixed: then run.py alone
        # gets SIGTERM, and what still lives after that is killed. If
        # run.py dies, the VM is what is left of the unit, and is killed at once.
        code, out = await tool(
            "systemd-run", "--quiet", f"--unit={self.unit(row['id'])}", "-p", f"RuntimeMaxSec={left:.3f}",
            "-p", "KillMode=mixed", "-p", f"TimeoutStopSec={STOP_SECONDS}", "-p", f"StandardOutput=file:{home / 'said'}",
            "-p", "StandardError=inherit", sys.executable, HERE / "run.py", "--dir", home / "r", "--store", disk,
            "--memory", row["memory"] >> 20, "--cpus", row["vcpus"], "--timeout", 0,
            "--until", row["deadline"] / 1000, *self.config.get("run", []),
            HERE / "Image", HERE / system["initramfs"], system["line"])
        if code:
            say(f"{row['id'].hex()}: systemd-run: {out}")
        return code == 0

    def fence(self, allocation):
        """run.py makes its own directory and refuses one that exists. So once
        this made it, no start of this boot that is still under way can win."""
        (self.home / allocation.hex()).mkdir(mode=0o700, exist_ok=True)
        try:
            self.run(allocation).mkdir()
        except FileExistsError:
            return False
        return True

    async def keep(self, allocation, fresh):
        """Follow one worker until it is gone. This task alone moves its record,
        but for a client's RELEASE, which it finds there. After a restart of
        this service it starts from the same two things, record and VM."""
        name, run = allocation.hex(), self.run(allocation)
        row = self.ledger.get(allocation)
        port = row["port"]
        if row["state"] == BOOTING and not (fresh and await self.boot(row)) and self.fence(allocation):
            self.close(allocation, FAILED)
        booted = now()
        while True:
            row = self.ledger.get(allocation)
            if row["state"] in (BOOTING, READY):
                life = state(run).get("lives", {}).get(port)
                known = row["boot"].hex() if row["boot"] else None
                if (at := await self.over(allocation)) is not None:
                    self.close(allocation, *self.why(row, run, at))
                elif now() >= row["deadline"]:
                    self.close(allocation, EXPIRED)
                elif row["state"] == BOOTING and now() > booted + BOOT_SECONDS * 1000:
                    self.close(allocation, FAILED)
                elif life and life != known and (management := await self.answers(row, life)) is not None:
                    if known:
                        self.disconnect(allocation)
                        self.ledger.restarted(allocation, bytes.fromhex(life), management)
                    else:
                        self.ledger.ready(allocation, bytes.fromhex(life), management)
                    say(f"{name}: ready, life {life}")
                    self.notify()
                elif row["state"] == BOOTING:
                    await asyncio.sleep(.1)
                else:
                    if now() - row["seen"] >= SEEN_SECONDS * 1000:
                        self.ledger.seen(allocation)
                    if not row["management"] or not await self.idle(row):
                        await asyncio.sleep(.25)
                continue
            if row["state"] == STOPPING:
                self.fence(allocation)
                await tool("systemctl", "stop", self.unit(allocation))
                if not await self.gone(allocation):
                    say(f"{name}: does not end and keeps its capacity")
                    await asyncio.sleep(1)
                    continue
                await tool("systemctl", "reset-failed", self.unit(allocation))
                (self.home / name / "store").unlink(missing_ok=True)
                self.shorten(run / "console.log")
                self.ledger.freed(allocation)
                for each in (self.quiet, self.pushed):
                    each.pop(allocation, None)
                self.notify()
                say(f"{name}: gone, {self.ledger.get(allocation)['reason']}")
            return

    def close(self, allocation, reason, at=None):
        """No more work, then no more clients. What stops the VM comes after."""
        self.ledger.close(allocation, reason, at)
        self.disconnect(allocation)
        self.notify()

    def disconnect(self, allocation):
        for writer in self.clients.pop(allocation, ()):
            writer.close()

    async def ask(self, row, life, question):
        """The answer of this life of its guest, or None."""
        try:
            guest = await Guest.open(self.run(row["id"]), life)
        except OSError:
            return None
        try:
            return await asyncio.wait_for(question(guest), 5)
        except (*BROKEN, asyncio.TimeoutError):
            return None
        finally:
            guest.close()

    async def answers(self, row, life):
        """None until the guest serves. Then the cells that are not work, of an
        instance that can stop by itself, and nothing of any other."""
        if row["port"] != "agent":
            return b""  # the guest opened it, and its first client is the one to speak
        if not await self.ask(row, life, Guest.ping):
            return None
        # The configuration is the only one to know what manages it, and may have changed.
        instance = self.config["systems"].get(row["system"], {}).get("instance")
        if row["idle"] is None or not instance:
            return b""
        cells = await self.ask(row, life, Guest.cells)
        if cells is None:
            return None
        # No client reached it yet. If more runs than manages it, some of that
        # is work, and nobody here knows when it ends.
        if sorted(cells.values()) != sorted(instance["management"]):
            say(f"{row['id'].hex()}: stays up, it has {sorted(cells.values())}")
            return b""
        return b"".join(cells)

    async def empty(self, row):
        """True if nothing lives in it but what manages it: no program, none
        that one left behind, asleep or paused, and no start still under way."""
        cells = await self.ask(row, row["boot"].hex(), Guest.cells)
        management = {row["management"][at:at + 16] for at in range(0, len(row["management"]), 16)}
        return cells is not None and cells.keys() <= management

    async def idle(self, row):
        """Stop an instance some time after its last work. True if it did."""
        launched, unsettled = self.ledger.work(row["id"])
        pushed = self.pushed.get(row["id"], 0)
        this, (last, since) = (row["boot"], launched), self.quiet.pop(row["id"], (None, 0))
        if unsettled:
            return False
        if this != last or now() - max(since, pushed) >= row["idle"]:
            if not await self.empty(row):
                await asyncio.sleep(.75)
                return False
            if this == last:
                # Only a LAUNCH makes work out of none, and a PUSH tells of one
                # to come. So if none came while the guest answered, it is
                # still empty. From here to the end of close() nothing else
                # runs, and after it none is taken.
                row = self.ledger.get(row["id"])
                if row["state"] == READY and (row["boot"], *self.ledger.work(row["id"])) == (*this, 0) \
                        and self.pushed.get(row["id"], 0) == pushed:
                    self.close(row["id"], IDLE)
                return True
            since = now()
        self.quiet[row["id"]] = this, since
        return False

    async def over(self, allocation):
        """When its unit ended, and None while the runner lives or systemd may
        yet start it. A unit that ended well is forgotten, and that is 0."""
        if running(self.run(allocation)):
            return None
        _, said = await tool("systemctl", "show", "--property=ActiveState,InactiveEnterTimestampMonotonic",
                             self.unit(allocation))
        said = dict(line.split("=", 1) for line in said.splitlines() if "=" in line)
        if said.get("ActiveState") not in ("inactive", "failed"):
            return None
        at = int(said.get("InactiveEnterTimestampMonotonic", 0)) // 1000
        return at and now() - max(0, int(time.clock_gettime(time.CLOCK_MONOTONIC) * 1000) - at)

    async def gone(self, allocation):
        """Its runner's lock, its unit, its VM and its store's lock, which the
        VM inherits: all four, before anybody else gets its place."""
        if await self.over(allocation) is None or await asyncio.to_thread(orphan, self.run(allocation)):
            return False
        try:
            with open(self.home / allocation.hex() / "store") as store:
                fcntl.flock(store, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except FileNotFoundError:
            pass
        except BlockingIOError:
            return False
        return True

    @staticmethod
    def shorten(console):
        with contextlib.suppress(FileNotFoundError), open(console, "r+b") as f:
            size = f.seek(0, 2)
            f.seek(max(0, size - CONSOLE_KEPT))
            end = f.read()
            f.seek(0)
            f.write(end)
            f.truncate()

    def why(self, row, run, at):
        """(reason, when) of a worker that ended without being told to by us."""
        said = state(run)
        if ended := said.get("stages", {}).get("ended"):
            at = int((said["began"] + ended) * 1000)
        # Neither systemd nor run.py knows of its end: the parent itself went
        # down, some time after this service last saw the worker.
        at = at or row["seen"] or row["created"]
        if at >= row["deadline"] - 1000:
            return EXPIRED, at
        if row["state"] == BOOTING:
            return FAILED, at
        return (GUEST if said.get("outcome", "killed") != "killed" else LOST), at

    # ---- one launch ----

    async def watch(self, launch):
        """Send the START at most once and keep its end. This belongs to the
        service: who asked may be long gone."""
        run, life = self.run(launch["allocation"]), launch["boot"].hex()
        target, guest = launch["target"], None
        try:
            if launch["state"] == WAITING:
                with contextlib.suppress(OSError):
                    guest = await Guest.open(run, life)
                if not guest or not self.ledger.dispatch(launch):
                    self.ledger.settle(launch, NEVER)
                    return
                self.notify()
                start = bytearray(launch["start"])
                struct.pack_into("<I", start, 32, struct.unpack_from("<I", start, 32)[0] | START_WATCH)
                guest.send(START, bytes(start))
                while True:
                    kind, data = await guest.read()
                    if kind == STARTED:
                        if len(data) != 16:  # struct agent_target
                            raise EOFError
                        target = data
                        self.ledger.started(launch, target)
                        self.notify()
                    elif kind == AGENT_ERROR and struct.unpack_from("<I", data, 8)[0] == E_LATE:
                        break
                    elif kind in (AGENT_ERROR, AGENT_DONE) and not target:
                        code = struct.unpack_from("<q", data, 8)[0] if kind == AGENT_DONE else -1
                        self.ledger.settle(launch, REFUSED, code=code)
                        return
                    elif kind == AGENT_COMPLETED:
                        code, flags = struct.unpack_from("<qQ", data, 16)
                        # If this service ended here, the next one would read
                        # both from the same log. Bedrock keeps that for a
                        # while after another cell got the slot.
                        output = None
                        with contextlib.suppress(*BROKEN, asyncio.TimeoutError):
                            output = await asyncio.wait_for(guest.log(target), 10)
                        self.ledger.settle(launch, COMPLETED, WATCHED, code, flags, output)
                        return
        except BROKEN:
            pass
        finally:
            if guest:
                guest.close()
            self.notify()
        await self.look(launch, target)
        self.notify()

    async def look(self, launch, target):
        """Nobody watches this one any more. The guest can still tell how that
        very cell ended, while it keeps the log. Else nobody knows."""
        run, life = self.run(launch["allocation"]), launch["boot"].hex()
        while target and running(run) and state(run).get("lives", {}).get("agent") == life:
            guest = None
            try:
                guest = await Guest.open(run, life)
                log = await asyncio.wait_for(guest.log(target), 30)
                if not log:
                    break
                code = struct.unpack_from("<q", log, 8)[0]
                if code != LOG_LIVE:
                    self.ledger.settle(launch, COMPLETED, INSPECTED, code, 0, log)
                    return
            except (*BROKEN, asyncio.TimeoutError):
                pass
            finally:
                if guest:
                    guest.close()
            await asyncio.sleep(1)
        self.ledger.settle(launch, UNKNOWN)

    # ---- a client ----

    async def client(self, reader, writer):
        incoming, account = Incoming(reader, writer), None
        try:
            head = await asyncio.wait_for(incoming.take(17), 5)
            if head[0] != BOUNDARY or head[1:].hex() not in self.config["accounts"]:
                writer.write(DENIED)
                return
            if self.streams.get(head[1:], 0) >= STREAMS_MAX:
                writer.write(BUSY)
                return
            account = head[1:]
            self.streams[account] = self.streams.get(account, 0) + 1
            writer.write(OPENED)
            while await self.serve(account, incoming, writer):
                await writer.drain()
        except (EOFError, OSError, asyncio.TimeoutError):
            pass
        finally:
            # Closing with bytes unread would reset the stream, and the client
            # could miss the last answer.
            with contextlib.suppress(OSError, asyncio.TimeoutError):
                writer.write_eof()
                await asyncio.wait_for(incoming.ended.wait(), 5)
            incoming.task.cancel()
            writer.close()
            if account:
                self.streams[account] -= 1

    async def serve(self, account, incoming, writer):
        """Answer one request. False ends the stream."""
        kind, payload = await incoming.record(4096)
        shape = REQUESTS.get(kind)

        def done(result):
            writer.write(record(DONE, hosting.DONE_RECORD.pack(kind, result)))
            return result != E_MALFORMED

        if not shape or len(payload) != shape.size:
            return done(E_MALFORMED)
        # From here to each request's effect nothing else runs, so an account
        # that is no longer admitted has none.
        if incoming.left():
            return False
        fields = shape.unpack(payload)
        if kind in (ACQUIRE, CONNECT) and fields[-1]:
            return done(E_MALFORMED)
        if kind == LIST:
            for row in self.ledger.listed(account):
                writer.write(self.allocation(row))
            return done(OK)
        if kind == ACQUIRE:
            request, size, system, seconds, _ = fields
            while True:
                changed = self.changed
                result, row, new = self.ledger.acquire(
                    account, request, hosting.text(size), hosting.text(system), seconds)
                if result != WAIT:
                    break
                await self.change(incoming, changed)
                if incoming.left():
                    return False
            if result:
                return done(result)
            if new:
                self.spawn(self.keep(row["id"], fresh=True))
            await self.follow(incoming, writer, lambda: self.ledger.get(row["id"]), self.allocation,
                              lambda r: r["state"] != BOOTING)
            return done(OK)
        row = self.ledger.owned(account, fields[0])
        if not row:
            return done(E_NONE)
        if kind == INSPECT:
            writer.write(self.allocation(row))
            for launch in self.ledger.launches(row["id"]):
                writer.write(self.launched(launch))
            return done(OK)
        if kind == RELEASE:
            self.close(row["id"], RELEASED)
            await self.follow(incoming, writer, lambda: self.ledger.get(row["id"]), self.allocation,
                              lambda r: r["freed"])
            return done(OK)
        if kind == CONNECT:
            return await self.connect(row, fields[1], fields[2], incoming, writer, done)
        if kind == LAUNCH:
            _, boot, request, start = fields
            if struct.unpack_from("<I", start, 32)[0] & ~CELL_DISCARD:
                return done(E_REFUSED)
            result, new = self.ledger.launch(account, row["id"], boot, request, start)
            if result:
                return done(result)
            if new:
                self.spawn(self.watch(self.ledger.launched(row["id"], request)))
        else:
            request = fields[1]
            if not self.ledger.launched(row["id"], request):
                return done(E_NONE)
        launch = await self.follow(incoming, writer, lambda: self.ledger.launched(row["id"], request), self.launched,
                                   lambda l: l["state"] not in (WAITING, PENDING))
        if launch["output"]:
            writer.write(record(OUTPUT, launch["output"]))
        return done(OK)

    async def follow(self, incoming, writer, read, told, settled):
        """Tell the client each state until the last. Its leaving ends this and nothing else."""
        last = None
        while True:
            changed, row = self.changed, read()
            seen = [row[name] for name in row.keys() if name in ("state", "boot", "target", "freed")]
            if seen != last:
                writer.write(told(row))
                last = seen
            if settled(row):
                return row
            await self.change(incoming, changed)

    async def change(self, incoming, changed):
        """Until something changed. A client that leaves waits for nothing."""
        waits = [asyncio.ensure_future(event.wait()) for event in (changed, incoming.ended)]
        await asyncio.wait(waits, return_when=asyncio.FIRST_COMPLETED)
        for wait in waits:
            wait.cancel()
        if incoming.end:
            raise EOFError

    async def connect(self, row, boot, port, incoming, writer, done):
        """Give the client the guest's own stream, once it is sure whose and which."""
        def refusal():
            now_ = self.ledger.get(row["id"])
            if now_["state"] != READY:
                return E_BOOTING if now_["state"] == BOOTING else E_ENDED
            if now_["boot"] != boot:
                return E_STALE
            if row["port"] != {AGENT: "agent", PEER: "peer"}.get(port):
                return E_REFUSED
            # The guest's peer stream is one conversation.
            return E_BUSY if port == PEER and self.clients.get(row["id"]) else OK

        if refusal():
            return done(refusal())
        try:
            # This socket reaches that life of the guest or nobody.
            guest = await Guest.open(self.run(row["id"]), boot.hex())
        except OSError:
            return done(E_STALE)
        clients = None
        try:
            if refusal():
                return done(refusal())
            if incoming.left():
                return False
            clients = self.clients.setdefault(row["id"], set())
            clients.add(writer)
            incoming.guests = True
            done(OK)
            answered = asyncio.Event()
            works = [asyncio.ensure_future(work) for work in (incoming.ended.wait(), *(
                (self.records_up(row["id"], incoming, guest, writer, answered), self.records_down(guest, writer, answered))
                if port == AGENT else (self.bytes_up(incoming, guest), self.bytes_down(guest, writer))))]
            await asyncio.wait(works, return_when=asyncio.FIRST_COMPLETED)
            for work in works:
                work.cancel()
            await asyncio.gather(*works, return_exceptions=True)
            return False
        finally:
            guest.close()
            if clients:
                clients.discard(writer)

    async def records_up(self, allocation, incoming, guest, writer, answered):
        """One request at a time. What run.py has of a client it drops when the
        client goes, but only if it reads that far: more requests behind the
        first would keep it from that, and the first would still be done."""
        while True:
            kind, payload = await incoming.record(RECORD_MAX)
            if incoming.left():
                return
            if kind in PASSED:
                if kind == PUSH:
                    self.pushed[allocation] = now()
                answered.clear()
                guest.send(kind, payload)
                await guest.writer.drain()
                with contextlib.suppress(asyncio.TimeoutError):
                    # run.py gives a PING up after 5 s and says nothing.
                    await asyncio.wait_for(answered.wait(), 6 if kind == PING else None)
            else:
                writer.write(record(AGENT_ERROR, struct.pack("<IIII", kind, len(payload), AGENT_E_TYPE, 0)))
                await writer.drain()

    async def records_down(self, guest, writer, answered):
        while True:  # whole, so a refusal never lands inside one
            kind, data = await read_record(guest.reader)
            if data is None:
                return
            writer.write(data)
            if kind in (AGENT_DONE, AGENT_ERROR, PONG):
                answered.set()
            await writer.drain()

    async def bytes_up(self, incoming, guest):
        while True:
            data = await incoming.some()
            if incoming.left():
                return
            guest.writer.write(data)
            await guest.writer.drain()

    async def bytes_down(self, guest, writer):
        while data := await guest.reader.read(65536):
            writer.write(data)
            await writer.drain()

    @staticmethod
    def allocation(row):
        return record(ALLOCATION, hosting.ALLOCATION_RECORD.pack(
            row["id"], row["boot"] or bytes(16), row["request"], row["size"].encode(), row["system"].encode(), row["state"],
            row["reason"], row["vcpus"], hosting.STOPS_IDLE if row["management"] else 0, row["memory"], row["created"], row["ready"] or 0, row["deadline"],
            row["ended"] or 0, *usage(row)))

    @staticmethod
    def launched(row):
        cell, _, incarnation = struct.unpack("<IIQ", row["target"] or bytes(16))
        return record(LAUNCHED, hosting.LAUNCHED_RECORD.pack(
            row["allocation"], row["boot"], row["request"], row["state"], row["evidence"], cell, 0, incarnation, row["code"],
            row["flags"], row["accepted"], row["ended"] or 0))

    async def sweep(self):
        """Outputs and consoles go after a while. The record of the use stays."""
        while True:
            for row in self.ledger.expired(now() - self.config["retain"] * 1000):
                shutil.rmtree(self.home / row["id"].hex(), ignore_errors=True)
            await asyncio.sleep(3600)


def check_instance(home, config, system):
    """Refuse an instance here that would else end this service at its first wake."""
    if "instance" not in system:
        return
    instance = system["instance"]
    if system["port"] != "agent" or not instance["idle"] > 0:
        raise ValueError("an instance has an agent port and an idle time")
    if not isinstance(instance["management"], list) or not all(isinstance(name, str) for name in instance["management"]):
        raise ValueError("management is a list of names")
    if not Path(instance["store"]).is_absolute():
        raise ValueError("its store is an absolute path")
    config["accounts"][instance["account"]], config["sizes"][instance["size"]]
    # A worker's directory goes with the worker, and the disk under it may.
    if home in Path(instance["store"]).resolve().parents:
        raise ValueError(f"its store is not to be in {home}")


def check_limits(config):
    """Refuse a limit that would else be missed at the account's first request."""
    for account, limits in config["accounts"].items():
        for name in ("workers", "daily", "seconds"):
            if not isinstance(limits.get(name), int):
                sys.exit(f"service.py: account {account} needs a whole number as {name}")


async def main(home, config, path):
    os.umask(0o077)
    service = Service(home, config)
    Path(path).unlink(missing_ok=True)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(path)
    # connect() needs write permission on the socket: one user's alone.
    os.chmod(path, 0o600)
    if "ap" in config:
        os.chown(path, pwd.getpwnam(config["ap"]).pw_uid, -1)
    server = await asyncio.start_unix_server(service.client, sock=listener)
    service.recover()
    say(f"listens, {len(service.tasks) - 1} to look after")
    await server.serve_forever()


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    home = Path(sys.argv[1]).resolve()
    if len(str(home)) > 30:  # and then /ID/r/LIFE.sock, which run.py holds to 100
        sys.exit(f"service.py: {home} is too long for a Unix socket")
    home.mkdir(mode=0o700, exist_ok=True)
    config = json.loads(Path(sys.argv[2]).read_text())
    check_limits(config)
    for name, system in config["systems"].items():
        try:
            check_instance(home, config, system)
        except (KeyError, TypeError, ValueError) as error:
            sys.exit(f"service.py: {name}: {error!r}")
    lock = open(home / "lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(f"service.py: {home} has a service")  # two would both hold its watches
    asyncio.run(main(home, config, sys.argv[3]))
