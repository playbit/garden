#!/usr/bin/env python3
"""grade.py <workspace> [task ...]: grade the tasks a workspace holds.

The program is built from a copy of the pristine src/ (prepare.py makes it)
with only the workspace's src/bench/<task>.g and src/bench/<task>/ added, so
a change to std does not count. Prints one line a task and writes
<workspace>/grade.json.
"""
import json, os, shutil, subprocess, sys, traceback

sys.dont_write_bytecode = True  # no __pycache__ in the repository
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import garden_app
from tasks import TASKS, Check

PRISTINE = os.path.join(garden_app.STATE, "pristine-src")


def grade(ws, name):
    t = TASKS[name]
    mine = os.path.join(ws, "src", "bench", name + ".g")
    if not os.path.exists(mine):
        return {"task": name, "ok": False, "notes": ["no program"]}
    if not os.path.isdir(PRISTINE):
        sys.exit(f"{PRISTINE}: no pristine src/ (prepare.py makes it)")
    gdir = os.path.join(garden_app.STATE, "grading", os.path.basename(ws.rstrip("/")) + "-" + name)
    shutil.rmtree(gdir, ignore_errors=True)
    os.makedirs(gdir)
    subprocess.run(["cp", "-Rp", PRISTINE, os.path.join(gdir, "src")], check=True)
    os.makedirs(os.path.join(gdir, "src", "bench"), exist_ok=True)
    shutil.copy2(mine, os.path.join(gdir, "src", "bench"))
    sub = os.path.join(ws, "src", "bench", name)
    with open(mine) as f:
        source = f.read()
    if os.path.isdir(sub):
        shutil.copytree(sub, os.path.join(gdir, "src", "bench", name))
        for root, _, files in os.walk(sub):
            for fn in files:
                if fn.endswith(".g"):
                    with open(os.path.join(root, fn)) as f:
                        source += "\n" + f.read()
    # A grade that could not be taken, a VM that did not boot or a check
    # that raised, is an error: no verdict on the program, not cached.
    try:
        binary = garden_app.build(os.path.join(gdir, "src"), "bench." + name, gdir)
    except (garden_app.BootFailed, subprocess.TimeoutExpired) as e:
        return {"task": name, "ok": False, "error": True, "notes": ["grader error: " + str(e)[:1500]]}
    except garden_app.Failed as e:
        return {"task": name, "ok": False, "notes": ["build: " + str(e)[:1500]]}
    try:
        run = garden_app.Run(binary)
    except (garden_app.BootFailed, subprocess.TimeoutExpired) as e:
        return {"task": name, "ok": False, "error": True, "notes": ["grader error: " + str(e)[:1500]]}
    except garden_app.Failed as e:
        return {"task": name, "ok": False, "notes": ["FAIL " + str(e)[:1500]]}
    c = Check(run, source)
    error = False
    try:
        t["check"](c)
    except garden_app.Failed as e:
        c.ok = False
        c.notes.append("FAIL " + str(e))
    except Exception:
        c.ok = False
        error = True
        c.notes.append("grader error: " + traceback.format_exc()[-800:])
    finally:
        tree, lines = [], []
        try:
            tree = run.tree()
            lines = run.lines()
        except Exception:
            error = True
        finally:
            run.close()
    return {"task": name, "ok": c.ok, "error": error, "notes": c.notes, "tree": tree[-60:], "console": lines[-60:]}


def main(argv):
    garden_app.exit_on_signals()
    if not argv or argv[0].startswith("-"):
        print(__doc__)
        return 2
    ws = os.path.abspath(argv[0])
    names = argv[1:] or [n for n in TASKS if os.path.exists(os.path.join(ws, "src", "bench", n + ".g"))]
    path = os.path.join(ws, "grade.json")
    old = {}
    if os.path.exists(path):
        with open(path) as f:
            old = {r["task"]: r for r in json.load(f)}
    for n in names:
        r = grade(ws, n)
        old[n] = r
        print(f"{n:12} {'ERROR' if r.get('error') else 'PASS' if r['ok'] else 'FAIL'}  " + "; ".join(x for x in r["notes"] if x.startswith(("FAIL", "build", "no ", "grader")))[:300])
    with open(path, "w") as f:
        json.dump(list(old.values()), f, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
