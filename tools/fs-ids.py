#!/usr/bin/env python3
"""Reserve disconnected File ID intervals outside a restorable Garden disk."""
import argparse
import sqlite3
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    create = commands.add_parser("init", help="provision this writer's disjoint inclusive interval")
    create.add_argument("ledger", type=Path)
    create.add_argument("first", type=int)
    create.add_argument("last", type=int)
    take = commands.add_parser("take", help="consume a boot interval and print its kernel word")
    take.add_argument("ledger", type=Path)
    take.add_argument("count", type=int)
    args = parser.parse_args()
    if args.command == "init":
        if not 2 <= args.first <= args.last < (1 << 63) - 1:
            parser.error("invalid File ID interval")
        # Never reset a ledger, including one currently in use by another boot.
        args.ledger.touch(mode=0o600, exist_ok=False)
    with sqlite3.connect(args.ledger.resolve().as_uri() + "?mode=rw", uri=True) as db:
        db.execute("PRAGMA fullfsync=ON")
        db.execute("PRAGMA synchronous=FULL")
        db.execute("BEGIN IMMEDIATE")
        if args.command == "init":
            db.execute("CREATE TABLE allocation (next INTEGER, last INTEGER)")
            db.execute("INSERT INTO allocation VALUES (?, ?)", (args.first, args.last))
            return
        first, last = db.execute("SELECT next, last FROM allocation").fetchone()
        if not 1 <= args.count <= last - first + 1:
            parser.error("File ID interval exhausted or invalid count")
        end = first + args.count
        db.execute("UPDATE allocation SET next=?", (end,))
    print(f"fsids={first}-{end - 1}")


if __name__ == "__main__":
    main()
