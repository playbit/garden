# 2026-12-27, the filesystem service without arrangements for data stacks

[M5 Max Garden VM](README.md#november-2026-mac-setups), Mac target. Main is
`e03eeb59b`. One build for each size.

The service took seven steps to keep values off a session's data stacks. Now
each function holds its own. An archive being staged and the last used branch
view each keep their rows and heads in globals instead of sharing them.

| `sys.fs.main` | Main | Now |
|---|---:|---:|
| Native G, binary | 1,040,280 | 1,040,088 |
| Generated C | 5,584,669 | 5,595,867 |
| Native G, most stacks held | 43 | 45 |
| C path, most stacks held | 42 | 44 |
| Native G, opening a project of 500 saves | 896 ms (784–1,152) | 922 ms (848–1,017) |

The stacks are those of the service while `tests/fs-wait.py` runs its client
with ten sessions. A scratch runtime printed each new highest count. The two
more are the second pair of globals, held from the start. A cell has 64.

The times are medians and ranges of seven boots each, turn about, on a machine
that ran other builds. `tests.record_project` opened the same disk. The
difference is within the spread.
