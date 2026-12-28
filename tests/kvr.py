#!/usr/bin/env python3
"""K4 on two disposable disks. Measure complete rounds, including OVER both ways."""

from contextlib import ExitStack
from pathlib import Path
import re
import select
import socket
import struct
import subprocess
import tempfile
import time

from portbench import read_all

BUILD = Path("_build")


def garden(instance, command, *args):
    return subprocess.check_output([BUILD / "garden", command, "-n", instance, *args],
                                   text=True, timeout=90)


def console(instance):
    text = (BUILD / f"{instance}.console").read_text(errors="replace")
    return text.rsplit("bedrock: mounted share garden at /garden", 1)[-1]


def check_owner(log, rows, total):
    if (not re.search(rf"pulled {rows} entries .* through cell 2, {rows} applied there", log)
            or not re.search(rf"a notice at .*: {total} in the tree", log)):
        raise RuntimeError(log[-3000:])


def await_log(name, marker):
    deadline = time.monotonic() + 20
    while marker not in console(name):
        if time.monotonic() >= deadline:
            raise RuntimeError(console(name)[-3000:])
        time.sleep(.02)


def stall(instances, peers):
    def frame(kind, data=b""):
        return struct.pack("<IHH", 8 + len(data), kind, 0) + data

    # Hold the leader's OVER. Both ends can now serve a snapshot. Split
    # HELLO inside its length and join BYE to the next OPEN in one write.
    hellos = [read_all(s, 26) for s in peers]
    leader = int(hellos[0][8:24] > hellos[1][8:24])
    for i, s in enumerate(peers):
        hello = hellos[1 - i]
        assert hello == frame(100, hello[8:24] + b"\1\0")
        s.sendall(hello[:3])
        s.sendall(hello[3:])
    a, b = peers[leader], peers[1 - leader]
    opening = read_all(a, 24)
    store = opening[8:]
    assert opening == frame(101, store)
    a.sendall(frame(103))
    over = read_all(a, 8)
    assert over == frame(104)

    pull = frame(1, b"\1\0\0\1" + bytes(48))
    request = opening + pull + frame(6)
    answers = []
    for s in peers:
        s.sendall(request)
        have = read_all(s, 8)
        root = read_all(s, 88)
        # kvrretry has one eight-byte key and a maximum-sized entry.
        leaves = read_all(s, 26 + (1 << 20))
        assert have == frame(102) and root == frame(2, root[8:]) and root[8] == 3
        assert leaves == frame(5, leaves[8:])
        answers.append(have + root + leaves)

    # The follower may send CHANGED while awaiting a snapshot. Its
    # writer must finish before it reads ROOT and LEAVES. The leader
    # must be able to return to reading despite the undrained reply.
    a.sendall(opening)
    assert read_all(a, 8) == frame(102)
    unknown = bytes([store[0] ^ 1]) + store[1:]
    hints = b"".join(frame(105, unknown + struct.pack("<Q", i) + bytes(24))
                     for i in range(150000))
    a.sendall(pull + hints + frame(6))
    assert read_all(a, len(answers[leader]) - 8) == answers[leader][8:]

    for s in peers:
        s.sendall(request * 8)
    for i, name in enumerate(instances):
        prior = 2 if i == leader else 1
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            log = console(name)
            assert "peer send failed" not in log and ": fault:" not in log, log[-1200:]
            served = log.count("replicator: served 2 frames") - prior
            if served >= 1 and re.search(r"cell 1: .*waiting,", garden(name, "cells")):
                served = console(name).count("replicator: served 2 frames") - prior
                assert served < 8
                print(name, "stalled after", served, "undrained snapshots")
                break
            time.sleep(.02)
        else:
            raise RuntimeError(console(name)[-1200:])
    for s, answer in zip(peers, answers):
        for _ in range(8):
            assert read_all(s, len(answer)) == answer

    # Finish the initial round and clear both cached NONEs.
    b.sendall(over)
    assert read_all(b, 24) == opening
    b.sendall(frame(103))
    assert read_all(b, 8) == over
    hints = [frame(105, store + answer[24:56]) for answer in answers]
    a.sendall(over + hints[1 - leader])
    b.sendall(hints[leader])

    # Replay the captured snapshots for the first refusal each way.
    # Withhold the repeated hint until we see the leader's own retry.
    for reader, server, answer in ((a, b, answers[1 - leader]), (b, a, answers[leader])):
        assert read_all(reader, 24) == opening
        reader.sendall(answer[:8])
        assert read_all(reader, len(pull))[:8] == pull[:8]
        reader.sendall(answer[8:])
        assert read_all(reader, 8) == frame(6)
        assert read_all(reader, 8) == over
        server.sendall(over)
    assert read_all(b, 56) == hints[1 - leader]
    assert read_all(a, 24) == opening
    b.sendall(opening)
    a.sendall(hints[1 - leader])
    print("owner retries independently produced leader OPEN and follower CHANGED")


def link(instances, cut, reload, pressure=(), stalled=False, race=False):
    identities = [None, None]

    def exchange(writer=None, write_again=False, resume=None):
        start = last = time.monotonic()
        if writer is not None:
            garden(instances[writer], "load", "_build/tests/kvrbench.bin")
        if resume is not None:
            garden(instances[resume], "resume", pressure[resume])
        counts = [0, 0]
        pending = [bytearray(), bytearray()]
        turns = [0, 0]
        changed = [None, None]
        settled = False
        while time.monotonic() - start < 30:
            ready = select.select(peers, [], [], .05)[0]
            for peer in ready:
                i = peers.index(peer)
                data = peer.recv(65536)
                if not data:
                    raise RuntimeError("peer closed during replication")
                # Interrupt the first large reply before BYE can commit the pull.
                if cut and counts[i] + len(data) >= 14000:
                    peers[1 - i].sendall(data[:14000 - counts[i]])
                    print("interrupted after 14000 bytes")
                    return
                if settled:
                    raise RuntimeError("unexpected traffic after settling")
                if resume is not None and not any(counts):
                    assert i == resume, "unchanged device started the retry"
                counts[i] += len(data)
                frames = pending[i]
                frames.extend(data)
                while len(frames) >= 8:
                    size, kind = struct.unpack_from("<IH", frames)
                    if size < 8:
                        raise RuntimeError("invalid frame length")
                    if len(frames) < size:
                        break
                    if kind == 100:
                        identities[i] = bytes(frames[8:24])
                    elif kind == 101 and write_again and i != writer:
                        # The hint is already on the wire. Hold OPEN until
                        # the leader has a newer snapshot to serve.
                        garden(instances[writer], "load", "_build/tests/kvrbench.bin")
                        await_log(instances[writer], "kvrbench: staying")
                        write_again = False
                    elif kind == 104:
                        turns[i] += 1
                    elif kind == 105:  # CHANGED
                        changed[i] = bytes(frames[24:size])
                    del frames[:size]
                peers[1 - i].sendall(data)
                last = time.monotonic()
            if (writer is not None or resume is not None) and not any(counts):
                continue  # wait for the commit or cancellation
            quiet = time.monotonic() - last
            if quiet >= .4:
                if any(pending) or not turns[0] or turns[0] != turns[1]:
                    raise RuntimeError(f"incomplete frames or missing OVER, turns {turns}")
                if writer is not None and not changed[writer]:
                    raise RuntimeError(f"missing CHANGED from peer {writer}")
                if writer is not None and changed[1 - writer]:
                    raise RuntimeError("peer echoed the root it just pulled")
                settled = True
            if quiet >= 1.4:
                if cut:
                    raise RuntimeError("no large reply")
                event = "link" if writer is None else f"reload {writer}"
                if resume is not None:
                    event = f"resume pressure cell {resume}"
                print(f"{event} to last byte {(last - start) * 1000:.2f} ms, bytes {counts}, "
                      "quiet for 1 s after 400 ms settling")
                return changed
        raise RuntimeError("peers did not settle")

    with ExitStack() as cleanup:
        peers = []
        for name in instances:
            peer = cleanup.enter_context(socket.socket(socket.AF_UNIX))
            peer.settimeout(5)
            peer.connect(str(BUILD / f"{name}.peer.sock"))
            peers.append(peer)
        if stalled:
            stall(instances, peers)
        roots = exchange()
        if stalled:
            # Only an owner with a different result needs to send CHANGED.
            # Verify both actual hashes, including the quiet owner's.
            merged = []
            for name in instances:
                await_log(name, "kvrretry: recovered both rows")
                log = console(name)
                assert log.count("refused a batch") == 1, log[-2000:]
                assert re.search(r"cell 2: .*/kvrretry.bin,", garden(name, "cells"))
                digest = re.search(r"kvrretry: recovered both rows ([0-9a-f]{64})", log)
                merged.append(bytes.fromhex(digest[1]))
            assert merged[0] == merged[1], merged
            assert {root for root in roots if root} == {merged[0]}, roots
            print("resumed both streams, matched root", merged[0].hex())
        if pressure:
            direct, live = instances
            for name, refusal in ((direct, "pull failed, error -9"),
                                  (live, "cell 2 refused a batch, error -9")):
                log = console(name)
                if (log.count(refusal) != 1 or "kept for the next change" not in log
                        or "replicator: pulled " in log or ": fault:" in log):
                    raise RuntimeError(log[-3000:])
            if not re.search(r"a notice at .*: 2010 in the tree", console(live)):
                raise RuntimeError(console(live)[-3000:])
            # One quiet interval per release. The follower must repeat
            # CHANGED even though the leader is still out of room.
            leader = int(identities[0] > identities[1])
            exchange(resume=1 - leader)
            exchange(resume=leader)
            for name, cell in zip(instances, pressure):
                log = console(name)
                assert "recordroom: cancelled" in log and ": fault:" not in log, log[-3000:]
                assert log.count("kept for the next change") == 1, log[-3000:]
                print(next(line for line in log.splitlines() if line.startswith("replicator: pulled ")))
                assert re.search(rf"cell {cell}: .*/recordroom.bin,", garden(name, "cells"))
            if not re.search(r"pulled 2010 entries .*?, root ", console(direct)):
                raise RuntimeError(console(direct)[-3000:])
            log = console(live)
            check_owner(log, 1000, 3010)
            assert re.search(r"cell 2: .*/kvrbench.bin,", garden(live, "cells"))
            print("direct and live-owner pulls resumed on the same link")
        if race:
            leader = int(identities[0] > identities[1])
            follower = 1 - leader
            exchange(writer=follower)  # boot 2 exits
            exchange(writer=follower)  # boot 3 stays to apply the merge
            exchange(writer=leader, write_again=True)
            check_owner(console(instances[follower]), 1010, 4020)
        if reload:
            # Keep the same idle link. The first commit reaches an unowned
            # store. The second must go back through the first live owner.
            exchange(writer=0)
            log = console(instances[1])
            if not re.search(r"pulled 1000 entries .*?, root ", log):
                raise RuntimeError(log[-3000:])
            exchange(writer=1)
            log = console(instances[1])
            if "boot 3: 1000 entries written, 4020 in the tree" not in log:
                raise RuntimeError(log[-3000:])
            check_owner(console(instances[0]), 1000, 4020)
        return roots


def pair(disks, tight=False):
    names = []
    for _ in range(2):
        disk = tempfile.NamedTemporaryFile(dir=BUILD, prefix="kvr", suffix=".store.img",
                                           delete=False)
        with disk:
            disk.truncate(256 << 20 if tight else 2 << 30)
        path = Path(disk.name)
        disks.callback(path.unlink, missing_ok=True)
        names.append(path.name.removesuffix(".store.img"))
    return names


def backpressure(*, gateway="_build/apps/gateway.g.bin", burst="_build/tests/kvr_burst.g.bin",
                 replicator="_build/apps/replicator.g.bin", isolated=False):
    with ExitStack() as disks:
        names = pair(disks)
        options = ("network=0",) if isolated else ()
        if isolated:
            for name in names:
                for ext in (".console", ".pid", ".pid.lock", ".sock", ".peer.sock", ".vault"):
                    disks.callback((BUILD / (name + ext)).unlink, missing_ok=True)
        with ExitStack() as guests:
            for name in names:
                guests.callback(garden, name, "halt")
                garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "peer=1",
                       *options, gateway, burst)
            roots = link(names, False, False)
            assert roots == [struct.pack("<Q", 150000) + bytes(24)] * 2, roots
            print("both bursts delivered the last CHANGED for an unknown store")
        with ExitStack() as guests:
            for name in names:
                guests.callback(garden, name, "halt")
                garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
                       *options, gateway, replicator, "_build/tests/kvrretry.bin")
                await_log(name, "is a tree")
            link(names, False, False, stalled=True)


def run(interrupt, tight=False, race=False):
    with ExitStack() as disks:
        names = pair(disks, tight)
        for boot in range(1, 3 if interrupt or tight else 5):
            with ExitStack() as guests:
                for name in names:
                    guests.callback(garden, name, "halt")
                    garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
                           "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin",
                           "_build/tests/kvrbench.bin")
                    if tight and boot == 2:
                        # Each adds ten entries to the 3,010 committed before halt.
                        await_log(name, "3020 in the tree, committed")
                        continue
                    ready = "kvrbench: exiting" if boot <= 2 else "kvrbench: staying"
                    await_log(name, ready)
                if tight and boot == 2:
                    continue
                pressure = []
                if tight:
                    # Only the second store has a live writer (boot 3).
                    for marker in ("boot 2:", "kvrbench: staying"):
                        garden(names[1], "load", "_build/tests/kvrbench.bin")
                        await_log(names[1], marker)
                    for name in names:
                        garden(name, "load", "_build/tests/recordroom.bin")
                        await_log(name, "recordroom: holding")
                        pressure.append(re.search(r"cell (\d+): .*/recordroom.bin,",
                                                  garden(name, "cells"))[1])
                        garden(name, "pause", pressure[-1])
                cut = interrupt and boot == 1
                link(names, cut, reload=interrupt and not cut, pressure=pressure, race=race)
                if race:
                    return
                if tight or cut:
                    continue
                rows = 1010 if interrupt else 1000 if boot % 2 else 10
                roots = set()
                for name in names:
                    log = console(name)
                    if ": fault:" in log or "FAILED" in log:
                        raise RuntimeError(log[-3000:])
                    if boot <= 2:
                        direct = re.search(rf"pulled {rows} entries .*?, root ([0-9a-f]+)", log)
                        if not direct:
                            raise RuntimeError(log[-3000:])
                        roots.add(direct[1])
                    else:
                        check_owner(log, rows, 4020 if boot == 3 else 4040)
                    print(next(s for s in garden(name, "cells").splitlines() if s.startswith("cell 1:")))
                    for line in log.splitlines():
                        if line.startswith(("kvrbench:", "replicator: pulled")):
                            print(line)
                if len(roots) > 1:
                    raise RuntimeError(f"different root prefixes {roots}")


if __name__ == "__main__":
    backpressure()
    run(True)
    run(False, race=True)
    run(False)
    run(False, tight=True)
