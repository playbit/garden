"""Run from the repository root with python3 -B tools/branch-study/check.py."""

import itertools
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from unittest import TestCase

from model import Conflict, Missing, Owner, digest, parents, revision

raises = TestCase().assertRaises
base = revision(100, [], b"C", b"slow")
root = digest(base)
first = revision(101, [root], b"F", b"fast")
tip = digest(first)


def seed(owner):
    owner.publish(1, 1, "birth", key=owner.seal(base), name="Main")


def review(path, files):
    a = Owner(path, files)
    seed(a)
    a.publish(2, 1, "save", a.entries[1].token(), a.seal(first))
    a.pin("checkpoint", root)
    with raises(sqlite3.IntegrityError):
        a.pin("checkpoint", tip)
    # Fork behind Main. Seeing Main's new poll interval doesn't incorporate it.
    a.publish(3, 2, "birth", key=root, name="Draft")
    old = a.entries[2].token()
    a.publish(4, 2, "move", old, name="Anna")
    assert a.changed(2, old) and a.listing() == [("Anna", 2), ("Main", 1)]
    source = a.seal(revision(102, [root], b"K", b"slow"))
    a.publish(5, 2, "save", a.entries[2].token(), source)
    target = a.entries[1].token()
    a.pin("review source", source)
    a.pin("review target", tip)
    proposal = a.seal(revision(103, [source, tip], b"K", b"fast"))
    a.publish(6, 3, "birth", key=proposal, name="Resolution")
    late = a.seal(revision(104, [source], b"K + trend", b"slow"))
    assert late not in dict(a.inventory()["tree"])
    a.publish(7, 2, "save", a.entries[2].token(), late)
    assert not a.changed(1, target)
    assert late not in a.walk([proposal])
    changed = a.seal(revision(105, [tip], b"F", b"faster"))
    a.publish(8, 1, "save", target, changed)
    with raises(Conflict):
        a.publish(9, 1, "save", target, proposal)
    with raises(Conflict):
        a.publish(9, 1, "save", a.entries[1].token(), proposal)
    a.pin("installed", late)
    a.db.close()
    a = Owner(path, files)
    assert a.entries[3].heads == {6: proposal} and a.entries[1].heads == {8: changed}
    assert a.walk([source]) & a.walk([tip]) == {root} and a.get(root) == base
    assert a.get(source)[-32:].strip() == b"slow"
    for i in (1, 2, 3):
        a.publish(10+i, i, "close", a.entries[i].token())
    assert a.collect() == 2  # changed and proposal
    a.db.close()
    a = Owner(path, files)
    assert a.live(a.entries) == {root, tip, source, late}
    assert dict(a.db.execute("select * from pin"))["checkpoint"] == root
    a.unpin("installed")
    assert a.collect() == 1 and a.get(source)
    a.unpin("review source")
    a.unpin("review target")
    assert a.collect() == 2 and a.get(root) == base
    with raises(Missing):
        a.publish(20, 4, "birth", key=proposal, name="Copied hash")
    # A retry can recover the original outcome after collection without
    # reviving its old branch or giving a new pin to a stale digest.
    assert a.publish(6, 3, "birth", key=proposal, name="Resolution")[0] == 6
    assert not a.listing() and not a.inventory()["tree"]
    empty = Owner(":memory:", files)
    empty.receive(a.inventory())
    assert empty.entries == a.entries and not empty.live(empty.entries)
    a.db.close()
    return source, proposal, late, changed


def offline(path, files):
    writers = [Owner(":memory:", files) for _ in range(3)]
    for i, a in enumerate(writers):
        seed(a)
        # Two identical trees, different immutable edits.
        key = a.seal(revision(200+i, [root], b"F" if i < 2 else b"K", b"slow"))
        a.publish(2+i, 1, "save", a.entries[1].token(), key)
    expected = {i+2: a.entries[1].heads[i+2] for i, a in enumerate(writers)}
    assert len(set(expected.values())) == 3
    snapshots = [a.inventory() for a in writers]
    for order in itertools.permutations(snapshots):
        b = Owner(":memory:", files)
        for inv in order:
            reverse = {t: rows[::-1] for t, rows in inv.items()}
            b.receive(reverse)
            b.receive(inv)
        assert b.entries[1].heads == expected
        b.db.execute("pragma reverse_unordered_selects=on")
        assert b.replay() == b.entries
        for k in expected.values():
            assert parents(b.get(k)) == {root}
    a = writers[0]
    a.receive(snapshots[1])
    seen = a.entries[1].token()
    assert a.entries[1].heads == {2: expected[2], 3: expected[3]}
    resolved = a.seal(revision(203, list(a.entries[1].heads.values()), b"F", b"slow"))
    a.publish(5, 1, "save", seen, resolved)
    a.receive(snapshots[2])
    assert a.entries[1].heads == {5: resolved, 4: expected[4]}
    assert expected[4] not in a.walk([resolved])
    assert a.collect() == 0
    # Missing parent, incomplete context or corrupt bytes must leave no partial admission.
    b = Owner(path, files)
    inv = a.inventory()
    for partial in (dict(inv, tree=[r for r in inv["tree"] if r[0] != root]),
                    dict(inv, fact=[r for r in inv["fact"] if r[0] != 3])):
        with raises(Missing):
            b.receive(partial)
    with raises(ValueError):
        b.receive(dict(inv, tree=[(root, first)]))
    if files:
        with raises(Missing):
            b.receive(dict(inv, body=[]))
    assert b.replay() == {} and not b.entries
    b.receive(inv)
    b.db.close()
    b = Owner(path, files)
    assert b.entries == a.entries and b.get(root) == base
    b.db.close()
    c = writers[1]
    c.receive(snapshots[0])
    c.receive(snapshots[2])
    with raises(Conflict):
        c.publish(5, 1, "save", seen, c.seal(a.get(resolved)))
    c.receive(inv)
    assert c.entries == a.entries
    return sorted(expected.items()), resolved


def deletion(path, files):
    a, b = Owner(path, files), Owner(":memory:", files)
    seed(a)
    seed(b)
    seen = a.entries[1].token()
    a.publish(2, 1, "close", seen)
    assert a.collect() == 1
    with raises(Conflict):
        a.publish(3, 1, "birth", key=root, name="Main")
    other = a.seal(revision(300, [], b"new", b"new"))
    a.publish(3, 2, "birth", key=other, name="Main")
    b.publish(4, 1, "save", seen, b.seal(first))
    before = a.inventory()
    a.receive(b.inventory())
    b.receive(before)
    assert a.entries == b.entries
    a.collect()
    a.db.close()
    a = Owner(path, files)
    assert a.listing() == [("Main", 2)] and a.entries[2].heads == {3: other}
    assert a.entries[1].closed and a.entries[1].heads == {4: tip}
    assert a.get(tip) == first and a.get(root) == base
    with raises(Conflict):
        a.publish(5, 1, "save", seen, tip)
    a.db.close()


def attempt(a, boundary, cut):
    if boundary == "pull":
        b = Owner(":memory:", a.files)
        seed(b)
        b.publish(2, 1, "save", b.entries[1].token(), b.seal(first))
        a.receive(b.inventory(), cut)
    elif boundary == "pin":
        a.pin("review", tip, cut)
    elif boundary == "unpin":
        a.unpin("review", cut)
    elif boundary == "sweep":
        a.collect(cut)
    else:
        a.publish(2, 1, "save", ((1,), (1,)), a.seal(first, cut), cut=cut)


def cuts(directory, files):
    boundaries = ["bytes", "selection", "pull", "pin", "unpin", "sweep"]
    if files:
        boundaries.append("body")
    for boundary, side in itertools.product(boundaries, ["before", "after"]):
        path = directory / (side + boundary)
        a = Owner(path, files)
        seed(a)
        if boundary in ("pin", "unpin", "sweep"):
            a.seal(first)
        if boundary == "unpin":
            a.pin("review", tip)
        a.db.close()
        child = subprocess.run([sys.executable, "-B", __file__, path, str(int(files)), boundary, side])
        assert child.returncode == 77
        a = Owner(path, files)
        advanced = side == "after" and boundary in ("selection", "pull")
        assert a.entries[1].heads == ({2: tip} if advanced else {1: root})
        assert a.get(root) == base
        if advanced:
            assert a.get(tip) == first
        pinned = (boundary, side) in (("pin", "after"), ("unpin", "before"))
        assert dict(a.db.execute("select * from pin")) == ({"review": tip} if pinned else {})
        present = (tip,) in a.db.execute("select id from tree").fetchall()
        assert present == ((boundary, side) not in (("bytes", "before"), ("sweep", "after"),
                                                    ("pull", "before")))
        if files:
            sealed = (boundary, side) in (("body", "after"), ("pull", "after")) or boundary == "selection"
            assert a.db.execute("select count(*) from body").fetchone()[0] == 1 + sealed
        a.collect()
        if files:
            assert a.db.execute("select count(*) from body").fetchone()[0] == 1 + advanced
        if pinned:
            assert a.get(tip) == first
        elif not advanced:
            with raises(Missing):
                a.publish(2, 1, "save", a.entries[1].token(), tip)
        if boundary in ("bytes", "body", "selection", "pull"):
            for _ in range(2):
                attempt(a, boundary, None)
            assert a.entries[1].heads == {2: tip}
            assert len(a.inventory()["fact"]) == 2
            with raises(Conflict):
                a.publish(2, 1, "close", a.entries[1].token())
        a.db.close()
    return len(boundaries)*2


def run(files):
    with tempfile.TemporaryDirectory() as d:
        path = Path(d)
        ids = review(path / "review", files), offline(path / "offline", files)
        deletion(path / "deletion", files)
        print("file" if files else "direct", cuts(path, files), "process cuts passed")
        return ids


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("run with assertions enabled")
    if len(sys.argv) > 1:
        _, disk, mode, boundary, side = sys.argv
        attempt(Owner(disk, bool(int(mode))), boundary, side + " " + boundary)
    else:
        assert run(False) == run(True)
        print("same revisions, common base, six orders, recovery and pruning passed")
