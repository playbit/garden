#!/usr/bin/env python3
"""report.py <transcripts-dir>: grade finished agents and tabulate a round.

Reads _build/primer-bench/results/agents.txt, lines `condition task agent-id`
(of two lines for one condition and task, the later counts), and each agent's
Claude Code transcript, <transcripts-dir>/<agent-id>.output or .jsonl. Grades
the workspace of each agent that finished, once, caching the grade in
results/<condition>-<task>.json, and prints a markdown table a condition and
a table of each task's cost a condition.
"""
import argparse, json, math, os, re, statistics, sys
from datetime import datetime

sys.dont_write_bytecode = True  # no __pycache__ in the repository
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import garden_app, grade
from tasks import TASKS

RESULTS = os.path.join(garden_app.STATE, "results")

# USD per million tokens, Opus 5.5 (claude-api skill: input 4, cache read 0.20, output 20;
# cache writes, all 5-minute here, at the usual 1.25x input).
PRICE = {"input_tokens": 4.0, "cache_creation_input_tokens": 5.0, "cache_read_input_tokens": 0.2, "output_tokens": 20.0}


def transcript(tdir, aid):
    for ext in (".output", ".jsonl"):
        path = os.path.join(tdir, aid + ext)
        if os.path.exists(path):
            return path
    return None


def prompt_size(u):
    return (u.get("input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)


def analyze(path):
    """What an agent spent: its API requests, tokens and cost, run-app calls,
    minutes, whether it finished, and the tokens its Read of TASK.md added to
    its prompt (the next request's prompt size minus that request's)."""
    usage, order, cmds = {}, [], []
    first = last = read_rid = None
    finished, stop = False, None
    with open(path) as f:
        for line in f:
            try:
                d = json.loads(line)
            except json.JSONDecodeError:  # a running agent's line, half written
                continue
            ts = d.get("timestamp")
            if ts:
                last = datetime.fromisoformat(ts.replace("Z", "+00:00"))
                first = first or last
            if d.get("type") != "assistant":
                continue
            m = d["message"]
            stop = m.get("stop_reason")
            rid = d.get("requestId") or m.get("id")
            if m.get("usage"):
                if rid not in usage:
                    order.append(rid)
                usage[rid] = m["usage"]
            for b in m.get("content", []):
                if b.get("type") != "tool_use":
                    continue
                inp = b.get("input", {})
                if b["name"] == "Bash":
                    cmds.append(inp.get("command", ""))
                elif b["name"] == "Read" and "TASK.md" in inp.get("file_path", "") and read_rid is None:
                    read_rid = rid
                elif b["name"] == "SubagentHandback":
                    finished = True
    delta = None
    if read_rid in usage:
        i = order.index(read_rid)
        if i + 1 < len(order):
            delta = prompt_size(usage[order[i + 1]]) - prompt_size(usage[read_rid])
    tok = {k: sum(u.get(k) or 0 for u in usage.values()) for k in PRICE}
    return {
        "finished": finished or stop == "end_turn",
        "requests": len(usage),
        "usd": sum(tok[k] * PRICE[k] for k in PRICE) / 1e6,
        "run_app": sum(len(re.findall(r"\./run-app\b(?! --help)", c)) for c in cmds),
        "minutes": round((last - first).total_seconds() / 60, 1) if first else 0,
        "delta": delta,
    }


def graded(cond, task):
    """The workspace's grade, from the cache or graded now and cached."""
    path = os.path.join(RESULTS, f"{cond}-{task}.json")
    if not os.path.exists(path):
        ws = os.path.join(garden_app.STATE, "ws", f"{cond}-{task}")
        if not os.path.isdir(ws):
            sys.exit(f"{ws}: no such workspace")
        print(f"grading {cond}-{task}", file=sys.stderr)
        r = grade.grade(ws, task)
        if r.get("error"):
            sys.exit(f"{cond}-{task}: the grade could not be taken; run report.py again\n" + "\n".join(r["notes"]))
        with open(path, "w") as f:
            json.dump(r, f, indent=1)
    with open(path) as f:
        return json.load(f)


def primer_tokens(deltas, floor, floor_tokens):
    """A condition's primer tokens: its median TASK.md delta minus the floor
    condition's, plus the floor's own primer tokens."""
    if floor not in deltas:
        return {}
    base = statistics.median(deltas[floor])
    return {c: round(statistics.median(v) - base + floor_tokens) for c, v in deltas.items()}


def table(rows, tokens, against):
    by = {}
    for r in rows:
        by.setdefault(r["cond"], {})[r["task"]] = r
    order = sorted(by, key=lambda c: (tokens.get(c) is None, tokens.get(c) or 0, c))
    ref = by.get(against, {})
    print(f"| Primer | Tokens | Pass (dev, test) | Cost a run | Median | Requests | run-app | Minutes | Cost vs {against}, geo. mean |")
    print("|---|---|---|---|---|---|---|---|---|")
    for c in order:
        rs = list(by[c].values())
        n = len(rs)
        dev = [r for r in rs if r["split"] == "dev"]
        test = [r for r in rs if r["split"] == "test"]
        common = [t for t in by[c] if t in ref]
        gm = "-"
        if common:
            gm = f"{math.exp(sum(math.log(by[c][t]['usd'] / ref[t]['usd']) for t in common) / len(common)):.2f}"
        docs = any(os.path.isdir(os.path.join(garden_app.STATE, "ws", f"{c}-{t}", "docs")) for t in by[c])
        print(f"| {c} | {tokens.get(c, '?')}{' + docs' if docs else ''} | "
              f"{sum(r['ok'] for r in rs)}/{n} ({sum(r['ok'] for r in dev)}/{len(dev)}, {sum(r['ok'] for r in test)}/{len(test)}) | "
              f"${sum(r['usd'] for r in rs) / n:.2f} | ${statistics.median(r['usd'] for r in rs):.2f} | "
              f"{sum(r['requests'] for r in rs) / n:.1f} | {sum(r['run_app'] for r in rs) / n:.1f} | "
              f"{sum(r['minutes'] for r in rs) / n:.1f} | {gm} |")
    print()
    print("| Task | split | " + " | ".join(order) + " |")
    print("|---|---|" + "---|" * len(order))
    for t in TASKS:
        if not any(t in by[c] for c in order):
            continue
        cells = []
        for c in order:
            r = by[c].get(t)
            cells.append("-" if r is None else f"{'' if r['ok'] else 'FAIL '}${r['usd']:.2f}")
        print(f"| {t} | {TASKS[t]['split']} | " + " | ".join(cells) + " |")
    print(f"\n{len(rows)} agent runs, ${sum(r['usd'] for r in rows):.2f} in all")


def main():
    garden_app.exit_on_signals()
    ap = argparse.ArgumentParser(description="Grade the finished agents of results/agents.txt and print the tables of a round.")
    ap.add_argument("transcripts", help="the directory of the agents' transcripts, <agent-id>.output or <agent-id>.jsonl")
    ap.add_argument("--against", metavar="NAME", default="primer", help="the condition each cost is compared with (default primer)")
    ap.add_argument("--floor", metavar="NAME", default="none", help="the condition primer tokens are measured from (default none)")
    ap.add_argument("--floor-tokens", metavar="N", type=int, default=45, help="the floor condition's primer tokens (default 45)")
    args = ap.parse_args()
    agents = os.path.join(RESULTS, "agents.txt")
    if not os.path.exists(agents):
        sys.exit(f"{agents}: no such file (a line `condition task agent-id` an agent)")
    runs = {}
    with open(agents) as f:
        for line in f:
            words = line.split()
            if len(words) >= 3:
                runs[(words[0], words[1])] = words[2]
    rows, deltas = [], {}
    for (cond, task), aid in runs.items():
        path = transcript(args.transcripts, aid)
        if not path:
            continue
        a = analyze(path)
        if a["delta"] is not None:
            deltas.setdefault(cond, []).append(a["delta"])
        if not a["finished"]:
            continue
        g = graded(cond, task)
        a.update(cond=cond, task=task, split=TASKS[task]["split"], ok=g["ok"])
        rows.append(a)
    if not rows:
        print("no agent of results/agents.txt has finished")
        return
    table(rows, primer_tokens(deltas, args.floor, args.floor_tokens), args.against)


if __name__ == "__main__":
    main()
