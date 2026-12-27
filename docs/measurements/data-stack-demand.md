# 2026-12-26, data stack demand, slots in compiler reports

On arm64 macOS 27.2 at `226c7d41c`, build `gmake _build/lang`.
One host check per source variant. These are deterministic counts in
[the stack report](../lang.md#the-stack-report). No guest ran for these
counts. They say nothing about resident bytes, actual overlap or speed.

## One buffer at a time

From the repository root, check both chains with the host compiler.

```python
from pathlib import Path
import subprocess, tempfile

with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "chain.g"
    for n in (8, 65):
        with path.open("w") as f:
            for i in range(n):
                call = f"f{i+1}" if i+1 < n else "yield"
                print(f"fn f{i} = {{\n  {call} ()", file=f)
                print('  var x = buffer int\n  push x 1\n  print x.len "\\n"\n}', file=f)
            print("fn main = f0 ()", file=f)
        subprocess.run(["_build/lang", "check", path])
```

The eight bodies get slots 0 through 7. With 65 the compiler reports
`E026 f64:0 Stacks 65 stacks, the limit is 64`. Each caller constructs
its buffer after its callee has returned. Only one buffer can be live.

## Home and a pathless wait

Run `_build/lang check src sys.home.drawings.main`. In a disposable
source copy, replace `clock.link.child = spawn prog document.main "clock"`
in [drawings.g](../../src/sys/home/drawings.g) with
`let _ = spawn coro document.main`, keeping the argument. This exposes
the placement cost only. It does not retain a working task or separate
the document's globals.

For the last column also change [Request.path](../../src/std/fs.g)
from `str` to `buffer PART byte`. Wrap each explicit path initializer
in a helper that pushes each byte of its `str` argument into an empty
`buffer PART byte` and returns it. Check the same entry each time.

| Report line | Shipped | Clock as coroutine | Also inline path |
|---|---:|---:|---:|
| Static, including six globals | 20 | 20 | 20 |
| drawings.work | 7 | 7 | 1 |
| document.main | separate cell | 6 | 0 |
| document.watch | separate cell | 6 | 0 |
| drawings.recovery.recover | 7 | 7 | 1 |

In the middle column, adding `desktop.own` (12) and `home.desktop`
(10) to static, work, document and watch gives 61 if all are present.
Two `drawings.input` relays (2 each) would take that to 65, even
without recovery. Check actual overlap in a running desktop.

`std.fs.wait` supplies no path. Its common request still goes through
`call` and `exchange`, which handle paths and packed sends. Inlining
isolates the field's contribution to the report. It changes the record
layout and could raise frame and message costs. The server and the
modified client were never exercised together.

## Ten filesystem sessions

Run just `check_stacks` from [fs-wait.py](../../tests/fs-wait.py)
on both entries. The test adds the static count, one of each reported
worker and nine more `serve` instances. It budgets 62 slots for
`sys.fs.main` (43 static) and 64 for `sys.fs.peer.main` (44 static).
This is a service capacity check to preserve when placement changes.
