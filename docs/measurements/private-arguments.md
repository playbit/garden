# 2026-12-27, private arguments, copies and binary bytes

One build per variant at `1317d12b4` on the M5 Max host, C path.
Count explicit copies in generated C before optimization and bytes of
the final cell binary. Each version of the buffer example ran once in
the [Garden VM](README.md#november-2026-mac-setups), EL0.
The Mac was busy with other builds. No timings.

## One value and one view

Save as `independent.g` and run `_build/lang build independent.g > trial.c`
after `gmake`.

```text
fn put xs view int, n int = { xs[0] = n }

fn both old buffer int, dst view int -> int = {
  put dst 99
  let saved = old[0]
  put old 42
  assert old[0] == 42
  saved
}

fn main = {
  var xs = buffer int
  push xs 7
  let result = both xs xs
  print "saved " result " caller " xs[0] "\n"
}
```

The caller sees that the view may change the value, and the callee
passes its own parameter to a writer. Each takes a stack and copies
eight bytes of length and eight of data. For this one call only, replace
the caller's stack claim and `g_copy` with `fr->t5 = fr->t2;`, the
callee's with `g_vec_int* v_old_3 = p_old_3;`, or both. Leave the
original owners and releases in place. Build each in its own empty
directory with `_build/app-backend --direct _build/app.env trial.c DIR`
and run `./run.sh DIR/app.bin`.

| Copy kept | Bytes copied | Binary bytes | Saved value | Caller sees |
|---|---:|---:|---:|---:|
| Both, as emitted | 32 | 60,976 | 7 | 99 |
| Caller | 16 | 60,848 | 7 | 99 |
| Callee | 16 | 60,864 | 7 | 99 |
| Neither, deliberately wrong | 0 | 60,704 | 99 | 42 |

One copy preserves both observations. Without it the two writes land
in the same buffer. These edits test [the proposed rule](../lang_plan.md#passing-and-returning-values)
on one call. They establish no general proof of exclusivity.

## Filesystem calls

In a scratch tree replace only the body of [`std.fs.call`](../../src/std/fs.g)
with `exchange s q ""`. This shares the code that takes both
endpoints, sends a request and waits for a reply. For each tree and
entry below, use `_build/lang build TREE ENTRY > trial.c` and the same
backend command. Count calls to `g_pack_Request` in the generated C
(`g_pack_2_Request` in Home). A site for a possible prefix costs code
even when a call sends none.

Compare a second edit starting from the original tree. Keep `call`
unchanged. In `exchange`, for a nonempty prefix, validate its length
and operation, take both endpoints, set `busy`, send the prefix and
clear `busy`. Return `Offline` on send failure. Restore both endpoints
on success. Finish with `call s q` for every path. There is no suspension
between putting the endpoints back and taking them again.

| Entry | Request path | Pack sites | Generated C bytes | Binary bytes |
|---|---|---:|---:|---:|
| `tests.fs_wait_bench.main` | Original | 17 | 338,438 | 114,100 |
| | All through `exchange` | 26 | 374,620 | 120,548 |
| | Prefix then `call` | 17 | 351,831 | 116,804 |
| `sys.home.drawings.main` | Original | 195 | 15,388,931 | 3,246,140 |
| | All through `exchange` | — | Emitter full | — |
| | Prefix then `call` | 195 | 15,454,540 | 3,262,316 |

The [emitter](../../lang/emit.h) reports a 16 MiB limit split across
separate buffers. No limit was raised. The second edit kept the
ordinary path small but still added code. These are build comparisons.
Session failure and cancellation need separate tests before changing
the library.
