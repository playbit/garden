"""The same edits and builds in two trees' images: every answer must match.

After bench.py has made its disks, from the repository root:
  python3 tools/stored-names/guest.py CONTROL
"""
import re
import subprocess
import sys
import threading
from pathlib import Path
from bench import Boot, HERE

LIB = "fn f -> int = 4\n\nfn g -> int = \"no\"\n"
STEPS = [
    ("put", "draft", "zz.broken", "fn main = exit (1 + \"a\")\n"),
    ("build", "tests.hello.main", "beside a broken program"),
    ("build", "zz.broken.main", "a broken program"),
    ("put", "draft", "zz.lib", LIB),
    ("put", "draft", "zz.app", "fn main = exit (lib.f ())\n\nfn reach = exit (lib.g ())\n\nfn lost = exit (nothing ())\n"),
    ("build", "zz.app.main", "a new program"),
    ("build", "zz.app.reach", "a broken definition it reaches"),
    ("build", "zz.app.lost", "an unresolved name"),
    ("build", "zz.app", "a namespace"),
    ("build", "std.ui.Box", "a type"),
    ("build", "sys.home.MENUGAP", "a constant"),
    ("build", "std.ui.Center", "a constructor or constant"),
    ("src", "delete", "draft", "zz.lib.f"),
    ("build", "zz.app.main", "a retired callee"),
    ("put", "draft", "zz.cycle", "type P = rec n opt link Q, v int\n\ntype Q = rec n opt link P, v int\n\n"
     "fn main = {\n  let p = P { v = 3 }\n  exit p.v\n}\n\nfn even n int -> bool = if n == 0 then true else odd (n - 1)\n\n"
     "fn odd n int -> bool = if n == 0 then false else even (n - 1)\n\nfn loops = if even 3 then exit 1\n"),
    ("build", "zz.cycle.main", "recursive types"),
    ("build", "zz.cycle.loops", "recursive functions"),
    ("put", "draft", "zz.keep", "persist total int\n\nfn seed -> int = 9\n\nglobal seen int = seed ()\n\n"
     "fn main = {\n  total = total + seen\n  exit total\n}\n"),
    ("build", "zz.keep.main", "persistent data and an initializer"),
    ("put", "draft", "zz.par", "fn child = exit 2\n\nfn main = {\n  if let _ = spawn prog child then print \"up\"\n}\n"),
    ("build", "zz.par.main", "a program with a child"),
    ("put", "draft", "zz.par", "fn child = exit 3\n"),
    ("build", "zz.par.main", "its child changed"),
    ("build", "sketch.open_file", "a program with a typed argument"),
    ("src", "runtime", "draft"),
    ("src", "runtime", "main"),
    ("race",),
]


def answers(kit):
    mine = HERE / f"disk-{kit}.guest"
    mine.unlink(missing_ok=True)
    subprocess.run(["cp", "-c", HERE / f"disk-{kit}", mine], check=True)
    out = []
    b = Boot(kit, mine, name="g")

    def answer(r):
        text = r.stdout.decode().strip()
        return f"{r.returncode} {Path(text).stem if text.endswith('.bin') else text} {r.stderr.decode().strip()}"
    try:
        b.src("open", "main", "draft")
        for step in STEPS:
            if step[0] == "put":
                _, r = b.src("put", *step[1:3], input=step[3].encode(), ok=False)
                out.append((f"put {step[2]}", answer(r)))
            elif step[0] == "build":
                _, r = b.src("build", step[1], "draft", ok=False)
                out.append((f"{step[2]}: {step[1]}", answer(r)))
            elif step[0] == "src":
                _, r = b.src(*step[1:], ok=False)
                out.append((" ".join(step), answer(r)))
            else:
                # main moves while it is built: one of its two programs, whole.
                first = answer(b.src("build", "tests.hello.main")[1])
                text = (HERE / "tree/src/tests/hello.g").read_text()
                text = re.search(r"(?ms)^fn main\b.*?^}$", text)[0].replace("from cell", "from hell") + "\n"
                b.src("put", "draft", "tests.hello", input=text.encode())
                second = answer(b.src("build", "tests.hello.main", "draft")[1])
                seen = []
                def build():
                    for _ in range(6):
                        seen.append(answer(b.src("build", "tests.hello.main", ok=False)[1]))
                t = threading.Thread(target=build)
                t.start()
                b.src("commit", "draft", "moved")
                t.join()
                good = all(s in (first, second) for s in seen) and seen[-1] == second and first != second
                out.append(("main moves between builds", f"{good} {first} {second}"))
        b.halt()
        b = Boot(kit, mine, name="g")
        out.append(("after restart", answer(b.src("build", "zz.par.main")[1])))
        b.halt()
    finally:
        b.close()
        mine.unlink(missing_ok=True)
    return out


got = {}
threads = [threading.Thread(target=lambda k=k: got.__setitem__(k, answers(k))) for k in ("tree", "named")]
for t in threads:
    t.start()
for t in threads:
    t.join()
bad = 0
for (what, a), (_, b) in zip(got["tree"], got["named"]):
    bad += a != b
    print("same  " if a == b else "DIFFER", what, "|", a.replace("\n", " / ")[:170])
    if a != b:
        print("       named |", b.replace("\n", " / ")[:170])
print("no difference" if not bad else f"{bad} differ")
sys.exit(bad != 0)
