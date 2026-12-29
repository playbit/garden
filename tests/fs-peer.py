#!/usr/bin/env python3
"""Pair two disposable Garden disks, cut a peer publication and recover it."""
import hashlib
import importlib.util
import mmap
from pathlib import Path
import re
import select
import shutil
import socket
import struct
import subprocess
import tempfile
import time
from contextlib import ExitStack

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
spec = importlib.util.spec_from_file_location("fs_local", ROOT / "tests/fs-local.py")
fs_local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_local)


def copy_disk(src, dst):
    # APFS clones are independent writable disks. All authoring boots reserve fresh IDs.
    subprocess.run(["cp", "-c", src, dst], check=True)


def inspect(disk, without_effect=0, made=None):
    log = fs_local.boot(disk, "", program="fs_peer_read", service="/garden/_build/tests/fs_peer_inspect.g.bin")
    assert "fspeer: inspected" in log and "bedrock: cell 1: exit 0:" in log, log[-5000:]
    summary = re.search(r"fspeer: verified archive (\d+) groups (\d+)", log)
    assert summary, log[-5000:]
    rows = sorted(line for line in log.splitlines() if line.startswith(("ROW ", "HEAD ")))
    assert rows and int(summary[1]) == int(summary[2]) + without_effect, log
    subprocess.run([BUILD / "storeverify", disk], check=True, stdout=subprocess.DEVNULL)
    if int(summary[1]) == 27:
        assert "both writers' bodies, offline external alias verified" in log
        assert "both writers' last saves verified" in log
        assert "duplicate, conflicting identity and missing dependency checked" in log
    if made is not None:
        assert re.search(rf"fspeer: request 11 made file {made}\r?\n", log), log[-5000:]
    return rows, int(summary[1])


def start_peer(stack, path, disk, line):
    console = path.with_suffix(".log")
    output = stack.enter_context(console.open("wb"))
    vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                           line, "2048", "4", f"share={ROOT}", f"disk={disk}", f"peer={path}"],
                          cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
    def reap():
        if vm.poll() is None:
            vm.kill()
        vm.wait()
    stack.callback(reap)
    sock = stack.enter_context(socket.socket(socket.AF_UNIX))
    until = time.monotonic() + 15
    while True:
        try:
            sock.connect(str(path))
            return vm, sock, console
        except (FileNotFoundError, ConnectionRefusedError):
            if vm.poll() is not None or time.monotonic() >= until:
                raise AssertionError(console.read_text(errors="replace")[-4400:])
            time.sleep(.02)


def pair(sender, receiver, epoch, ids, *, back=None, service="/garden/_build/apps/fspeer.g.bin", cut=None,
         cut_side=1, deny=False, scope=100, allocations=("", ""), observer=None, wire=None, pull_ids=None, withheld=0):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="fsp-") as sockets, ExitStack() as stack:
        disks = (sender, receiver)
        # For the inventory cut, deliver the sender's initial RESTART and READY.
        # Keep its next READY and greeting in the relay while the receiver reboots.
        inventory_cut = cut == "inventory"
        ready_size = 1 + 2 * 32
        opening = 1 + 32 + ready_size
        queued = bytearray()
        def start(i, restarting=False):
            role = "pull" if i else "send"
            grant = pull_ids if i and pull_ids else ids
            owner = "/garden/_build/apps/fspeer.g.bin"
            allocation = allocations[i]
            if cut is not None and not inventory_cut and i == cut_side and not restarting:
                owner = service
                allocation = f"fsids={3000 + cut}-{3000 + cut}"
            pairing = f"{role},{scope},{grant},{epoch}"
            if back:
                reverse = "send" if i else "pull"
                pairing += f"+{reverse},{scope},{back[1]},{back[0]}"
            client, first, program = "", 2, ""
            if observer and i:
                client, first, program = "fsclient=2 ", 3, f"/garden/_build/tests/{observer}.g.bin "
            line = (f"console=hvc0 share=garden fs=0 peer=1 {client}fspeer={pairing} {allocation} first={first} "
                    f"-- {owner} /garden/_build/apps/fstransport.g.bin {program}/garden/_build/apps/init.bin")
            return start_peer(stack, Path(sockets) / (f"reboot-{i}" if restarting else str(i)), disks[i], line)

        peers = [start(0), start(1)]
        open_ports = [sock for _, sock, _ in peers]
        recovered = None
        answers = b""
        until = time.monotonic() + 45
        while time.monotonic() < until:
            logs = [console.read_text(errors="replace") for _, _, console in peers]
            if any(re.search(r"assert failed|bedrock: cell \d+: fault:|init: FAILED|panic:", log) for log in logs):
                break
            at_cut = len(queued) >= ready_size + 32 if inventory_cut else f"fspeer: power cut {cut}" in logs[cut_side]
            if cut is not None and recovered is None and at_cut:
                vm, sock, _ = peers[cut_side]
                if cut == 3 and cut_side == 1:
                    # The writer has heard SHOWN and not ACCEPT. IDLE, or WANT for
                    # the next record, can follow. The other way this side's own
                    # records come between.
                    while select.select([sock], [], [], .1)[0] and (data := sock.recv(65536)):
                        answers = (answers + data)[-4096:]
                    last = re.search(rb"([\x03\x0b])..\0\0(\x06\0{4}|\x09..\0\0.{32,64})*\Z", answers, re.DOTALL)
                    assert last and last[1] == b"\x0b", answers[-40:]
                vm.kill()
                vm.wait()
                open_ports.remove(sock)
                sock.close()
                recovered = inspect(disks[cut_side])
                assert peers[1 - cut_side][0].poll() is None
                peers[cut_side] = start(cut_side, restarting=True)
                open_ports.append(peers[cut_side][1])
                if queued:
                    assert queued[0] == 254
                    peers[cut_side][1].sendall(queued)
                until = time.monotonic() + 45
                continue
            steps = [re.findall(r"fspeer: in step, (\d+) waiting, (\d+) refused\r?\n", log) for log in logs]
            if (all(steps)
                    and (cut is None or recovered is not None)
                    and (not observer or "bedrock: cell 2: exit 0:" in logs[1])):
                # The link has no end. Both owners acknowledged durable records, so
                # a power cut here is as good as any other stop.
                left = [tuple(map(int, step[-1])) for step in steps]
                assert left[1] == (0, 0) and left[0][0] == withheld, left
                assert deny == (left[0][1] > 0 and "fspeer: refused group" in logs[1]), left
                for vm, sock, _ in peers:
                    vm.kill()
                    vm.wait()
                if observer:
                    return logs[1]
                if cut is not None:
                    assert "fspeer: link restarted" in logs[1 - cut_side]
                return recovered
            if all(vm.poll() is not None for vm, _, _ in peers):
                break
            # The merge waits in the sender's port until the observer is about to wait.
            held = observer and "fspeer: waiting for a merge" not in logs[1]
            ready = [sock for sock in open_ports if not held or sock is not peers[0][1]]
            for sock in select.select(ready, [], [], .04 if cut is None else .001)[0]:
                data = sock.recv(65536)
                if data:
                    if wire is not None and sock is peers[0][1]:
                        wire.extend(data)
                    if sock is peers[cut_side][1]:
                        answers = (answers + data)[-4096:]
                    other = peers[1] if sock is peers[0][1] else peers[0]
                    if inventory_cut and recovered is None and sock is peers[0][1]:
                        n = min(opening, len(data))
                        queued.extend(data[n:])
                        data = data[:n]
                        opening -= n
                    try:
                        other[1].sendall(data)
                    except (BrokenPipeError, ConnectionResetError):
                        until = 0  # that guest is gone, and its log says why
                else:
                    open_ports.remove(sock)
        logs = [f"runner {vm.poll()}\n{console.read_text(errors='replace')[-4400:]}" for vm, _, console in peers]
        raise AssertionError("\n".join(logs))


def check_projects(tmp):
    owner, seeded, empty = [tmp / f"project-{n}.img" for n in range(3)]
    for disk in (owner, seeded, empty):
        with disk.open("wb") as out:
            out.truncate(256 << 20)

    selector = bytes(range(1, 17))
    project = "fsids=project:" + selector.hex()
    filesystem = hashlib.sha256(b"fs.project.1" + selector).digest()[:16]
    wire = bytearray()

    def author(log):
        epoch = re.search(r"fspeer: author (\d+) (\d+)", log)
        assert epoch, log[-3200:]
        return "".join(f"{int(v):016x}" for v in epoch.groups())

    def transfer(disk, epoch, ids, **options):
        pair(owner, disk, epoch, ids, scope=1, allocations=(project, project), wire=wire, **options)

    # The project is from before every project had Main.
    seed = fs_local.boot(owner, project + ":100-199", program="fs_project", service="/garden/_build/tests/fs_older_project.g.bin")
    assert "fspeer: filesystem " + filesystem.hex() in seed, seed[-3200:]
    transfer(seeded, author(seed), "100-199")
    # Both sides of an older Garden's fork replace the same file with the same
    # request. Each must retain its own assignment and the shared original.
    branch = "11223344556677889900aabbccddeeff"
    program = "/garden/_build/apps/fsbranch.g.bin"
    forked = author(fs_local.boot(owner, project + ":branch:" + branch, program="fs_project",
                                  service="/garden/_build/tests/fs_prefix_fork.g.bin"))
    # Same disk, File ID and request ID. The private mount owns an independent history.
    private = author(fs_local.boot(owner, "fsids=100-199", program="fs_project_clock"))
    edit = author(fs_local.boot(owner, project + ":200-299", program="fs_project"))
    fs_local.boot(owner, "", program="fs_project_clock")

    assert edit != forked
    log = fs_local.boot(owner, project + ":branch:" + branch, program="fs_project_read", service=program)
    assert author(log) == forked and "fspeer: both saves have receipts" in log, log[-3200:]
    base = fs_local.boot(owner, project + ":base:" + branch, program="fs_project_base", service=program)
    assert author(base) == author(seed)
    transfer(seeded, edit, "200-299")
    # A fresh recipient must withhold the dependent edit and still accept a full replay.
    transfer(empty, edit, "200-299", withheld=1)
    transfer(empty, author(seed), "100-199")
    transfer(empty, edit, "200-299")
    transfer(empty, edit, "200-299")
    for disk in (seeded, empty):
        log = fs_local.boot(disk, project, program="fs_project_read")
        assert author(log) == edit and "fspeer: neither save has a receipt" in log, log[-3200:]
        subprocess.run([BUILD / "storeverify", disk], check=True, stdout=subprocess.DEVNULL)

    assert b"GRDNFIL8" in wire and b"GRDNFIL9" in wire and b"Fahrenheit" in wire
    for allocation in (":300-399", ""):
        log = fs_local.boot(owner, project + allocation, program="fs_project_values")
        assert "mixed project values verified" in log, log[-3000:]
    # Main has the project's history, and Init says whether its branches show.
    whole, alone = "fs: Main kept the project", "fs: the mount shows Main alone"
    for selected, said in ((":branches:400-499", whole), (":branches", whole), ("", alone)):
        log = fs_local.boot(owner, project + selected, program="fs_branch_client")
        assert said in log, log[-3000:]
    subprocess.run([BUILD / "storeverify", owner], check=True, stdout=subprocess.DEVNULL)
    stamp = struct.pack("<QQ", int(private[:16], 16), int(private[16:], 16))
    escaped = b"".join(bytes([255, b - 252]) if b >= 252 else bytes([b]) for b in stamp)
    assert b"Weather station" in wire and b"Clock" not in wire and escaped not in wire
    print("fspeer: empty and seeded projects matched, missing ancestor withheld, Clock stayed private")


def check_boot_options(tmp, disk, epochs, filesystem):
    # Empty scoped inventories exercise the complete ranges on both writable boots.
    first = "7000000000000000000-7000000000000000099"
    second = "8000000000000000000-8000000000000000099"
    other = tmp / "wide.img"
    copy_disk(disk, other)
    pair(disk, other, epochs[0], first, scope=9000000000000000000, back=(epochs[1], second),
         allocations=("fsids=" + first, "fsids=" + second))

    def boot(words, apps):
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="fsp-") as sockets:
            return subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                   f"console=hvc0 share=garden {words} fspeer=send,100,1000-1099,{epochs[0]} -- {apps} /garden/_build/apps/init.bin",
                                   "2048", "4", f"share={ROOT}", f"disk={other}", f"peer={sockets}/peer"], cwd=ROOT,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30,
                                  check=True).stdout

    log = boot("peer=0 first=1", "/garden/_build/apps/fstransport.g.bin")
    assert "fspeer= needs a peer, a filesystem and disjoint writer intervals" in log, log[-4000:]
    assert "holds the peer Channel" not in log and "bedrock: cell 11: exit 1:" in log, log[-4000:]
    for value in ("project:abc", "project:" + "0" * 32, "project:" + "f" * 32 + ":"):
        log = boot(f"fs=0 peer=1 first=2 fsids={value}", "/garden/_build/apps/fspeer.g.bin /garden/_build/apps/fstransport.g.bin")
        assert "fsids=:" in log and "holds the peer Channel" not in log, log[-4000:]
    # The cross-mount fixture used request (17, 1) in both filesystems.
    # Damage the seeded filesystem's record, including any older disk copies.
    record = b"GRDNFIL7" + struct.pack("<QQ", 17, 1) + filesystem
    with other.open("r+b") as file, mmap.mmap(file.fileno(), 0) as pages:
        offset = pages.find(record)
        assert offset >= 0
        while offset >= 0:
            pages[offset] ^= 1
            offset = pages.find(record, offset + len(record))
    log = boot("fs=0 peer=1 fsclient=2 first=3", "/garden/_build/apps/fspeer.g.bin /garden/_build/apps/fstransport.g.bin /garden/_build/tests/fs_client.g.bin")
    assert "fs: damaged archive refused admission" in log and "bedrock: cell 2: exit 0:" in log, log[-4000:]
    assert "fspeer: refused" in log and "bedrock: cell 1: exit 1:" in log, log[-4000:]
    assert not re.search(r"assert failed|bedrock: cell \d+: fault:|panic:", log), log[-4000:]
    print("fspeer: full-width grants, missing filesystem role and local mount error verified")


def partition(tmp):
    disk = tmp / "left.img"
    with disk.open("wb") as out:
        out.truncate(256 << 20)
    seed = fs_local.boot(disk, "fsids=100-199", program="fs_peer_seed")
    assert "shared base committed" in seed, seed[-5000:]
    right = tmp / "right.img"
    copy_disk(disk, right)
    base_author = re.search(r"fspeer: author (\d+) (\d+)", seed).groups()
    filesystem = bytes.fromhex(re.search(r"fspeer: filesystem ([0-9a-f]{32})", seed)[1])
    epochs = []
    external = None
    for image, side, ids, service in (
        (disk, "left", "1000-1099", "/garden/_build/tests/fs_copy_mounts.g.bin"),
        (right, "right", "2000-2099", "/garden/_build/apps/fs.g.bin"),
    ):
        log = fs_local.boot(image, "fsids=" + ids, program=f"fs_peer_{side}", service=service)
        assert f"fspeer: {side} committed" in log, log[-5000:]
        author = re.search(r"fspeer: author (\d+) (\d+)", log)
        epochs.append("".join(f"{int(v):016x}" for v in author.groups()))
        if side == "left":
            target = re.search(r"fspeer: external (\d+) ([0-9a-f]{32})", log)
            external = f"{target[2]}.{target[1]}"
    assert epochs[0] != epochs[1]
    return (disk, right), epochs, external, tuple(map(int, base_author)), filesystem


def expected(snapshot, external, epochs, base_author, filesystem):
    rows, count = snapshot
    assert count == 27, count
    left_author, right_author = ((int(e[:16], 16), int(e[16:], 16)) for e in epochs)
    def base(serial):
        return (*base_author, serial)
    def left(serial):
        return (*left_author, serial)
    def right(serial):
        return (*right_author, serial)
    def payload(text):
        return hashlib.sha256(text.encode()).hexdigest() if text is not None else "00" * 32
    # File ID order gives A the root fallback and the left twin the original basename.
    shape = {1: (0, "", None), 100: (1, "team", "common"), 101: (100, "Drafts", None),
             102: (101, "report", "right report"), 104: (100, "A", "a"), 105: (104, "B", "b"),
             106: (100, "body", "left body"), 107: (100, "gate", None),
             108: (100, "renamed", "old mix"), 109: (100, "Other", "right folder"),
             111: (100, "branchlink", "own"), 112: (100, "chain", None), 2001: (111, "child", "kept"),
             1000: (100, "bundle", "bundle"), 1008: (100, "twins.txt", "left twin"),
             2000: (100, f"twins [conflict: {right_author[0]:x}].txt", "right twin")}
    for i, name in enumerate(("a", "b", "c", "d", "e", "external", "f"), 1001):
        shape[i] = 1000, name, None if name == "external" else "copy member"
    # Authored assignments, in publication order on each partition.
    body_stamps = {100: base(1), 102: right(13), 104: base(5), 105: base(6),
                   106: left(16), 108: base(9), 109: right(14), 111: base(11),
                   1008: left(17), 2000: right(16), 2001: right(19)}
    for i in range(1000, 1008):
        if i != 1006:
            body_stamps[i] = left(13)
    expected_heads = {i: [(stamp, payload(shape[i][2]))] for i, stamp in body_stamps.items()}
    expected_heads[106].insert(0, (right(15), payload("right body")))

    # The five merged selections have no authored receipt for this exact
    # combination. Apply the GRDNREV1 contract to the fixture's witnesses.
    zero = (0, 0, 0)
    def merged(i, origin, direct, body=zero, kind=zero):
        parent, name, _ = shape[i]
        wire = b"GRDNREV1" + filesystem + struct.pack("<qq", i, parent)
        for stamp in (origin, direct, body, kind, zero):
            wire += struct.pack("<QQQ", *stamp)
        digest = hashlib.sha256(wire + name.encode()).digest()
        for stamp, _ in expected_heads.get(i, []):
            digest = hashlib.sha256(digest + struct.pack("<QQQ", *stamp)).digest()
        hi, lo, seq = struct.unpack_from("<QQQ", digest)
        return hi, lo, seq | (1 << 63)

    revisions = {
        1: (*struct.unpack("<QQ", filesystem), (1 << 64) - 1),
        100: base(1), 101: merged(101, base(2), zero), 102: right(13),
        104: merged(104, base(5), left(18), base(5)), 105: right(17),
        106: merged(106, base(7), left(16), left(16)), 107: base(8),
        108: merged(108, right(18), left(19), base(9), left(19)), 109: right(14),
        111: left(20), 112: base(12), 1008: left(17),
        2000: merged(2000, right(16), right(16), right(16)), 2001: right(19),
    }
    for i in range(1000, 1008):
        revisions[i] = left(((i - 1000 + 1) << 32) | 13)
    parsed, heads = {}, {}
    for line in rows:
        parts = line.split(" ")
        if parts[0] == "HEAD":
            heads.setdefault(int(parts[1]), []).append((tuple(map(int, parts[2:5])), parts[5][64:]))
            continue
        _, ident, parent, name, kind, desc, alias, direct, inverse, *revision = parts
        ident = int(ident)
        assert tuple(map(int, revision)) == revisions[ident], (ident, revision, revisions[ident])
        assert ident not in parsed
        parsed[ident] = int(parent), bytes.fromhex(name).decode(), desc[64:]
        assert kind == ("/6e6f7465" if ident == 108 else "/"), line
        if ident == 1006:
            assert alias == external, line
        elif ident == 112:
            assert alias == filesystem.hex() + ".107", line
        elif ident in (107, 111):
            assert alias == filesystem.hex() + ".106", line
        else:
            assert alias == "-", line
        assert direct == ("-" if desc == "00" * 64 else hashlib.sha256(bytes.fromhex(desc)).hexdigest()), line
        key = "-"
        if alias != "-":
            fsid, target = alias.split(".")
            key = (int(target).to_bytes(8, "little") + bytes.fromhex(fsid) + bytes(8)).hex()
        assert inverse == key, line
    assert parsed == {i: (p, n, payload(b)) for i, (p, n, b) in shape.items()}, parsed
    assert {i: sorted(h) for i, h in heads.items()} == {i: sorted(h) for i, h in expected_heads.items()}


def take_turns(disks):
    """Two programs answer each other's saves over one link that stays open."""
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="fsp-") as sockets, ExitStack() as stack:
        peers = []
        for i, (mine, theirs) in enumerate((("1100-1199", "2100-2199"), ("2100-2199", "1100-1199"))):
            line = (f"console=hvc0 share=garden fs=0 peer=1 fsclient=2 first=3 fsids={mine} "
                    f"fspeer=send,1,{mine},self+pull,1,{theirs},peer -- /garden/_build/apps/fspeer.g.bin "
                    f"/garden/_build/apps/fstransport.g.bin /garden/_build/tests/fs_peer_live.g.bin /garden/_build/apps/init.bin")
            peers.append(start_peer(stack, Path(sockets) / str(i), disks[i], line))
        ports = [sock for _, sock, _ in peers]
        until = time.monotonic() + 45
        while time.monotonic() < until:
            logs = [console.read_text(errors="replace") for _, _, console in peers]
            if any(re.search(r"assert failed|bedrock: cell \d+: fault:|panic:|fspeer: refused|link restarted", log) for log in logs):
                break
            ready = select.select(ports, [], [], 2)[0]
            if not ready and all("bedrock: cell 2: exit 0:" in log for log in logs):
                return  # and the last saves have crossed
            for sock in ready:
                ports[1 - ports.index(sock)].sendall(sock.recv(65536))
        raise AssertionError("\n".join(log[-4400:] for log in logs))


def fault_service(tmp):
    """Build the normal peer owner with deterministic stops in a disposable source tree."""
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree)
    peer = tree / "sys/fs/peer.g"
    resolver = tree / "sys/fs/resolver.g"
    (tree / "tests/fspeerfault.g").write_text(
        'global selected int\nglobal projecting bool\n'
        'fn stop point int = {\n'
        '  if selected == point + 3000 then {\n'
        '    print "fspeer: power cut " point "\\n"\n'
        '    tests.blobs.stop ()\n  }\n}\n')
    def insert(path, anchor, extra):
        source = path.read_text()
        assert source.count(anchor) == 1, (path, anchor)
        path.write_text(source.replace(anchor, anchor + "\n" + extra))
    insert(peer, "let m = ref b.mount", "  tests.fspeerfault.selected = m.first")
    insert(peer, "for c in q.data[0..q.size] { push stage.bytes c }",
           "    if stage.bytes.len < stage.start.size then tests.fspeerfault.stop 0 "
           "else tests.fspeerfault.stop 1")
    insert(tree / "sys/fs/publication.g", "var nextheads = buffer resolver.Head",
           "  if writing then tests.fspeerfault.projecting = true")
    insert(resolver, "names.assign out groups",
           "  if tests.fspeerfault.projecting then tests.fspeerfault.stop 2")
    # Programs here can read the record, and the disk may not have it.
    insert(peer, "let result = publish grants (ref stage.start) stage.bytes slot",
           "    if result == std.fs.Ok then tests.fspeerfault.stop 5")
    # The record is durable here, and the writer has yet to hear so.
    insert(peer, "if let _ = due then if cache.settled then {", "      tests.fspeerfault.stop 3")
    # The contents are here, and the record that names them is not.
    insert(peer, "  if received != size then return false",
           "  if tests.fspeerfault.selected == 3004 then { assert seal size (load int d 16) (load int d 24); tests.fspeerfault.stop 4 }")
    source = tmp / "cut.c"
    with source.open("wb") as out:
        subprocess.run([BUILD / "lang", "build", tree, "sys.fs.peer.main"], stdout=out, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, tmp],
                   cwd=ROOT, check=True)
    return "/garden/" + (tmp / "app.bin").relative_to(ROOT).as_posix()


def main():
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="fspeer-") as path:
        tmp = Path(path)
        check_projects(tmp)
        disks, epochs, external, base_author, filesystem = partition(tmp)
        grants = ("1000-1099", "2000-2099")
        check_boot_options(tmp, disks[0], epochs, filesystem)
        snapshots = []
        for order in ((0, 1), (1, 0)):
            replicas = [tmp / f"order-{order[0]}-{i}.img" for i in range(2)]
            for src, dst in zip(disks, replicas):
                copy_disk(src, dst)
            first, second = order
            pair(replicas[first], replicas[second], epochs[first], grants[first],
                 back=(epochs[second], grants[second]))
            # Both writers made a request 11, and each keeps its own receipt.
            snapshot = inspect(replicas[0], made=1000)
            assert snapshot == inspect(replicas[1], made=102)
            expected(snapshot, external, epochs, base_author, filesystem)
            pair(replicas[0], replicas[1], epochs[0], grants[0])
            assert snapshot == inspect(replicas[1])
            snapshots.append(snapshot)
        assert snapshots[0] == snapshots[1]
        print("fspeer: both delivery orders converged, rebooted and matched expected rows, heads and indexes")

        take_turns(replicas)
        assert inspect(replicas[0], 1) == inspect(replicas[1], 1)
        print("fspeer: two programs took turns on one file over a live link, each save with its bytes")

        scratch = tmp / "observed.img"
        copy_disk(disks[1], scratch)
        log = pair(disks[0], scratch, epochs[0], grants[0], observer="fs_peer_wait")
        woken = re.search(r"fspeer: merge woke a reader at (\d+ \d+ \d+)", log)
        assert woken and any(line.startswith("ROW 106 ") and line.endswith(" " + woken[1])
                             for line in inspect(scratch)[0]), log[-4000:]
        print("fspeer: a merge woke a sleeping reader at the merged revision")

        before = inspect(disks[1])
        left = inspect(disks[0])
        bundle = [line for line in left[0] if 1000 <= int(line.split()[1]) < 1008]
        complete_copy = sorted(before[0] + bundle), before[1] + 1
        assert len(bundle) == 15  # eight physical rows and seven bodies
        scratch = tmp / "interrupted.img"
        copy_disk(disks[1], scratch)
        pair(disks[0], scratch, epochs[0], grants[0], pull_ids="1010-1099", deny=True, withheld=7)
        assert inspect(scratch) == before
        print("fspeer: refused out-of-range group, original generation reopened")
        recovered = pair(disks[0], scratch, epochs[0], grants[0], cut="inventory")
        assert recovered == before and inspect(scratch) == snapshots[0]
        print("fspeer: stale READY and ROOT crossed the receiver reboot and replay converged")
        instrumented = fault_service(tmp)
        for point, boundary in enumerate(("partial receipt", "final record", "projection", "before ACK", "contents before their record")):
            scratch = tmp / f"cut-{point}.img"
            copy_disk(disks[1], scratch)
            recovered = pair(disks[0], scratch, epochs[0], grants[0], service=instrumented, cut=point)
            # One barrier covers every record that arrived before it.
            if point == 3 and recovered != complete_copy:
                assert before[1] + 1 < recovered[1] <= snapshots[0][1], boundary
            else:
                assert recovered == (complete_copy if point == 3 else before), boundary
            assert inspect(disks[0]) == left
            assert inspect(scratch) == snapshots[0]
            print(f"fspeer: {boundary}: reopened generation {recovered[1]}, replayed to {snapshots[0][1]}")

        # The record is published there and the disk may not have it. Bedrock's own
        # flush starts within 10 ms, so only a quick cut takes the record back. Both
        # are right.
        lost = 0
        for i in range(6):
            scratch = tmp / f"visible-{i}.img"
            copy_disk(disks[1], scratch)
            recovered = pair(disks[0], scratch, epochs[0], grants[0], service=instrumented, cut=5)
            assert recovered == before or before[1] < recovered[1] <= snapshots[0][1]
            assert inspect(scratch) == snapshots[0]
            lost += recovered == before
        print(f"fspeer: visible: {lost} of 6 cuts took the record back, all replayed to {snapshots[0][1]}")

        # In the return direction the restarted receiver was the original sender.
        replicas = [tmp / f"return-{i}.img" for i in range(2)]
        for src, dst in zip(disks, replicas):
            copy_disk(src, dst)
        recovered = pair(*replicas, epochs[0], grants[0], back=(epochs[1], grants[1]),
                         service=instrumented, cut=3, cut_side=0)
        assert left[1] < recovered[1] <= snapshots[0][1]
        assert inspect(replicas[0]) == snapshots[0] == inspect(replicas[1])
        print("fspeer: return-direction receiver rebooted before ACK and both disks converged")


if __name__ == "__main__":
    main()
