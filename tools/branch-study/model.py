"""One serialized owner, one authorized collection. Disposable SQLite stores only."""

import hashlib
import os
import sqlite3
import struct
from contextlib import contextmanager
from dataclasses import dataclass, field


class Conflict(Exception):
    pass


class Missing(Exception):
    pass


def digest(data):
    return hashlib.sha256(data).digest()


# The entire tree is two fixed grandchildren, display and poll. No catalogue
# field, local token, archive slot, branch name or implicit latest parent.
def revision(edit, parents, display, poll):
    assert max(len(display), len(poll)) <= 32
    return (struct.pack("<QH", edit, len(parents)) + b"".join(sorted(parents))
            + display.ljust(32, b" ") + poll.ljust(32, b" "))


def parents(data):
    count = struct.unpack_from("<H", data, 8)[0]
    if len(data) != 74 + count * 32:
        raise ValueError("bad tree")
    return {data[i:i+32] for i in range(10, len(data)-64, 32)}


def descriptor(target):
    # Fix both times so identical fork bodies can share one sealed blob.
    return struct.pack("<8sQqq32s", b"GRDNBLB1", 32, 0, 0, digest(target))


@dataclass
class Entry:
    heads: dict = field(default_factory=dict)
    names: dict = field(default_factory=dict)
    closed: bool = False

    def token(self):
        return tuple(sorted(self.heads)), tuple(sorted(self.names))

    def name(self):
        return self.names[max(self.names)]


def encode(ids):
    return b"".join(struct.pack("<Q", i) for i in ids)


def decode(data):
    return [i for i, in struct.iter_unpack("<Q", data)]


class Owner:
    def __init__(self, path, files):
        self.files = files
        self.db = sqlite3.connect(path)
        self.db.executescript("""
            pragma journal_mode=wal;
            pragma synchronous=full;
            pragma wal_autocheckpoint=0;
            create table if not exists tree(id blob primary key, data blob) without rowid;
            create table if not exists body(id blob primary key, data blob) without rowid;
            create table if not exists fact(
                request integer primary key, branch integer, op text, name text,
                observed blob, placements blob, value blob);
            create table if not exists pin(name text primary key, id blob) without rowid;
        """)
        self.entries = self.replay()
        self.verified = self.live(self.entries)  # Cold verification before serving.

    @contextmanager
    def transaction(self, boundary, cut):
        with self.db:
            yield
            if cut == "before " + boundary:
                os._exit(77)
        if cut == "after " + boundary:
            os._exit(77)

    def get(self, key):
        row = self.db.execute("select data from tree where id=?", (key,)).fetchone()
        if not row or digest(row[0]) != key:
            raise Missing("tree")
        return row[0]

    def walk(self, roots):
        live = set()
        todo = set(roots)
        while todo:
            key = todo.pop()
            live.add(key)
            todo.update(parents(self.get(key)) - live)
        return live

    def live(self, entries, local=True):
        # Maximal saves racing a close remain recoverable under the retired
        # identity, even after its name has been reused.
        roots = {v for e in entries.values() for v in e.heads.values()}
        if local:
            roots.update(key for key, in self.db.execute("select id from pin"))
        return self.walk(roots)

    def collect(self, cut=None):
        self.verified = self.live(self.entries)
        dead = [row for row in self.db.execute("select id from tree") if row[0] not in self.verified]
        with self.transaction("sweep", cut):
            self.db.executemany("delete from tree where id=?", dead)
            if self.files:
                # Old receipts keep their selector bytes, never their trees.
                keep = {digest(v) for v, in self.db.execute("select value from fact where value is not null")}
                rows = [row for row in self.db.execute("select id from body") if row[0] not in keep]
                self.db.executemany("delete from body where id=?", rows)
        return len(dead)

    def pin(self, name, key, cut=None):
        # Insert only. No checkpoint update operation.
        self.walk([key])
        with self.transaction("pin", cut):
            self.db.execute("insert into pin values(?,?)", (name, key))

    def unpin(self, name, cut=None):
        with self.transaction("unpin", cut):
            self.db.execute("delete from pin where name=?", (name,))

    def seal(self, data, cut=None):
        key = digest(data)
        with self.transaction("bytes", cut):
            self.db.execute("insert or ignore into tree values(?,?)", (key, data))
        return key

    def target(self, value):
        if not self.files:
            return value
        row = self.db.execute("select data from body where id=?", (digest(value),)).fetchone()
        if not row or descriptor(row[0]) != value:
            raise Missing("selector body")
        return row[0]

    def replay(self):
        # Subtract observed assignments only after collecting all candidates.
        entries = {}
        retired = set()
        moved = set()
        births = set()
        required = set()
        present = set()
        for request, branch, op, name, seen, places, value in self.db.execute("select * from fact"):
            e = entries.setdefault(branch, Entry())
            present.add((branch, request))
            required.update((branch, i) for i in decode(seen + places))
            if op == "birth":
                if branch in births:
                    raise Conflict("reused identity")
                births.add(branch)
            if op in ("birth", "save"):
                e.heads[request] = self.target(value)
            if op in ("birth", "move"):
                e.names[request] = name
                moved.update((branch, i) for i in decode(places))
            if op in ("save", "close"):
                retired.update((branch, i) for i in decode(seen))
            e.closed |= op == "close"
        if entries.keys() != births or not required <= present:
            raise Missing("dependency")
        for branch, request in retired:
            if entries[branch].heads.pop(request, None) is None:
                raise Missing("observed assignment")
        for branch, request in moved:
            if entries[branch].names.pop(request, None) is None:
                raise Missing("placement")
        return entries

    def listing(self):
        return sorted((e.name(), i) for i, e in self.entries.items() if not e.closed)

    def changed(self, branch, seen):
        e = self.entries[branch]
        return e.closed or e.token() != seen

    def publish(self, request, branch, op, seen=((), ()), key=None, name="", cut=None):
        value = descriptor(key) if key and self.files else key
        fact = (request, branch, op, name, encode(seen[0]), encode(seen[1]), value)
        old = self.db.execute("select * from fact where request=?", (request,)).fetchone()
        if old:
            if old != fact:
                raise Conflict("request reused")
            return old
        e = self.entries.get(branch)
        if op == "birth":
            if e or seen != ((), ()):
                raise Conflict("occupied")
            e = Entry()
        elif not e or e.closed or e.token() != seen:
            raise Conflict("selection moved")
        if op not in ("birth", "move", "save", "close"):
            raise ValueError(op)
        if bool(name) != (op in ("birth", "move")) or (key is not None) != (op in ("birth", "save")):
            raise ValueError("fields")
        if key is not None:
            # A sweep may have intervened since seal. This owner admits no
            # sweep between this check and commit. Never trust a copied ID.
            # A verified fork shares its entire closure. A normal save needs
            # only the changed group and its direct parents. Check longer
            # fast-forwards by walking back to the reviewed heads.
            if key not in self.verified or e.heads:
                direct = parents(self.get(key))
                if not direct <= self.verified or not set(e.heads.values()) <= direct:
                    ancestry = self.walk([key])
                    if not set(e.heads.values()) <= ancestry:
                        raise Conflict("missing reviewed parent")
                    self.verified.update(ancestry)
                self.verified.add(key)
            if self.files:
                with self.transaction("body", cut):
                    self.db.execute("insert or ignore into body values(?,?)", (digest(value), key))
                self.target(value)
        # This one fact IS the root edge and the retry receipt. No pin mirror.
        with self.transaction("selection", cut):
            self.db.execute("insert into fact values(?,?,?,?,?,?,?)", fact)
        if op in ("birth", "move"):
            e.names = {request: name}
        if op in ("birth", "save"):
            e.heads = {request: key}
        if op == "close":
            e.heads.clear()
            e.closed = True
        self.entries[branch] = e
        return fact

    def inventory(self):
        facts = list(self.db.execute("select * from fact"))
        values = {digest(row[-1]) for row in facts if row[-1] and self.files}
        return dict(fact=facts,
                    tree=[(k, self.get(k)) for k in self.live(self.entries, local=False)],
                    body=[row for row in self.db.execute("select * from body") if row[0] in values])

    def receive(self, inventory, cut=None):
        # One trusted sender snapshot. Model inventory union, not authorization
        # or transport. Retry a partial pull from scratch.
        with self.transaction("pull", cut):
            for table in ("tree", "body"):
                for key, data in inventory[table]:
                    if digest(descriptor(data) if table == "body" else data) != key:
                        raise ValueError("bad object")
                    self.db.execute("insert or ignore into " + table + " values(?,?)", (key, data))
            for fact in inventory["fact"]:
                old = self.db.execute("select * from fact where request=?", fact[:1]).fetchone()
                if old and old != fact:
                    raise Conflict("request reused")
                if not old:
                    self.db.execute("insert into fact values(?,?,?,?,?,?,?)", fact)
            entries = self.replay()
            verified = self.live(entries)
        self.entries = entries
        self.verified = verified
