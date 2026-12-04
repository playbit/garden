# 2026-12-04, the G primer: its size against what an agent pays for a whole program

[M5 Max host](README.md#november-2026-mac-setups); each program ran on its own
offscreen `incognito=1` instance with the compositor, the gateway and the GPU
cell, three instances at most at once. The agents were Claude Opus 5.5
(`claude-opus-5-5`), each a fresh Claude Code subagent, on commit `68bc7a33`.

[docs/lang-primer.md](../lang-primer.md) is what an agent reads before it
writes a Garden program. Every token of it rides along on every later request
of the agent's session, so the aim is the smallest text that keeps the
programs right. On functions alone the old primer and the language spec were
already enough: six Opus agents solved 42 of 42 function tasks. This entry
measures whole programs instead.

## Method

The [primer benchmark](../../tools/primer-bench/README.md) has 13 tasks of
rising scope, each a whole program graded by building and running it:

| Task | Split | What it needs |
|---|---|---|
| primes | test | printing, loops, exit status |
| wordfreq | dev | strings, records, sorting without recursion |
| tally | test | persistent roots and `commit` across three starts |
| pipeline | dev | three coroutines and channels that close |
| workers | test | four spawned cells answering over one channel |
| palette | dev | a static window with the kit: boxes, colours, text |
| counter | test | buttons and state |
| todo | dev | a field, Enter, rows that toggle on a click |
| grid | test | arrow keys, walls, a board of 64 boxes |
| notes | dev | a field and a persistent list kept across a restart |
| stopwatch | test | redrawing on a timer, `monotime` |
| primeworker | dev | a window that spawns a worker cell and waits on it with `select` |
| calc | test | a button grid, a state machine, integer edge cases |

Each run gave one fresh agent one task in a workspace of its own: a copy of
`src/`, `_build/lang`, and `run-app`, which builds the program and runs it
with scripted clicks and keys, printing its scene nodes, console and exit.
The agent got the primer, the rules (read nothing outside the workspace, no
`garden` tools) and the task, and could read and search `src/` as an agent
in a Garden instance reads its source graph. A hidden check then built the
program from a pristine `src/` and checked its scene nodes, console lines and
exit. Three deliberately broken copies of passing programs (no `commit`, a
wrong label) failed their checks. Dev runs were read in detail to find what
a primer lacked; test runs were only counted.

The cost of a run is its transcript's tokens at Opus 5.5's prices: $4 a
million input tokens, $0.20 cached, $20 output, and $5 for a 5-minute cache
write, which the price table does not list and which is taken as the usual
1.25 times input. A primer's size is what reading it added to the agent's
prompt, in the agent's own tokens. Each primer had one run a task, so the
comparison is the geometric mean over tasks of the cost ratio to the old
primer, with a 90% bootstrap interval over the 13 tasks.

## Numbers

| Primer | Tokens | Passed | Cost a run | Requests | Sources read | Cost against the old primer |
|---|---|---|---|---|---|---|
| One sentence pointing at `src/` | 45 | 13/13 | $1.11 | 19.9 | 12.3 | 1.07 (0.98–1.17) |
| Where to look: the program, the kit's manual, four examples | 159 | 13/13 | $0.83 | 15.9 | 11.7 | 0.88 (0.81–0.94) |
| **The same and six rules: this primer** | **389** | **13/13** | **$0.77** | **14.2** | **9.6** | **0.80 (0.72–0.89)** |
| Those and more rules: the kit, persistence | 805 | 13/13 | $0.81 | 14.1 | 8.8 | 0.84 (0.75–0.93) |
| Those and coroutines, cells, records, keys | 1,190 | 13/13 | $0.78 | 14.2 | 8.2 | 0.81 (0.75–0.89) |
| Those and the kit's loop, building and loading | 1,523 | 13/13 | $0.74 | 12.9 | 9.2 | 0.77 (0.71–0.84) |
| Rules with two code examples | 2,234 | 13/13 | $0.76 | 12.6 | 9.6 | 0.78 (0.72–0.85) |
| The old primer | 2,785 | 13/13 | $0.97 | 17.2 | 12.3 | 1.00 |
| The old primer, with lang.md, home.md and the compiler fixtures readable | 2,810 and what was read | 13/13 | $0.87 | 15.5 | 8.9 | 0.90 (0.82–0.99) |
| A tutorial with examples of every part | 4,704 | 13/13 | $0.79 | 13.3 | 7.8 | 0.77 (0.70–0.86) |

- **Pass rate does not rank primers.** All 130 runs passed, the one-sentence
  primer's too: with the source tree in reach, Opus writes every one of these
  programs and tests it until it works. What a primer changes is how much
  reading and how many requests that takes.
- **The old primer saved nothing measurable** over one sentence (0.94 of its
  cost, 0.85–1.02). It taught syntax the agents did not need and left out the
  kit, persistence, coroutines and cells.
- **159 tokens of pointers recover about 60% of the saving over the old
  primer; six rules more recover the rest.** The rules are the mistakes agents made most: `then`
  before a block, `} else {` on one line, a negative argument in parentheses,
  a typed constant, a variant built with braces, no character literals and
  no number-to-text call, `ui.again` after a click and after a frame, and
  the reserved words. From 389 tokens to 4,704, no further saving is
  resolvable with 13 tasks.
- **A request's context is the price.** Each request carried about 70,000
  tokens of harness and tool definitions, so a run cost about its request
  count times that, read from cache. A thousand primer tokens add $0.0002 to
  a request, $0.003 over the 14 requests of a typical run; the saving above
  is $0.20 to $0.34 a run.

## What the measurement cost

| Round | Primers | Runs | Tokens | Cost |
|---|---|---|---|---|
| 0 | the old primer, and the same with docs | 26 | 44.0 M | $23.94 |
| 1 | one sentence; the tutorial | 26 | 46.5 M | $24.69 |
| 2 | rules with two examples; 805 tokens | 26 | 34.1 M | $20.38 |
| 3 | 1,190 tokens; this primer | 26 | 35.6 M | $20.11 |
| 4 | 1,523 tokens | 13 | 16.0 M | $9.61 |
| 5 | pointers alone | 13 | 20.4 M | $10.82 |
| All | | 130 | 196.5 M | $109.55 |

## Found on the way

- The kit's field applies every key of a frame at once: text typed after an
  Enter in the same frame joins the line the Enter ended. About one window
  run in five read `std.ui.edit` and worked around it. The benchmark types
  slowly enough that it never happened in a check.
- A `while` loop that steps by a variable compiled to C that called
  `__udivti3`, which the cell runtime lacked until `cell/div.c`, so the link
  failed (seen once, in a sieve).
