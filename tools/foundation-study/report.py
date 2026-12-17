"""Read guest counters from the two runs. Each exec of Bedrock starts at zero."""
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])


def log(n):
    return next(directory.glob(f"{n:02}-*.log")).read_text()


def samples(text, label):
    return [tuple(map(int, row)) for row in re.findall(
        rf"study {label} (\d+) (\d+) (\d+) (\d+)", text)]


for name in ("baseline", "prototype"):
    directory = root / name
    print(name, "archive", (directory / "A.cpio").stat().st_size)
    for n in (2, 4):
        count, size, writes, _ = samples(log(n), "ready")[0]
        free, total = map(int, re.search(r"(\d+) of (\d+) pages free", log(n)).groups())
        print(n, "at open used", (total - free) * 4096, "ready reads", count,
              "bytes", size, "written", writes)
    management, launch = log(3).split("bedrock: halt: restarting")
    writes = [row[2] for row in samples(management, "sync")]
    counted = samples(launch, "sync")[0][2]
    print("second activation", writes[-1] - writes[-2], "attempt", counted,
          "confirmation", samples(launch, "ready")[0][2] - counted)
    for n in (5, 8):
        owner = samples(log(n), "end")[0]
        attempt = samples(log(n), "ready")[0]
        print(n, "return across restart", owner[0] + attempt[0], "reads",
              owner[1] + attempt[1], "bytes read", owner[2] + attempt[2], "bytes written")
