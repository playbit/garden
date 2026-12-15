"""Can a raw follower obtain a turn by repeating the same CHANGED?

Probe today's leader with one disposable store. A host-side observation
timeout distinguishes silence from OVER. No retry timer in the guest.
"""
from contextlib import ExitStack
import select
import socket
import struct

from kvr import BUILD, await_log, garden, pair
from portbench import read_all


def frame(kind, data=b""):
    return struct.pack("<IHH", 8 + len(data), kind, 0) + data


def receive(peer, kind):
    length, tag, flags = struct.unpack("<IHH", read_all(peer, 8))
    assert tag == kind and flags == 0 and 8 <= length <= 1_050_118, (length, tag, flags)
    return read_all(peer, length - 8)


def probe():
    with ExitStack() as cleanup:
        name = pair(cleanup)[0]
        cleanup.callback(garden, name, "halt")
        garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
               "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin",
               "_build/tests/kvrbench.bin")
        await_log(name, "bedrock: cell 2: exit 0")
        await_log(name, "is a tree")
        peer = cleanup.enter_context(socket.socket(socket.AF_UNIX))
        peer.settimeout(5)
        peer.connect(str(BUILD / f"{name}.peer.sock"))
        receive(peer, 100)
        peer.sendall(frame(100, b"\xff" * 16 + b"\1\0"))
        store = receive(peer, 101)
        peer.sendall(frame(103))
        receive(peer, 104)

        # Ask for its snapshot. Replay that exact root as an equal peer.
        peer.sendall(frame(101, store) + frame(1, b"\1\0\0\1" + bytes(48)))
        receive(peer, 102)
        root = receive(peer, 2)
        assert root[0] == 3
        receive(peer, 5)
        changed = frame(105, store + root[8:40])
        peer.sendall(frame(6) + frame(104) + changed)
        assert receive(peer, 101) == store
        peer.sendall(frame(102))
        assert receive(peer, 1)[12:44] == root[8:40]
        peer.sendall(frame(2, b"\1" + root[1:]))
        receive(peer, 6)
        receive(peer, 104)

        # An unknown store cannot earn a turn. The next known hint must
        # still get through, even when the unknown one got no response.
        unknown = bytes([store[0] ^ 1]) + store[1:]
        peer.sendall(frame(104) + frame(105, unknown + root[8:40]))
        assert not select.select([peer], [], [], .4)[0]
        peer.sendall(changed)
        if select.select([peer], [], [], 1)[0]:
            receive(peer, 104)
            print("same root obtained a turn")
        else:
            # Positive control. Does the same connection still respond?
            peer.sendall(changed[:-1] + bytes([changed[-1] ^ 1]))
            assert receive(peer, 101) == store
            print("same root silent for 1 s, changed root got OPEN")


if __name__ == "__main__":
    probe()
