"""Summarize one successful run.py log, excluding each warm-up."""
from pathlib import Path
import re
from statistics import median
import sys


def report(name, samples, expected):
    assert len(samples) == expected, (name, samples)
    print(f"{name}: {median(samples):.3f} ms ({min(samples):.3f} to {max(samples):.3f})")


log = Path(sys.argv[1]).read_text()
for mode, folder in re.findall(r"^(text|g) (_build/home-study-\S+)$", log, re.M):
    data = log.split(f"{mode} {folder}\n")[1].split("\ng _build/home-study-")[0]
    print(mode, folder)
    binary = Path(folder) / "home/app.bin"
    total = binary.stat().st_size
    print("Home bytes", total)
    if mode == "g":
        child = re.search(r"^native worker .*#0, (\d+) bytes", data, re.M)
        print("Home plus checker bytes", total + int(child[1]))
    for page, tag in [("Clock", "clock"), ("Appearance", "theme")]:
        adoption = re.search(rf"^{page} adoption ns (.*)$", data, re.M)
        report(page + " adoption", [int(n) / 1e6 for n in adoption[1].split()], 11)
        scene = re.findall(rf"^{tag} ([0-9.]+) ms$", data, re.M)
        report(page + " scene", list(map(float, scene[1:])), 6)
    for tag in ("clock", "theme", "preview", "applied"):
        held = re.search(rf"^{tag} cell 0: .*; ([0-9.]+) of .* MiB held$", data, re.M)
        print(tag, held[1], "MiB")
