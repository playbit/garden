"""The one durable record of each allocation (docs/hosting.md).

It answers for quota, ownership, status and usage, and it is what a service
that starts again goes by. Every decision that a crash or a second request
could split is one transaction here. Nothing here looks at a VM.

python3 ledger.py HOME prints every allocation, a line of JSON each, for whoever
runs the parent. The service may be running.
"""
import contextlib
import json
import os
import sqlite3
import sys
import time

from hosting import (
    BOOTING, COMPLETED, E_BOOTING, E_BUSY, E_CHANGED, E_ENDED, E_LIMIT, E_NONE, E_REFUSED, E_SPENT, E_STALE, ENDED,
    NEVER, OK, PENDING, READY, REFUSED, STOPPING, UNKNOWN, WAITING)

WAIT = -1  # acquire's alone: the instance stops, ask again when that is over
LAUNCHES_MAX = 1024  # of one allocation. An INSPECT names them all.
# As many at once. Each watch has a connection to run.py, which takes 32 with
# the clients' 8 streams and this service's own questions.
WATCHES_MAX = 16
JOINS_MAX = 1024  # requests that got one allocation. Each stays for good, and the daily limit is on allocations.
DAY = 86_400_000  # the last 24 hours. A calendar day would let twice the limit through around midnight.
LISTED = 64  # allocations in one LIST. What runs is among them: limits keep that far below.
SCHEMA = """
CREATE TABLE IF NOT EXISTS allocations (
    id BLOB PRIMARY KEY, account BLOB NOT NULL, request BLOB NOT NULL,
    size TEXT NOT NULL, system TEXT NOT NULL, seconds INTEGER NOT NULL,
    port TEXT NOT NULL, -- the system's, agent or peer. The configuration may change.
    idle INTEGER,    -- of a named instance: it stops after so many ms without work
    vcpus INTEGER NOT NULL, memory INTEGER NOT NULL,
    created INTEGER NOT NULL, deadline INTEGER NOT NULL,
    state INTEGER NOT NULL, reason INTEGER NOT NULL DEFAULT 0,
    boot BLOB,       -- the guest's present life, once it was ready
    ready INTEGER,   -- usage starts
    seen INTEGER,    -- it still ran then
    ended INTEGER,   -- it stopped serving and usage ends, at the deadline at the latest
    management BLOB, -- of a named instance: the struct agent_targets that are not work
    freed INTEGER    -- its VM is gone and its capacity is back
) STRICT;
CREATE INDEX IF NOT EXISTS recent ON allocations (account, created); -- for the daily limit
-- Of several requests that wake one instance at once, one makes the allocation.
CREATE TABLE IF NOT EXISTS requests (
    account BLOB NOT NULL, request BLOB NOT NULL,
    size TEXT NOT NULL, system TEXT NOT NULL, seconds INTEGER NOT NULL,
    allocation BLOB NOT NULL REFERENCES allocations,
    PRIMARY KEY (account, request)) STRICT;
CREATE INDEX IF NOT EXISTS joined ON requests (allocation);
CREATE TABLE IF NOT EXISTS launches (
    allocation BLOB NOT NULL REFERENCES allocations, request BLOB NOT NULL,
    boot BLOB NOT NULL, start BLOB NOT NULL,
    state INTEGER NOT NULL, evidence INTEGER NOT NULL DEFAULT 0,
    target BLOB,     -- struct agent_target, once the guest said STARTED
    code INTEGER NOT NULL DEFAULT 0, flags INTEGER NOT NULL DEFAULT 0,
    accepted INTEGER NOT NULL, ended INTEGER, output BLOB,
    PRIMARY KEY (allocation, request)) STRICT;
"""


def now():
    return time.time_ns() // 1_000_000


class Ledger:
    def __init__(self, path, config):
        self.config = config
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        # A reply goes out after its commit, so the commit has to last. FULL
        # leaves the directory out, and with it the last commit before a power loss.
        self.db.execute("PRAGMA synchronous = EXTRA")
        self.db.executescript(SCHEMA)

    def one(self, sql, *values):
        return self.db.execute(sql, values).fetchone()

    def transact(self, work):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            result = work()
        except BaseException:
            self.db.execute("ROLLBACK")
            raise
        self.db.execute("COMMIT")
        return result

    # ---- what a client asks. A foreign ID is answered like one that never was. ----

    def acquire(self, account, request, size, system, seconds):
        """(E_*, allocation, new). The same request gets its allocation, whatever became of it.
        A named instance that is up is what a request for it gets."""
        def ask(allocation):
            self.db.execute("INSERT INTO requests VALUES (?, ?, ?, ?, ?, ?)",
                            (account, request, size, system, seconds, allocation))

        def work():
            row = self.one("SELECT * FROM requests WHERE account = ? AND request = ?", account, request)
            if row:
                same = (row["size"], row["system"], row["seconds"]) == (size, system, seconds)
                return (OK, self.get(row["allocation"]), False) if same else (E_CHANGED, None, False)
            limits, shape = self.config["accounts"][account.hex()], self.config["sizes"].get(size)
            named = self.config["systems"].get(system, {}).get("instance")
            if not shape or system not in self.config["systems"] or not 0 < seconds <= limits["seconds"] \
                    or named and (named["account"], named["size"]) != (account.hex(), size):
                return E_REFUSED, None, False
            if named and (row := self.holder(account, system)):
                if row["state"] not in (BOOTING, READY):
                    return WAIT, None, False
                if self.one("SELECT count(*) FROM requests WHERE allocation = ?", row["id"])[0] >= JOINS_MAX:
                    return E_LIMIT, None, False
                ask(row["id"])
                return OK, row, False
            # What is not freed counts, also when it no longer serves.
            mine = self.one("SELECT count(*) FROM allocations WHERE freed IS NULL AND account = ?", account)[0]
            # Each leaves files for a while and a record for good, whatever became of it.
            today = self.one("SELECT count(*) FROM allocations WHERE account = ? AND created > ?", account, now() - DAY)[0]
            if mine >= limits["workers"] or today >= limits["daily"]:
                return E_LIMIT, None, False
            used = self.one("SELECT total(vcpus), total(memory) FROM allocations WHERE freed IS NULL")
            if used[0] + shape["vcpus"] > self.config["vcpus"] or used[1] + shape["memory"] > self.config["memory"]:
                return E_BUSY, None, False
            allocation, created = os.urandom(16), now()
            self.db.execute(
                "INSERT INTO allocations (id, account, request, size, system, seconds, port, idle, vcpus, memory,"
                " created, deadline, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (allocation, account, request, size, system, seconds, self.config["systems"][system]["port"],
                 int(named["idle"] * 1000) if named else None, shape["vcpus"], shape["memory"], created,
                 created + seconds * 1000, BOOTING))
            ask(allocation)
            return OK, self.get(allocation), True
        return self.transact(work)

    def holder(self, account, system):
        """What has the store of a named instance, also when it stops. None is stopped.
        The name may have been another account's or a disposable worker's before."""
        return self.one("SELECT * FROM allocations WHERE account = ? AND system = ? AND idle IS NOT NULL"
                        " AND freed IS NULL", account, system)

    def owned(self, account, allocation):
        return self.one("SELECT * FROM allocations WHERE id = ? AND account = ?", allocation, account)

    def listed(self, account):
        return self.db.execute(
            "SELECT * FROM allocations WHERE account = ? ORDER BY freed IS NOT NULL, created DESC, id LIMIT ?",
            (account, LISTED)).fetchall()

    def launch(self, account, allocation, boot, request, start):
        """(E_*, new). Record the intent. Nothing was sent yet."""
        def work():
            row = self.owned(account, allocation)
            if not row:
                return E_NONE, False
            launch = self.launched(allocation, request)
            if launch:
                return (OK if (launch["boot"], launch["start"]) == (boot, start) else E_CHANGED), False
            if row["port"] != "agent":
                return E_REFUSED, False
            if row["state"] == BOOTING:
                return E_BOOTING, False
            if row["state"] != READY:
                return E_ENDED, False
            if row["boot"] != boot:
                return E_STALE, False
            if row["idle"] is None and self.launches(allocation):
                return E_SPENT, False  # a disposable worker does one thing
            launches, watched = self.work(allocation)
            if launches >= LAUNCHES_MAX or watched >= WATCHES_MAX:
                return E_LIMIT, False
            self.db.execute("INSERT INTO launches (allocation, request, boot, start, state, accepted)"
                            " VALUES (?, ?, ?, ?, ?, ?)", (allocation, request, boot, start, WAITING, now()))
            return OK, True
        return self.transact(work)

    # ---- what the keeper of an allocation saw ----

    def get(self, allocation):
        return self.one("SELECT * FROM allocations WHERE id = ?", allocation)

    def held(self):
        """What has capacity, which is what a service has to look after."""
        return self.db.execute("SELECT * FROM allocations WHERE freed IS NULL").fetchall()

    def ready(self, allocation, boot, management):
        self.db.execute("UPDATE allocations SET state = ?, boot = ?, ready = ?, seen = ?, management = ?"
                        " WHERE id = ? AND state = ?", (READY, boot, at := now(), at, management, allocation, BOOTING))

    def seen(self, allocation):
        self.db.execute("UPDATE allocations SET seen = ? WHERE id = ?", (now(), allocation))

    def restarted(self, allocation, boot, management):
        """The same VM, another life of the guest. Nothing of the last one is known any more."""
        def work():
            self.db.execute("UPDATE allocations SET boot = ?, management = ? WHERE id = ? AND state = ?",
                            (boot, management, allocation, READY))
            self.never(allocation)
        self.transact(work)

    def close(self, allocation, reason, at=None):
        """It stops serving: no launch is admitted, and its usage ends once."""
        def work():
            self.db.execute(
                "UPDATE allocations SET state = ?, reason = ?, ended = min(deadline, max(created, coalesce(ready, 0), ?))"
                " WHERE id = ? AND state IN (?, ?)", (STOPPING, reason, at or now(), allocation, BOOTING, READY))
            self.never(allocation)
        self.transact(work)

    def work(self, allocation):
        """(launches there were, launches whose end is not kept yet)."""
        return tuple(self.one("SELECT count(*), total(state IN (?, ?)) FROM launches WHERE allocation = ?",
                              WAITING, PENDING, allocation))

    def freed(self, allocation):
        """Its VM is gone. What the guest did not say, nobody will."""
        def work():
            self.db.execute("UPDATE allocations SET state = ?, freed = ? WHERE id = ? AND state = ? AND freed IS NULL",
                            (ENDED, now(), allocation, STOPPING))
        self.transact(work)

    # ---- launches ----

    def launched(self, allocation, request):
        return self.one("SELECT * FROM launches WHERE allocation = ? AND request = ?", allocation, request)

    def launches(self, allocation):
        return self.db.execute("SELECT * FROM launches WHERE allocation = ? ORDER BY accepted", (allocation,)).fetchall()

    def unsettled(self):
        return self.db.execute("SELECT * FROM launches WHERE state IN (?, ?)", (WAITING, PENDING)).fetchall()

    def never(self, allocation):
        self.db.execute("UPDATE launches SET state = ?, ended = ? WHERE allocation = ? AND state = ?",
                        (NEVER, now(), allocation, WAITING))

    def dispatch(self, launch):
        """True if the START may go out, once and to this boot. After this commit
        a crash leaves an outcome nobody knows, before it one that never was."""
        return self.db.execute(
            "UPDATE launches SET state = ? WHERE allocation = ? AND request = ? AND state = ? AND EXISTS"
            " (SELECT 1 FROM allocations WHERE id = allocation AND state = ? AND boot = launches.boot)",
            (PENDING, launch["allocation"], launch["request"], WAITING, READY)).rowcount == 1

    def started(self, launch, target):
        self.db.execute("UPDATE launches SET target = ? WHERE allocation = ? AND request = ?",
                        (target, launch["allocation"], launch["request"]))

    def settle(self, launch, state, evidence=0, code=0, flags=0, output=None):
        """The one end of a launch."""
        assert state in (COMPLETED, REFUSED, UNKNOWN, NEVER)
        self.db.execute(
            "UPDATE launches SET state = ?, evidence = ?, code = ?, flags = ?, output = ?, ended = ?"
            " WHERE allocation = ? AND request = ? AND state IN (?, ?)",
            (state, evidence, code, flags, output, now(), launch["allocation"], launch["request"], WAITING, PENDING))

    def expired(self, before):
        """Drop outputs nobody collected in time. Returns the allocations whose files can go too."""
        self.db.execute("UPDATE launches SET output = NULL WHERE ended < ? AND output IS NOT NULL", (before,))
        return self.db.execute("SELECT id FROM allocations WHERE freed < ?", (before,)).fetchall()


def usage(row):
    """(vCPU-milliseconds, byte-seconds) of the reservation, from readiness on."""
    if row["ready"] is None:
        return 0, 0
    end = row["ended"] if row["ended"] is not None else min(now(), row["deadline"])
    span = max(0, end - row["ready"])
    return row["vcpus"] * span, row["memory"] * span // 1000


def report(home):
    with contextlib.closing(sqlite3.connect(f"file:{home}/ledger?mode=ro", uri=True, timeout=10)) as db:
        db.row_factory = sqlite3.Row
        for row in db.execute("SELECT *, (SELECT count(*) FROM launches WHERE allocation = id) AS launches"
                              " FROM allocations ORDER BY created"):
            told = {name: row[name] for name in ("size", "system", "seconds", "created", "deadline", "state", "reason",
                                                 "ready", "ended", "freed", "launches")}
            vcpu_ms, byte_s = usage(row)
            print(json.dumps({"allocation": row["id"].hex(), "account": row["account"].hex(), **told,
                              "vcpu_ms": vcpu_ms, "byte_s": byte_s}))


if __name__ == "__main__":
    report(sys.argv[1])
