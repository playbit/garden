"""One guest's agent stream shared by several clients.

The gateway answers one request whole before it takes the next, and an answer
does not say whose request it is (cell/agent.h). So clients take turns: one
record goes to the guest, and what comes back is its client's until the DONE,
ERROR or PONG that ends it. A watched START leaves its exact cell on the
connection, and the COMPLETED goes there in whoever's turn it comes.

vzrun does the same for the Mac (host/macos/agentport.swift). This one has no
Home and no Source behind it, so nothing for threads or blob readers.
"""
import asyncio
from collections import deque
import struct
import time

PING, HALT, START, ACTIVATE, SOURCE, STAGE_SOURCE, FORGET = 1, 8, 11, 17, 22, 35, 39
PONG, DONE, ERROR, STARTED, COMPLETED, WAITING = 101, 107, 108, 126, 129, 200
E_SIZE, E_LATE = 2, 5
SYS_E_INVALID, SYS_E_BUSY = -1, -7
START_WATCH = 64
ACTIVATE_ACK = 1
RECORD_MAX = 0x100000
CLIENTS_MAX, INBOX_MAX = 32, 16
UNREAD_MAX = 64 << 20  # a client that does not read is cut off
RESYNC_SECONDS, RECEIPT_SECONDS = 5, 30
# Seconds until the first record of an answer, and between two of them.
LIMITS = {PING: (5, 0), START: (260, 0), SOURCE: (180, 180), STAGE_SOURCE: (2550, 30)}


def record(kind, payload=b""):
    return struct.pack("<II", kind, len(payload)) + payload


async def read_record(reader):
    """A record as (type, bytes), or (type, None) for one too long to pass on."""
    header = await reader.readexactly(8)
    kind, size = struct.unpack("<II", header)
    if size <= RECORD_MAX:
        return kind, header + await reader.readexactly(size)
    while size:
        size -= len(await reader.readexactly(min(size, 65536)))
    return kind, None


class Client:
    def __init__(self, writer):
        self.writer = writer
        self.inbox = deque()
        self.room = asyncio.Event()
        self.watching = None  # the struct agent_target it will hear COMPLETED of
        self.waits = None     # since when it waits behind another's turn, untold

    def give(self, data):
        if self.writer.is_closing():
            return
        if self.writer.transport.get_write_buffer_size() + len(data) > UNREAD_MAX:
            self.writer.transport.abort()
        else:
            self.writer.write(data)


class Turn:
    def __init__(self, client, data, seconds, between=0):
        self.client, self.kind = client, struct.unpack_from("<I", data)[0]
        self.ping = data[8:]
        self.watched = watched(data)
        self.target = None
        self.receipt = None  # an ACTIVATE's: "asked" for, then "due" once it has committed
        if self.kind == ACTIVATE and len(data) == 44 and struct.unpack_from("<I", data, 40)[0] == ACTIVATE_ACK:
            self.receipt = "asked"
        self.between = between
        self.deadline = time.monotonic() + seconds


def watched(data):
    return struct.unpack_from("<I", data)[0] == START and len(data) >= 44 \
        and bool(struct.unpack_from("<I", data, 40)[0] & START_WATCH)


class AgentPort:
    def __init__(self, on_open):
        self.on_open = on_open
        self.guest = None
        self.clients = []
        self.own = deque()  # FORGETs of clients that left
        self.turn = None
        self.markers = 0
        self.halting = False
        self.leaving = []  # writers of dropped clients, which may still have bytes to go
        self.done = asyncio.Event()  # no guest's stream is on, and its clients have the rest
        self.done.set()

    # ---- the guest ----

    async def from_guest(self, reader, writer):
        # A new stream is a new life of Bedrock. What a client asked the last
        # one has no known outcome, so none goes on. Before the first there
        # was nobody to ask, and who came early keeps its place.
        if self.guest:
            self.drop_clients()
        self.guest, self.turn = writer, None
        self.own.clear()
        self.done.clear()
        self.on_open()
        self.pump()
        try:
            while self.guest is writer:
                kind, data = await read_record(reader)
                if data and self.guest is writer and not self.halting:
                    self.route(kind, data)
                    self.pump()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            writer.close()
            last = self.guest is writer
            if last:
                self.guest = None
                self.drop_clients()
        # Not in the finally: a runner that ends waits for nobody here.
        if last:
            await asyncio.gather(*(w.wait_closed() for w in self.leaving), return_exceptions=True)
            self.leaving.clear()
            self.done.set()

    def route(self, kind, data):
        if kind == COMPLETED:
            for client in self.clients:
                if client.watching == data[8:24]:
                    client.watching = None
                    client.give(data)
            return
        turn = self.turn
        # WAITING is a Home's, and there is none. Nothing is owed before a receipt.
        if not turn or kind == WAITING or turn.receipt == "due":
            return
        if kind == PONG:
            if turn.kind == PING and data[8:] == turn.ping:
                if turn.client:
                    turn.client.give(data)
                self.turn = None
            return
        if turn.kind == PING and not turn.client:
            if kind == STARTED:  # of a START given up before it answered
                self.own.append(record(FORGET, data[8:24]))
            return  # what is left of an answer given up
        if kind == STARTED and turn.watched:
            turn.target = data[8:24]
        if turn.client:
            turn.client.give(data)
        if kind not in (DONE, ERROR):
            if turn.between:
                turn.deadline = time.monotonic() + turn.between
            return
        self.turn = None
        result = struct.unpack_from("<q", data, 16)[0] if kind == DONE and len(data) == 24 else -1
        if turn.receipt and result == 0 and turn.client in self.clients:
            # The guest restarts on the receipt. Another's request now would
            # be lost with this life, so the turn is not over.
            turn.receipt, turn.deadline, self.turn = "due", time.monotonic() + RECEIPT_SECONDS, turn
        if turn.target:
            if turn.client in self.clients and result == struct.unpack_from("<I", turn.target)[0]:
                turn.client.watching = turn.target
            else:
                self.own.append(record(FORGET, turn.target))

    # ---- the clients ----

    async def from_client(self, reader, writer):
        if len(self.clients) >= CLIENTS_MAX or self.halting:
            writer.close()
            return
        client = Client(writer)
        self.clients.append(client)
        try:
            while True:
                kind, data = await read_record(reader)
                if data is None:
                    client.give(record(ERROR, struct.pack("<IIII", kind, 0, E_SIZE, 0)))
                elif kind == FORGET:  # only this port may give a wait up
                    client.give(record(DONE, struct.pack("<IIq", kind, 0, SYS_E_INVALID)))
                elif kind == ACTIVATE and len(data) == 8:
                    # The receipt of this client's own ACTIVATE. The guest has
                    # no answer to it, and to any other one that would end
                    # somebody else's turn.
                    if self.guest and self.turn and self.turn.receipt == "due" and self.turn.client is client:
                        self.guest.write(data)
                        self.resync()
                    else:
                        client.give(record(DONE, struct.pack("<IIq", kind, 0, SYS_E_INVALID)))
                else:
                    while len(client.inbox) >= INBOX_MAX:
                        client.room.clear()
                        await client.room.wait()
                    client.inbox.append(data)
                    self.pump()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            writer.close()
            if client in self.clients:
                self.clients.remove(client)
                if self.turn and self.turn.receipt == "due" and self.turn.client is client:
                    self.resync()
                if client.watching:
                    self.own.append(record(FORGET, client.watching))
                    self.pump()

    def drop_clients(self):
        for client in self.clients:
            client.room.set()
            client.writer.close()
            self.leaving.append(client.writer)
        self.clients.clear()

    # ---- the turns ----

    def pump(self):
        """Give the guest its next request if it has none."""
        while self.guest and not self.turn and not self.halting:
            if self.own:
                self.begin(None, self.own.popleft())
                continue
            client = next((c for c in self.clients if c.inbox), None)
            if not client:
                return
            self.clients.remove(client)  # to the back of the line
            self.clients.append(client)
            data = client.inbox.popleft()
            client.room.set()
            if watched(data) and client.watching:
                client.give(record(DONE, struct.pack("<IIq", START, 0, SYS_E_BUSY)))
                continue
            self.begin(client, data)

    def begin(self, client, data):
        kind = struct.unpack_from("<I", data)[0]
        self.turn = Turn(client, data, *LIMITS.get(kind, (30, 30)))
        self.guest.write(data)

    def resync(self):
        """End an answer nobody waits for any more: all until the PONG is of it."""
        self.markers += 1
        ping = record(PING, struct.pack("<Q", 0x6863656300000000 | self.markers))
        self.turn = Turn(None, ping, RESYNC_SECONDS)
        self.guest.write(ping)

    async def watch(self):
        """Tell who waits for a turn how long, and end the turns that are late."""
        while True:
            await asyncio.sleep(.25)
            now, turn = time.monotonic(), self.turn
            if self.halting or not self.guest:
                continue
            for client in self.clients:
                if not client.inbox or not turn or turn.client in (client, None):
                    client.waits = None
                elif client.waits is None:
                    client.waits = now
                elif now - client.waits >= 1:
                    client.give(record(WAITING, struct.pack("<I", int((now - client.waits) * 1000))))
                    client.waits = now
            if turn and now >= turn.deadline:
                if turn.receipt == "due":  # it must connect and activate again
                    turn.client.writer.transport.abort()
                    self.resync()
                    continue
                if turn.kind == PING and turn.client:
                    self.turn = None  # its PONG, if one comes, is dropped
                    self.pump()
                    continue
                if turn.client:
                    turn.client.give(record(ERROR, struct.pack("<IIII", turn.kind, 0, E_LATE, 0)))
                if turn.target:
                    self.own.append(record(FORGET, turn.target))
                self.resync()

    def halt(self):
        """Ask the gateway to end the system. False if there is none to ask."""
        if not self.guest:
            return False
        self.halting = True
        self.drop_clients()
        self.guest.write(record(HALT))
        return True
