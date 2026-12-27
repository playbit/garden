#!/usr/bin/env python3
"""Three people's branches of Weather in one replication relationship.

Each person is a disposable Garden disk. A link joins two at a time and stays
open, so a third person's saves arrive through whoever has them. The programs
wait for what they need in the replicated files. The host only forwards bytes,
cuts guests and compares what the reopened disks show.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import importlib.util
from pathlib import Path
import re
import select
import shutil
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
spec = importlib.util.spec_from_file_location("fs_peer", ROOT / "tests/fs-peer.py")
fs_peer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_peer)

PROJECT = "project:" + bytes(range(1, 17)).hex() + ":branches"
FAULT = re.compile(r"assert failed|bedrock: cell \d+: fault:|init: FAILED|panic:|fspeer: refused\r?\n")
SEED = "100-109"
CLEAN = (0, 0), (0, 0)
named = []  # how many writers each boot's grants named, both directions together
MOUNT = re.compile(r"fspeer: this mount writes as ([0-9a-f]{32})\r?\n")
STEP = re.compile(r"fspeer: in step, (\d+) waiting, (\d+) refused\r?\n")


def attached(start, *args, **options):
    """Virtualization.framework may still hold a disk just after its guest was cut."""
    until = time.monotonic() + 10
    while True:
        try:
            return start(*args, **options)
        except (AssertionError, RuntimeError) as error:
            if "storage device attachment is invalid" not in str(error) or time.monotonic() >= until:
                raise
            time.sleep(.1)


def start_peer(*args):
    """The peer port can be open before the runner finds that it can't have the disk."""
    vm, sock, console = fs_peer.start_peer(*args)
    until = time.monotonic() + 15
    while not console.stat().st_size and vm.poll() is None and time.monotonic() < until:
        time.sleep(.02)
    log = console.read_text(errors="replace")
    if "storage device attachment is invalid" in log:
        vm.wait()
        raise AssertionError(log)
    return vm, sock, console


def compile_program(tmp, tree, name, program):
    """Build one program of a copied source tree, as tests/fs-peer.py does its fault owner."""
    out = tmp / name
    out.mkdir()
    source = out / "app.c"
    with source.open("wb") as file:
        subprocess.run([BUILD / "lang", "build", tree, program], stdout=file, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out], cwd=ROOT, check=True)
    return "/garden/" + (out / "app.bin").relative_to(ROOT).as_posix()


def copy_source(tmp, name, edits):
    tree = tmp / name
    shutil.copytree(ROOT / "src", tree)
    for path, anchor, text in edits:
        source = (tree / path).read_text()
        assert source.count(anchor) == 1, (path, anchor)
        (tree / path).write_text(source.replace(anchor, text))
    return tree


class Person:
    """One disk, its writing boots so far and the File IDs each may allocate."""

    def __init__(self, tmp, name, first, copy=None):
        self.name, self.disk, self.next = name, tmp / f"{name}.img", first
        self.sent = bytearray()  # everything that left this machine
        self.range = f"{first}-{first + 99}"
        # Every author whose records this disk may hold, with its birth range.
        self.authors = dict(copy.authors) if copy else {}
        if copy:
            fs_peer.copy_disk(copy.disk, self.disk)
        else:
            with self.disk.open("wb") as out:
                out.truncate(256 << 20)

    def take(self):
        ids = f"{self.next}-{self.next + 9}"
        self.next += 10
        return ids

    def wrote(self, log):
        """Each program names its mount after every save. A mount that only read needs no grant."""
        for a, b in re.findall(r"fspeer: author (\d+) (\d+)\r?\n", log):
            self.authors[f"{int(a):016x}{int(b):016x}"] = self.range

    def alone(self, part, ids=None):
        log = attached(fs_peer.fs_local.boot, self.disk, f"fsids={PROJECT}:{ids or self.take()}", program=part)
        assert re.search(r"replica: part \d+ done", log), log[-3000:]
        self.wrote(log)
        return log


def grants(me, peer, only=None, running=(), giving=(), getting=()):
    """The operator names each author that one side has and the other lacks.

    only={role: authors}: leave every other earlier writer of that role unnamed.
    giving, getting: writers both sides know, of files that one of them gave up.
    running: the peer's mount, if it is up and gets cut later. That can come
    after a save and before it announces itself to this boot."""
    def side(role, person, other, again, *live):
        ranges = {person.range: [*live]}
        for author, ids in person.authors.items():
            if author not in other.authors and author in (only or {}).get(role, person.authors) or author in again:
                ranges.setdefault(ids, []).append(author)
        return [f"{role},1,{ids},{'/'.join(authors)}" for ids, authors in ranges.items()]
    words = "+".join(side("send", me, peer, giving, "self") + side("pull", peer, me, getting, "peer", *running))
    named.append(len(re.findall(r"self|peer|[0-9a-f]{32}", words)))
    return words


def link(a, b, part_a, part_b, *, transport=None, owner=None, cuts=(), stops=None, only=(None, None), again=((), ()), left=CLEAN):
    """Join two people until both programs end and the link is in step.

    cuts=[(side, text)]: kill that guest when its log shows the text, and boot
    it again on the same disk with the same program and a new author. One after
    the other. stops is the owner that the second person starts with.
    again: the writers of files that each side gives back to the other.
    left: the records each side cannot deliver, waiting and refused.
    The link stays for a second after its last byte. A program can read a save
    before its disk has it, and nothing waits for the last one."""
    people, parts = (a, b), (part_a, part_b)
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="fsr-") as sockets, ExitStack() as stack:
        boots = [0, 0]

        def start(i):
            me, peer = people[i], people[1 - i]
            running = MOUNT.findall(peers[1 - i][2].read_text(errors="replace")) if peers and any(k != i for k, _ in ahead) else ()
            client = "fsclient=2 " if parts[i] else ""
            line = (f"console=hvc0 share=garden fs=0 peer=1 {client}first={3 if parts[i] else 2} "
                    f"fsids={PROJECT}:{me.take()} fspeer={grants(me, peer, only[i], running, again[i], again[1 - i])} -- "
                    f"{owner or (stops if i == 1 and boots[1] == 0 else None) or '/apps/fspeer.g.bin'} {transport or '/apps/fstransport.g.bin'} "
                    f"{(parts[i] or '') + ' '}/apps/init.bin")
            boots[i] += 1
            return attached(start_peer, stack, Path(sockets) / f"{i}-{boots[i]}", me.disk, line)

        ahead = list(cuts)
        peers = []
        peers = [start(0), start(1)]
        logs = ["", ""]
        moved = time.monotonic()
        done = False
        until = time.monotonic() + 60
        while time.monotonic() < until:
            logs = [console.read_text(errors="replace") for _, _, console in peers]
            if any(FAULT.search(log) for log in logs) or (left == CLEAN and any("refused group" in log for log in logs)) or any(vm.poll() is not None for vm, _, _ in peers):
                break
            if ahead and ahead[0][1] in logs[ahead[0][0]]:
                i = ahead.pop(0)[0]
                vm, sock, _ = peers[i]
                vm.kill()
                vm.wait()
                sock.close()
                people[i].wrote(logs[i])
                subprocess.run([BUILD / "storeverify", people[i].disk], check=True, stdout=subprocess.DEVNULL)
                peers[i] = start(i)
                until = time.monotonic() + 60
                continue
            ended = all(not part or "bedrock: cell 2: exit 0:" in log for part, log in zip(parts, logs))
            steps = [STEP.findall(log) for log in logs]
            if ended and not done:
                # What a program saved last may not have left yet.
                done, moved = True, time.monotonic()
            if ended and all(steps) and not ahead and time.monotonic() >= moved + 1:
                assert left is None or tuple(tuple(map(int, step[-1])) for step in steps) == left, (steps, left, [re.findall(r"fspeer: [grn].*", log) for log in logs])
                assert cuts or not any("link restarted" in log for log in logs), logs
                for (vm, _, _), person, log in zip(peers, people, logs):
                    vm.kill()
                    vm.wait()
                    person.wrote(log)
                if left == CLEAN and only == (None, None):
                    # Each now holds what the other had, relayed authors included.
                    a.authors, b.authors = [{**a.authors, **b.authors} for _ in range(2)]
                return logs
            if forward(peers, people):
                moved = time.monotonic()
        raise AssertionError("\n".join(f"=== {p.name}\n{log[-3600:]}" for p, log in zip(people, logs)))


def forward(peers, people):
    socks = [sock for _, sock, _ in peers]
    ready = select.select(socks, [], [], .02)[0]
    for sock in ready:
        data = sock.recv(65536)
        if data:
            people[socks.index(sock)].sent += data
            other = socks[1 - socks.index(sock)]
            try:
                other.sendall(data)
            except (BrokenPipeError, ConnectionResetError):
                pass  # the other guest has just been cut
    return ready


def snapshot(person, programs, part=10):
    """What the reopened project shows, and the digest of every record it holds."""
    log = attached(fs_peer.fs_local.boot, person.disk, f"fsids={PROJECT}", program=programs[part],
                   service="/tests/fs_peer_inspect.g.bin")
    count = re.search(r"fspeer: verified archive (\d+) groups (\d+)\r?\n", log)
    assert count, log[-4000:]
    subprocess.run([BUILD / "storeverify", person.disk], check=True, stdout=subprocess.DEVNULL)
    lines = log.splitlines()
    records = sorted(line for line in lines if line.startswith("RECORD "))
    assert len(records) == int(count[1])
    return sorted(line for line in lines if line.startswith(("ROW ", "HEAD ", "replica: "))), records


def together(*jobs):
    with ThreadPoolExecutor(len(jobs)) as pool:
        return [job.result() for job in [pool.submit(*job) for job in jobs]]


def story(tmp, programs, *, stops=None, **options):
    """Alice, Ben and Carol. A cut ends one guest as soon as its log shows a text.
    Its mount has then named itself, or cannot save next. The next link could
    not name the writer of a save that only the disk knows of.

    stops: an owner that stops with a complete record in hand, not yet stored."""
    def cut(*cuts):
        return {"cuts": cuts} if stops else options

    tmp.mkdir()
    alice = Person(tmp, "alice", 1000)
    alice.range = SEED
    alice.alone(programs[0], SEED)
    alice.range = "1000-1099"
    # A second mount on Alice's disk keeps her Clock project to itself.
    private = attached(fs_peer.fs_local.boot, alice.disk, "fsids=100-199", program="fs_project_clock")
    ben = Person(tmp, "ben", 2000)

    # Ben's empty disk receives Weather. Alice alternates between Main and
    # Anna, and Ben answers on his own branch, all on one link.
    logs = link(alice, ben, programs[1], programs[2], stops=stops, **cut((1, "fspeer: power cut"), (0, "saved Kelvin on Anna")))

    # Everyone is offline. Alice and Ben both advance Main, Alice closes Anna
    # while Ben saves to it, and Carol starts from Ben's copy.
    carol = Person(tmp, "carol", 3000, copy=ben)
    together(*[(who.alone, programs[part]) for who, part in ((alice, 3), (ben, 4), (carol, 7))])
    logs += link(alice, ben, programs[6], programs[5], **cut((0, "saved Merged on Main"), (1, "recovered what came late")))

    # Carol's edit is concurrent with that resolution. It arrives after it,
    # and reaches Alice only through Ben.
    logs += link(ben, carol, programs[8], programs[8], **cut((0, "shows Merged among 2")))
    if not stops and not options:
        authority(tmp, programs, alice, ben, carol)
    logs += link(alice, ben, programs[11], None, **options)
    for text in ("waits for an ancestor", "offers it again", "is busy", "loses the contents") if options else ():
        assert any(text in log for log in logs), text
    ends = together(*[(snapshot, who, programs) for who in (alice, ben, carol)])
    # Alice's last save changed nothing. Carol was not there for its receipt.
    assert ends[0][0] == ends[1][0] == ends[2][0]
    assert ends[0][1] == ends[1][1] and set(ends[2][1]) < set(ends[0][1]) and len(ends[2][1]) == len(ends[0][1]) - 1, ends
    rows = ends[0][0]
    # Clock stays with Alice: neither its name nor its writer was ever on a link.
    a, b = re.search(r"fspeer: author (\d+) (\d+)", private).groups()
    writer = b"".join(bytes([255, c - 253]) if c >= 253 else bytes([c]) for c in struct.pack("<QQ", int(a), int(b)))
    assert b"Fahrenheit" in alice.sent
    assert b"Clock" not in alice.sent + ben.sent and writer not in alice.sent + ben.sent
    assert any("display is file" in row for row in rows) and any("README".encode().hex() in row for row in rows), rows
    return ends[0]


def authority(tmp, programs, alice, ben, carol):
    """A grant names the writer, not the machine that carries the record."""
    # A name in a grant is all that the two ends have. Nothing here proves
    # who wrote a record: that is signed membership, docs/file_system.md.
    theirs = {author for author in carol.authors if author not in alice.authors}
    others = set(ben.authors) - theirs
    assert theirs
    before = snapshot(alice, programs, 9)
    count = len(snapshot(ben, programs, 9)[1]) - len(before[1])
    assert count > 0

    def copies(name):
        pair = []
        for who in (alice, ben):
            new = Person(tmp, f"{name}-{who.name}", who.next + 50, copy=who)
            new.range = who.range
            pair.append(new)
        return pair

    def unoffered():
        a, b = copies("unoffered")
        link(a, b, None, None, only=(None, {"send": others}))
        assert snapshot(a, programs, 9) == before

    def unadmitted():
        a, b = copies("unadmitted")
        logs = link(a, b, None, None, only=({"pull": others}, None), left=((0, 0), (0, count)))
        assert "fspeer: refused group" in logs[0]
        assert snapshot(a, programs, 9) == before

    def ancestors():
        # Dora may take Carol's records but not yet what they build on. She
        # holds none of them, and gets all of it once the rest is named.
        _, b = copies("ancestors")
        dora = Person(tmp, "dora", 4000)
        link(b, dora, None, None, only=({"send": theirs}, {"pull": theirs}), left=((count, 0), (0, 0)))
        assert not snapshot(dora, programs, 9)[1]
        names = list(b.authors)
        for i in range(0, len(names), 3):
            # Init takes a short list, so name them in several links.
            some = names[i:i + 3]
            link(b, dora, None, None, only=({"send": some}, {"pull": some}), left=None)
        assert snapshot(dora, programs, 9) == snapshot(b, programs, 9)

    together((unoffered,), (unadmitted,), (ancestors,))
    print("replicas: an unnamed writer is neither offered nor admitted, a missing ancestor is withheld")


# Someone else gets the project from a full disk. These owners of that disk
# keep the closes back, as if the link had ended before them, and say of
# everything that it was given up.
UNCLOSED = [("sys/fs/peer.g", "!allowed grants (if pass == PULL then 1 else 0) i {", "(!allowed grants (if pass == PULL then 1 else 0) i || history[i].branch == 0 && history[i].op == std.fs.DELETE) {")]
WRONG = [("sys/fs/peer.g", "  if found.status != blobs.Ok then return\n", "  if true then {\n    r.op = GONE\n    return\n  }\n")]


def halfway(tmp, alice, ben, first, programs, unclosed):
    """Dora doesn't know yet that branches are closed. She can't go on from one whose files she lacks.

    Ben doesn't know either, and still has the files. She asks him for those that a new branch needs,
    and gets them once his grant names their writer. That she has the writer's records is not enough."""
    dora = Person(tmp, "dora", 5000)
    source = Person(tmp, "alice-unclosed", 6000, copy=alice)
    logs = link(dora, source, None, None, stops=unclosed, left=None)
    assert "comes without contents that were given up" in logs[0], logs[0][-3000:]
    dora.alone(programs[7])
    away = Person(tmp, "ben-away", 9000, copy=ben)
    away.alone(programs[9])
    # She has the rest from Alice. The boot line has no room to name it again.
    dora.authors = dict(source.authors)
    unnamed = ({"send": ()}, {"pull": ()})
    before = len(away.sent)
    logs = link(dora, away, None, None, only=unnamed, left=None)
    assert len(away.sent) - before < 1 << 20, "contents of an unnamed writer left"
    assert "needs contents that are not here or not granted" in logs[1], logs[1][-3000:]
    link(dora, away, None, None, only=unnamed, again=((), first))
    dora.alone(programs[10])


def damaged(tmp, alice, programs, wrong):
    """Main never closes, so Erin doesn't take a save on it without its files. Another device can still give it to her."""
    erin = Person(tmp, "erin", 7000)
    source = Person(tmp, "alice-wrong", 8000, copy=alice)
    logs = link(erin, source, None, None, stops=wrong, left=None)
    assert "refused group" in logs[0], logs[0][-3000:]
    link(erin, source, None, None)
    erin.alone(programs[8])


def collected(tmp, programs, unclosed, wrong):
    """Alice's disk is full, and she gives up what her closed branches held.

    Ben was away. He had saved on one of those branches and published another."""
    tmp.mkdir()
    alice = Person(tmp, "alice", 1080)
    alice.range = SEED
    alice.alone(programs[0], SEED)
    first = dict(alice.authors)
    alice.range = "1000-1099"
    ben = Person(tmp, "ben", 2000)
    link(alice, ben, None, None)
    together((alice.alone, programs[11], "1000-1079"), (ben.alone, programs[12]))
    link(alice, ben, None, None)
    # Most of her disk holds something else, or the link would carry it all.
    attached(fs_peer.fs_local.boot, alice.disk, "fsids=100-199", program=programs[6])
    together((alice.alone, programs[1], "1000-1079"), (ben.alone, programs[2]))

    # Someone new gets the project from the full disk.
    carol = Person(tmp, "carol", 3000)
    logs, _, _ = together((link, alice, carol, None, None), (halfway, tmp, alice, ben, first, programs, unclosed), (damaged, tmp, alice, programs, wrong))
    given = logs[1].count("comes without contents that were given up")
    assert given > 0, logs[1][-3000:]

    # Ben's work arrives. His own disk still has all of it, and what he
    # published and recovered brings the old contents back to the others. Their
    # writer has to be named for that, though everyone has those records.
    link(alice, ben, None, None, again=((), first))
    alice.alone(programs[3])
    ben.alone(programs[4])
    link(alice, ben, None, None, again=((), first))
    link(alice, carol, None, None, again=(first, ()))
    ends = together(*[(snapshot, who, programs, 5) for who in (alice, ben, carol)])
    assert ends[0] == ends[1] == ends[2], ends
    assert "replica: everything open can be read" in ends[0][0], ends[0][0]
    print(f"replicas: a full disk gave up closed branches, a new one took {given} records without their contents, "
          f"and all three read what was published and recovered, in {len(ends[0][1])} records")


# This owner has all of a branch save, the fourth it gets, and stops there.
STOP = [
    ("sys/fs/peer.g", "type Stage = rec start", "global branched int\n\ntype Stage = rec start"),
    ("sys/fs/peer.g", "      let result = publish grants", """      if blobs.same stage.bytes[0..8] "GRDNFIL9" then branched = branched + 1
      if branched == 4 then {
        print "fspeer: power cut\\n"
        tests.blobs.stop ()
      }
      let result = publish grants"""),
]

# A retry must come well before `link` takes the quiet for the end.
# The link's own order is causal. This copy offers the newest record first
# and every accepted record once more. Its owner is busy the first time it
# gets every fifth record of a writer, and cannot keep the first contents.
SHUFFLE = [
    ("sys/fs/transport.g", "    let found = listed owner l.next\n", """    var found = listed owner l.next
    var probe = l.next
    while probe < GENERATIONS {
      if let row = listed owner probe then {
        if states[row.slot] == Unsent then found = Some row
        probe = row.slot + 1
      } else break
    }
"""),
    ("sys/fs/transport.g", "    if l.item.contents then awaited l l.item.slot\n", "    if l.item.contents then awaited l l.item.slot\n    l.next = 0\n"),
    ("sys/fs/transport.g", "const RETRY Duration = 30sec\n", "const RETRY Duration = 200ms\n"),
    ("sys/fs/transport.g", "global states arr GENERATIONS State\n",
     "global states arr GENERATIONS State\nglobal repeated arr GENERATIONS bool\n"),
    ("sys/fs/transport.g", "      } else {\n        states[value] = Held\n", """      } else {
        states[value] = if repeated[value] then Held else Unsent
        if !repeated[value] then {
          repeated[value] = true
          print "fspeer: offers it again\\n"
          l.next = 0
        }
"""),
    ("sys/fs/peer.g", "  unstored = cache.adopt transfer.FETCH_SLOT 0 < 0 || collection.active && retention.reserve () < 0\n",
     """  unstored = !lost || cache.adopt transfer.FETCH_SLOT 0 < 0 || collection.active && retention.reserve () < 0
  if !lost then print "fspeer: loses the contents\\n"
  lost = true
"""),
    ("sys/fs/peer.g", "type Stage = rec start", "global lost bool\nglobal tried arr GENERATIONS bool\n\ntype Stage = rec start"),
    ("sys/fs/peer.g", "  if history.len >= GENERATIONS then return fs.Full\n", """  if start.index % 5 == 0 && !tried[start.index] then {
    tried[start.index] = true
    print "fspeer: is busy\\n"
    return fs.Busy
  }
  if history.len >= GENERATIONS then return fs.Full
"""),
]


def main():
    began = time.monotonic()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="fsreplicas-") as path:
        tmp = Path(path)

        def part(n, program="replica_weather"):
            tree = copy_source(tmp, f"src-{program}-{n}", [(f"tests/{program}.g", "const PART int = 0", f"const PART int = {n}")])
            return compile_program(tmp, tree, f"{program}-{n}", f"tests.{program}.main")

        shuffled = copy_source(tmp, "src-shuffled", SHUFFLE)
        stopping = copy_source(tmp, "src-stopping", STOP)
        *programs, unclosed, wrong, transport, owner, stops = together(*[(part, n) for n in range(12)],
                                        *[(part, n, "replica_collected") for n in range(13)],
                                        *[(compile_program, tmp, copy_source(tmp, f"src-{name}", edits), name, "sys.fs.peer.main")
                                          for name, edits in (("unclosed", UNCLOSED), ("wrong", WRONG))],
                                        (compile_program, tmp, shuffled, "shuffled", "sys.fs.transport.main"),
                                        (compile_program, tmp, shuffled, "busy", "sys.fs.peer.main"),
                                        (compile_program, tmp, stopping, "stopping", "sys.fs.peer.main"))
        print(f"replicas: built after {time.monotonic() - began:.0f} s")
        programs, collecting = programs[:12], programs[12:]
        plain, cut, shuffle, _ = together(
            (lambda: story(tmp / "story-plain", programs),),
            (lambda: story(tmp / "story-cuts", programs, stops=stops),),
            (lambda: story(tmp / "story-shuffled", programs, transport=transport, owner=owner),),
            (collected, tmp / "story-collected", collecting, unclosed, wrong))
        for name, (rows, records) in (("in order", plain), ("cut at five points", cut), ("reversed and repeated", shuffle)):
            print(f"replicas: {name}: three disks agree on {len(rows)} rows, two of them on {len(records)} records")
        print(f"replicas: a boot named at most {max(named)} writers")
        print(f"replicas: done after {time.monotonic() - began:.0f} s")


if __name__ == "__main__":
    main()
