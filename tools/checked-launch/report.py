import re
import statistics as st
import sys
from pathlib import Path

parent = Path(__file__).resolve().parent
cases = sys.argv[1:]


def log(c, phase):
    return (parent / "evidence" / c / (phase + ".log")).read_text()


def value(c, phase, col):
    text = log(c, phase)
    if col == "present":
        return float(re.search(r"TRACE present (\d+)", text)[1]) / 1000
    if col == "worker":
        m = re.search(r"TRACE worker (\d+)", text)
        return int(m[1]) / 1000000 if m else 0
    if col == "volume":
        return float(
            re.search(
                "^" + phase + " volume ready seconds ([.0-9]+)",
                (parent / (c + ".txt")).read_text(),
                re.MULTILINE,
            )[1]
        )
    return int(re.search(r"TRACE times ([0-9 ]+)", text)[1].split()[col]) / 1000


def warm(c, col):
    a = [value(c, "warm" + str(i), col) for i in range(5)]
    return f"{st.median(a):.2f} ({min(a):.2f}–{max(a):.2f})"


def row(title, fn):
    print("| " + title + " | " + " | ".join(fn(c) for c in cases) + " |")


print(
    "| Request or interval | Persistent before | Persistent checked | Volatile before | Volatile checked |"
)
print("|---|---:|---:|---:|---:|")
for ph, which in [("cold", "Cold"), ("restart", "Restart")]:
    row(which + " to volume, s", lambda c, ph=ph: f"{value(c, ph, 'volume'):.2f}")
    row(which + " volume worker, s", lambda c, ph=ph: f"{value(c, ph + 'boot', 'worker'):.2f}")
    row(which + " Sketch worker, s", lambda c, ph=ph: f"{value(c, ph, 'worker'):.2f}")
    row(which + " Sketch to first scene, ms", lambda c, ph=ph: f"{value(c, ph, 'present'):,.2f}")
for col, key in [(1, "source request"), (3, "spawn"), ("present", "to first scene")]:
    row("Warm " + key + ", ms", lambda c, col=col: warm(c, col))
for ph, key in [
    ("moved", "After main moved"),
    ("comment", "Comment only"),
    ("changed", "Changed dependency"),
]:
    row(key + ", ms", lambda c, ph=ph: f"{value(c, ph, 'present'):,.2f}")
for ph, key in [
    ("cold", "Create"),
    ("warm0", "Each warm reopen"),
    ("restart", "Restart open"),
    ("moved", "After main moved"),
    ("comment", "Comment only"),
    ("changed", "Changed dependency"),
    ("gap", "Collection gap"),
]:

    def counts(c, ph=ph):
        l = log(c, ph)
        return " / ".join(
            str(l.count(x))
            for x in (
                "TRACE walk sketch.window.main",
                "TRACE walk probe.main",
                "TRACE scan ",
                "cc-service: build ",
            )
        )

    row(key + " counts", counts)
