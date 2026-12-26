"""Resident bytes of cell RAM at exit, including the binary's shared prefix."""
import re
import subprocess
from typing import NamedTuple


def build():
    image = "_build/checked-scalars/resident.cpio"
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tools/checked-scalars/resident.mk",
                    image], check=True)
    return image


class Resident(NamedTuple):
    slot: int
    private: int
    shared: int
    binary: int  # Memory object index, meaningful among concurrently live cells
    size: int


def parse(log):
    rows = re.findall(rb"resident slot (\d+) private (\d+) shared (\d+) binary (\d+) bytes (\d+)", log)
    assert rows, log[-2000:]
    return [Resident(*map(int, row)) for row in rows]
