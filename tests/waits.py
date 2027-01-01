"""Measure what an exchange costs in native G beside waits and Channels that
have nothing to do with it (src/tests/waits.g).

  python3 -B tests/waits.py [--rounds N] [NAME=coro.c ...]

Builds the program once with each scheduler, by default the one in the tree,
and boots them in turn. Prints the median round trip in ns and the 64-byte
lines of memory that the scheduler looks at for it. The lines are counted in a
build of their own (tests/waits/count.c) and are the same in every run within
one cell. Ends with what each scheduler reserves in every cell. Needs gmake.
"""
import argparse
from pathlib import Path
import re
import shlex
import statistics
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "_build/waits"
NATIVE = ROOT / "_build/native"
sys.path.append(str(ROOT / "tools"))
sdk = __import__("native-sdk")

COUNT = ["-fsanitize-coverage=func,trace-pc,trace-loads,trace-stores"]
# G's linker takes 1,536 sections and the runtime has nearly as many.
WHOLE = ["-fno-function-sections", "-fno-data-sections"]
ENTRIES = ("app_send", "app_recv", "app_select_wait")


def environment():
    text = (ROOT / "_build/app.env").read_text()
    return {name: shlex.split(value) for name, value in re.findall(r"^(APP_\w+)='(.*)'$", text, re.M)}


def run(*command):
    subprocess.run(list(map(str, command)), cwd=ROOT, check=True)


def build(name, source, env, counted):
    """The program with this scheduler, and with the counter in front of it."""
    out = OUT / (name + ("-counted" if counted else ""))
    out.mkdir(parents=True, exist_ok=True)
    scheduler = out / "coro.o"
    run(*env["APP_CC"], *(COUNT + WHOLE if counted else []), "-c", source, "-o", scheduler)
    wraps, objects = [], []
    if counted:
        run(*env["APP_OBJCOPY"], *(f"--redefine-sym={e}={e.replace('app_', 'real_')}" for e in ENTRIES), scheduler)
        run(*env["APP_CC"], *WHOLE, "-c", "tests/waits/count.c", "-o", out / "count.o")
        wraps, objects = ["cell_write"], [out / "count.o"]
    sdk.wrap(wraps, NATIVE, out, objects)
    support = out / "linker/support"
    support.write_text(re.sub(r"\S*/native/coro\.o", str(scheduler), support.read_text()))
    sdk.sdk(out / "guest", False)
    run(sys.executable, "-B", "tools/programs.py", "--build", out, "--inputs", out, "--tree", "src", "tests.waits.main=waits.bin")
    return out / "waits.bin"


def boot(binary):
    """{(scene, others, kind): (ns, lines or None)}, in the order printed."""
    run = subprocess.run(["./run.sh", "incognito=1", binary.relative_to(ROOT)], cwd=ROOT, stdin=subprocess.DEVNULL,
                         text=True, capture_output=True)
    text = run.stdout.replace("\r", "")
    if run.returncode or "waits: ok" not in text:
        raise SystemExit(f"{binary}: status {run.returncode}\n{text[-3000:]}{run.stderr[-1000:]}")
    rows, seen = {}, {}
    pattern = r"^waits: (\w+) (\d+) (local|cells) ([\d.]+)\n(?:waits: lines (\d+)\n)?"
    for scene, others, kind, ns, lines in re.findall(pattern, text, re.M):
        key = scene, int(others), kind
        seen[key] = seen.get(key, 0) + 1
        rows[(*key, seen[key])] = float(ns), lines and int(lines)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("schedulers", nargs="*", default=["tree=lang/native/coro.c"])
    args = parser.parse_args()
    env = environment()
    schedulers = dict(s.split("=", 1) for s in args.schedulers)
    plain = {name: build(name, path, env, False) for name, path in schedulers.items()}
    counted = {name: boot(build(name, path, env, True)) for name, path in schedulers.items()}
    times = {name: [] for name in schedulers}
    for turn in range(args.rounds):
        for name in list(schedulers)[::-1 if turn % 2 else 1]:
            times[name].append(boot(plain[name]))
    rounds = {kind: int(re.search(rf"^const {const} int = (\d+)", (ROOT / "src/tests/waits.g").read_text(), re.M)[1])
              for kind, const in (("local", "LOCAL"), ("cells", "REMOTE"))}
    print(f"{'':24}" + "".join(f"{name:>36}" for name in schedulers))
    print(f"{'beside':10}{'':>5} {'between':8}" + f"{'ns (range)':>28}{'lines':>8}" * len(schedulers))
    for key in counted[next(iter(schedulers))]:
        scene, others, kind, _ = key
        cells = ""
        for name in schedulers:
            ns = [rows[key][0] for rows in times[name]]
            cells += f"{f'{statistics.median(ns):.0f} ({min(ns):.0f} to {max(ns):.0f})':>28}{counted[name][key][1] / rounds[kind]:8.1f}"
        print(f"{scene:10}{others:>5} {kind:8}{cells}")
    size = Path(env["APP_NM"][0]).with_name("llvm-size")
    for name in schedulers:
        text, data, bss = subprocess.check_output([size, OUT / name / "coro.o"], text=True).splitlines()[1].split()[:3]
        print(f"{name}: {text} bytes of code, {int(data) + int(bss)} bytes of data")


if __name__ == "__main__":
    main()
