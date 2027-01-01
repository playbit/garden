"""Pi OS only. Write a new private bundle, never the firmware configuration."""
import argparse
import os
from pathlib import Path

from pack import check, pack, ticket_location


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("loader", "witness", "bank", "ticket", "output"):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    # Keep qualification completely separate from the installed selector.
    check(args.ticket == Path("/garden-qualif/next"), "use only the disposable profile")
    check(args.bank in (Path("/boot/firmware/garden-qualif-a"),
                        Path("/boot/firmware/garden-qualif-b")), "expected a qualification bank")
    command = (args.bank / "garden.txt").read_bytes()
    check(b"store=/sd/garden-qualif/store" in command.split(), "expected the disposable store")
    identity = command.rstrip(b"\n").rpartition(b" desktop=")[2]
    location = ticket_location(args.ticket, identity)
    parts = pack(args.loader.read_bytes(), (args.bank / "garden8.img").read_bytes(),
                 (args.bank / "garden.cpio").read_bytes(), command,
                 args.witness.read_bytes(), location)
    os.umask(0o077)
    args.output.mkdir(mode=0o700)
    for name, part in zip(("garden8.img", "garden.cpio", "trial.txt"), parts):
        target = args.output / name
        with target.open("xb") as f:
            f.write(part)
            f.flush()
            os.fsync(f.fileno())
        check(target.read_bytes() == part, "failed readback")


if __name__ == "__main__":
    main()
