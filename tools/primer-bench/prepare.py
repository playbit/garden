#!/usr/bin/env python3
"""prepare.py <condition> <primer-file> <task> [--docs DIR]: make a workspace.

Makes _build/primer-bench/ws/<condition>-<task>, afresh, with a copy of the
pristine src/, _build/lang, a run-app wrapper and TASK.md, the agent's whole
task: the primer, the rules and the task's words. The pristine src/ is a copy
of the repository's, made the first time and reused after. With --docs, DIR
is copied into the workspace as docs/, which TASK.md then allows reading.
Prints the workspace's path.
"""
import argparse, os, re, shlex, shutil, subprocess, sys

sys.dont_write_bytecode = True  # no __pycache__ in the repository
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import garden_app
from tasks import TASKS

REPO, STATE = garden_app.REPO, garden_app.STATE
PRISTINE = os.path.join(STATE, "pristine-src")

PROMPT = """You will write one Garden program. Garden is an operating system whose programs are written in G, its app language. What you know of Garden and G comes from the primer below and from the source tree in your workspace.

<primer>
{primer}
</primer>

## Your workspace and tools

Work only in {ws}. Begin every shell command with `cd {ws} && `.

- `src/` is your copy of Garden's source tree: the standard library (`std`), system programs (`sys`), tests and demos (`tests`). Read anything under src/, by file or with `_build/lang list src <namespace>`, `_build/lang show src <name>` and `_build/lang find src <name>`; check a program with `_build/lang check src <namespace>.main`.
- `./run-app <namespace> [steps...]` builds `<namespace>.main` from src/, starts it as a client of the compositor in a fresh Garden instance, runs the steps, and prints the program's scene nodes (what it draws, with each node's place, size, colour and text), its console lines and how its cell ended. `./run-app --help` lists the steps: clicks, clicks on a text, keys, typing, restarting the program. It may wait for a free instance, so give its shell command a timeout of 600000 ms.
- Rules: read and search nothing outside {ws}{docs_rule}: not the repository's other files (docs, AGENTS.md, compiler sources) and not the web. Do not use the garden MCP tools or `_build/garden`. Write only under src/bench/.

## Your task

{spec}

Put the program in src/bench/{name}.g (and more files under src/bench/{name}/ if you want). A hidden test grades it as the task describes, in a fresh instance with an unchanged standard library. Test it yourself with ./run-app until it does what the task says. Use at most 60 run-app calls.

## When you finish

Reply in at most 12 lines: DONE or GAVE UP; which files or definitions outside src/bench you read (paths or names); what the primer lacked or got wrong for this task, if anything.
"""


def pristine():
    """The pristine src/, copied from the repository's the first time."""
    if not os.path.isdir(PRISTINE):
        tmp = f"{PRISTINE}.{os.getpid()}"
        os.makedirs(STATE, exist_ok=True)
        subprocess.run(["cp", "-Rp", os.path.join(REPO, "src"), tmp], check=True)
        os.rename(tmp, PRISTINE)
    return PRISTINE


def prepare(cond, primer_file, name, docs):
    with open(primer_file) as f:
        primer = f.read().strip()
    ws = os.path.join(STATE, "ws", f"{cond}-{name}")
    shutil.rmtree(ws, ignore_errors=True)
    # A grade of the workspace this one replaces is stale.
    try:
        os.remove(os.path.join(STATE, "results", f"{cond}-{name}.json"))
    except FileNotFoundError:
        pass
    os.makedirs(os.path.join(ws, "_build"))
    subprocess.run(["cp", "-Rp", pristine(), os.path.join(ws, "src")], check=True)
    os.symlink(os.path.join(REPO, "_build", "lang"), os.path.join(ws, "_build", "lang"))
    runapp = os.path.join(ws, "run-app")
    with open(runapp, "w") as f:
        app = os.path.join(os.path.dirname(os.path.realpath(__file__)), "garden_app.py")
        f.write(f'#!/bin/sh\nexec python3 {shlex.quote(app)} --src {shlex.quote(ws + "/src")} "$@"\n')
    os.chmod(runapp, 0o755)
    docs_rule = ""
    if docs:
        shutil.copytree(docs, os.path.join(ws, "docs"))
        docs_rule = " (its docs/ folder is yours to read)"
    with open(os.path.join(ws, "TASK.md"), "w") as f:
        f.write(PROMPT.format(primer=primer, ws=ws, docs_rule=docs_rule, spec=TASKS[name]["spec"], name=name))
    return ws


def main():
    ap = argparse.ArgumentParser(description="Make a workspace for one agent and print its path.")
    ap.add_argument("condition", help="the condition's name, a word such as cur")
    ap.add_argument("primer", help="the primer's file, given whole in TASK.md")
    ap.add_argument("task", help="one of: " + " ".join(TASKS))
    ap.add_argument("--docs", metavar="DIR", help="a directory copied into the workspace as docs/, which the agent may read")
    args = ap.parse_args()
    if not re.fullmatch(r"[\w.-]+", args.condition):
        ap.error(f"{args.condition}: a condition's name is a word")
    if args.task not in TASKS:
        ap.error(f"{args.task}: not a task")
    if args.docs and not os.path.isdir(args.docs):
        ap.error(f"{args.docs}: not a directory")
    print(prepare(args.condition, args.primer, args.task, args.docs))


if __name__ == "__main__":
    main()
