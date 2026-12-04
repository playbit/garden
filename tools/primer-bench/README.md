# Primer benchmark

The benchmark measures how well a primer, a short text about G and Garden
such as [docs/lang-primer.md](../../docs/lang-primer.md), lets an agent write
whole Garden programs. Each run gives one fresh agent one task in a workspace
of its own. The workspace holds a copy of `src/`, `_build/lang` and
`run-app`, which builds the agent's program and runs it in a throwaway
Garden. Its `TASK.md` holds the primer, the rules of the run and the task.
A hidden test then grades the program, and the agent's transcript says what
the run cost. A condition is a name for one primer, with or without a `docs/`
folder the agent may read.

- `tasks.py` holds the 13 tasks: what the agent is told and the automatic
  check that grades its program.
- `prepare.py <condition> <primer-file> <task> [--docs DIR]` makes the
  workspace `_build/primer-bench/ws/<condition>-<task>` and prints its path.
- `garden_app.py` is the workspace's `run-app`. It builds a program from a
  source tree and runs it on an offscreen, incognito instance with scripted
  input, then prints the program's scene nodes, console lines and how its
  cell ended. `run-app --help` lists the steps.
- `grade.py <workspace> [task ...]` grades a workspace's programs, each built
  from the pristine `src/` with only the workspace's `src/bench/<task>.g`
  and `src/bench/<task>/` added, so a change to `std` does not count.
- `report.py <transcripts-dir>` grades each finished agent and prints the
  round's tables.

## Dev and test tasks

Each task is a dev task or a test task. A dev task's runs may be read in
detail, transcript and program, to learn what a primer lacks. A test task's
runs are only counted, so that a primer is not fitted to them. The report
gives each condition's passes for both.

## A round

Build Garden with `gmake` first. Then, for each condition and task:

```sh
python3 tools/primer-bench/prepare.py primer docs/lang-primer.md todo
```

Start one fresh agent for each workspace `<ws>` it prints, with this prompt:

> Your whole task is in the file `<ws>/TASK.md`. Read it first, completely,
> and then follow it exactly, including its rules about what you may read.

Append a line `condition task agent-id` for each agent to
`_build/primer-bench/results/agents.txt`. Once agents have finished, run

```sh
python3 tools/primer-bench/report.py <transcripts-dir>
```

where `<transcripts-dir>` holds each agent's Claude Code transcript as
`<agent-id>.output` or `<agent-id>.jsonl`. For agents started with the Agent
tool it is the session's `tasks` directory. The report grades each finished
agent's workspace once and caches the grade in
`results/<condition>-<task>.json`. It prints a table a condition: primer
tokens, passes, the mean and median cost a run, requests, `run-app` calls,
minutes, and the geometric mean of each task's cost against the condition
`--against` names (`primer` by default). A second table gives each task's cost
a condition. A primer's tokens are what reading `TASK.md` added to the
agent's prompt, less what the `--floor` condition's added (`none` by
default), plus that condition's own primer tokens, `--floor-tokens` (45 by
default).

## State and instances

Everything the benchmark makes is under `_build/primer-bench/`: `ws/`, the
workspaces; `pristine-src/`, the copy of `src/` that `prepare.py` makes the
first time and that workspaces and grading start from; `grading/`, `bin/`,
`locks/` and `results/`. Delete `pristine-src/` to start from a newer
`src/`.

Each `run-app` call and each graded task boots its own instance and halts it
at the end. At most three run at once, or `PB_SLOTS` of them: a slot is a
file under `locks/` that its holder keeps locked with flock, and a call
waits up to 8 minutes for one, less than the 10-minute shell timeout
`TASK.md` gives agents. A `run-app` killed by a signal halts its instance.
One killed outright leaves its instance named in its slot, and the next
holder of the slot ends that instance first, finding its vzrun by the pid
file or the command line.
