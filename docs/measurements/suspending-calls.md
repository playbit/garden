# 2026-12-27, suspending calls, emitted bytes and coroutine frames

[M5 Max Garden VM](README.md#november-2026-mac-setups), EL0, Mac
target, revision `5f0aaab5d`. One sample per build, no timings.
Native builds ran [the test driver](https://github.com/playbit/garden/blob/e03eeb59b/tests/compiler/build.py)
in an existing image. A clean bootstrap is still to be demonstrated.

## One yield

Each level chooses one of two calls to the previous function. Both
reach the same `yield`. Run this from the repository root after `gmake`
and `gmake _build/native/snapshot _build/native/export`.

```python
from pathlib import Path
import subprocess

tree = Path("_build/branches")
tree.mkdir(exist_ok=True)
(tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
roots = []
for n in (0, 4, 8, 10, 12, 13, 14):
    name = f"wait{n}"
    f = "leaf"
    s = "fn leaf x int -> int = { yield ()\n  x + 1 }\n"
    for i in range(n):
        s += f"fn step{i} x int -> int = if x < {i+1} then {f} (x + 1) else {f} (x - 1)\n"
        f = f"step{i}"
    path = tree / (name + ".g")
    path.write_text(s + f'fn main = {{ print ({f} 5) "\\n" }}\n')
    roots.append(name + ".main")
    with Path("_build", name + ".c").open("wb") as out:
        subprocess.run(["_build/lang", "build", path], stdout=out, check=n < 14)
subprocess.run(["python3", "-Bu", "tests/compiler/build.py", "--tree", tree,
                "--out", "_build/branches-bin", *roots], check=True)
```

Count `co->state = N;` assignments in the standalone C output.
Use the cell compiler and flags in `_build/app.env` with
`-fsyntax-only -Xclang -fdump-record-layouts` to read the size of
`struct g_fr_main`. Native bytes are the whole linked binary. Generated
C bytes measure pressure on the emitter. Frame bytes measure one
fixed-size C coroutine frame, excluding data stacks and pool rounding.

| Levels | Generated C bytes | Resume sites | C frame bytes | Native binary bytes |
|---:|---:|---:|---:|---:|
| 0 | 148,405 | 1 | 64 | 69,596 |
| 4 | 161,640 | 16 | 1,024 | 70,140 |
| 8 | 387,066 | 256 | 16,384 | 70,700 |
| 10 | 1,119,062 | 1,024 | 65,536 | 70,972 |
| 12 | 4,135,352 | 4,096 | 262,144 | 71,244 |
| 13 | 8,165,878 | 8,192 | 524,288 | 71,388 |
| 14 | Emitter full | — | — | 71,516 |

At 14 levels the G file takes 1,087 bytes. The C output includes the file path.
Replacing the yield with a space in `_build/direct14.g` gives 156,270
bytes of C. With it the individual program check succeeds,
but whole-tree `lang check` and `lang assets` both hit the emitter's
reported 16 MiB limit. `_build/native/export --check _build/branches`
uses [validation without output](https://github.com/playbit/garden/blob/8fa5d440f/tests/compiler/late.c) and
accepts the tree. This case cannot establish diagnostic parity.

In the same build the layout dump
gives 1,014,256 bytes for `g_fr_work` in Home drawings, 660,544 for
`g_fr_desktop` in Home and 1,208,752 for `g_fr_main` in the filesystem.
Native machine stack use needs its own measurement.

## One filesystem request path

Repeat the [empty prefix variant](private-arguments.md#filesystem-calls)
on the two trees. Keep `follow` unchanged. Run the driver above with
each tree and the three roots below. Use distinct output directories.
For the C path use `_build/lang build TREE ROOT`.

| Program | Original native bytes | Shared request native bytes | Shared request C emission |
|---|---:|---:|---|
| `sys.home.session` | 2,577,964 | 2,576,156 | Emitter full |
| `sys.home.drawings.main` | 2,573,852 | 2,572,044 | Emitter full |
| `tests.fs_wait_bench.main` | 125,508 | 123,700 | 374,620 bytes |

Each native binary shrank by 1,808 bytes. The validation walk
accepted both trees with 13,716 definitions and 363 programs each.
These are build results.
[Image acceptance](../native_compiler_plan.md#3-switch-ordinary-image-programs)
still includes running Home, testing failures and verifying recovery.
