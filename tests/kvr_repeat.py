"""A repeated CHANGED must earn a turn without another OPEN."""
from contextlib import ExitStack
import select
import socket
import struct

from kvr import BUILD, await_log, garden, pair
from portbench import read_all


def frame(kind, data=b""):
    return struct.pack("<IHH", 8 + len(data), kind, 0) + data


def receive(peer, kind, expected=None):
    length, tag, flags = struct.unpack("<IHH", read_all(peer, 8))
    if tag != kind or flags or not 8 <= length <= 1_050_118:
        raise AssertionError(f"expected frame {kind}, got {(length, tag, flags)}")
    data = read_all(peer, length - 8)
    if expected is not None and data != expected:
        raise AssertionError(f"unexpected payload for frame {kind}")
    return data


def probe():
    with ExitStack() as cleanup:
        name = pair(cleanup)[0]
        cleanup.callback(garden, name, "halt")
        garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
               "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin",
               "_build/tests/kvrbench.bin")
        await_log(name, "kvrbench: exiting")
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
        if len(root) != 80 or root[0] != 3:
            raise AssertionError("expected ROOT(SNAPSHOT)")
        receive(peer, 5)
        changed = frame(105, store + root[8:40])
        peer.sendall(frame(6) + frame(104) + changed)
        receive(peer, 101, store)
        peer.sendall(frame(102))
        if receive(peer, 1)[12:44] != root[8:40]:
            raise AssertionError("the leader pulled with a different root")
        peer.sendall(frame(2, b"\1" + root[1:]))
        receive(peer, 6)
        receive(peer, 104)

        # An unknown store cannot earn a turn. The next known hint must
        # still get through, even when the unknown one got no response.
        unknown = bytes([store[0] ^ 1]) + store[1:]
        peer.sendall(frame(104) + frame(105, unknown + root[8:40]))
        if select.select([peer], [], [], .4)[0]:
            raise AssertionError("unexpected response to an unknown hint")
        peer.sendall(changed)
        receive(peer, 104, b"")

        # The reply to OPEN proves the leader has read the burst.
        # We still hold the turn, so it must send NONE before OVER.
        peer.sendall(changed * 1000 + frame(101, unknown))
        receive(peer, 103, b"")
        peer.sendall(frame(104))
        receive(peer, 104, b"")
        peer.sendall(frame(104))
        if select.select([peer], [], [], 1)[0]:
            raise AssertionError("unexpected traffic after convergence")
        # This launch and its workers make no tree edits. Even the
        # launcher exiting must leave the leader asleep.
        garden(name, "load", "-w", "10", "_build/tests/spawn.bin")
        await_log(name, "spawn: ok")
        if select.select([peer], [], [], 1)[0]:
            raise AssertionError("unrelated worker exits started a round")
        print("same root obtained OVER, 1000 repeats earned one turn, worker exits stayed quiet")


if __name__ == "__main__":
    probe()
