# 2026-12-27, one filesystem request path, and what repeating it costs in C

[M5 Max Garden VM](README.md#november-2026-mac-setups), Mac target. One
build for each number, no timings. The machine ran other builds.

**In native G, [`std.fs.call`](../../src/std/fs.g) can be `exchange s q ""`.
It passes the tests below and takes 1,824 bytes off Home. Only C emission
stops it.** The change is on the branch
[`claude/std-fs-plain-request-path`](https://github.com/playbit/garden/tree/claude/std-fs-plain-request-path).

## Native binaries

Revision `e03eeb59b`, with the compiler of `5f0aaab5d`.

| Program | Separate `call` | `exchange s q ""` |
|---|---:|---:|
| `sys.home.session` | 2,578,044 | 2,576,220 |
| `sys.home.drawings.main` | 2,573,932 | 2,572,108 |
| `tests.fs_wait.main` | 173,732 | 171,924 |
| `tests.fs_wait_bench.main` | 125,572 | 123,764 |
| `tests.fs_session.main` | 130,564 | 128,740 |
| `sys.text_editor.main` | 513,892 | 514,628 |

The client of `tests/fs-wait.py` holds at most 10 data stacks with either.
Home holds at most 15 in the settings test described below. A scratch runtime
printed each new highest count.

In C the same edit changes 82 of 360 programs. It adds 19.5 MB to 81, and
`sys.home.drawings.main` does not fit. `lang check` refuses the tree for
the same reason, so it can be neither built by `gmake` nor imported.

These passed with native G builds of `exchange s q ""`, 75 programs in place
of the C ones in an image:

- `tests.fs_session`: a rival caller gets `Busy` through both parts of a long
  path. A canceled wait, a lost reply or a refused first or second part
  leaves the session `Offline`. `follow` still receives in a select.
- `tests/fs-wait.py`: ten sessions, one save waking nine waits, and 112
  abandoned waits.
- `tests/fs-replicas.py`, with `tests.replica_weather` in C. Native G refuses
  that program on main too.
- `tests/fs-local.py` as far as its boots from a stored root. They need the
  build port, which a repacked image does not get.
- `tests/home-settings.py` with native Home, its child programs and the file
  service: the clock, the text editor, themes and three reboots. The last
  part opens six drawings. It needs the build port, which a boot line that
  supplies the child programs turns off.

## What each further call costs in C

The C path writes a function that can wait into each of its callers, once
a call. This program calls `call` 1, 8 or 32 times. A request and a reply
have 264 bytes. Native G writes `call` once.

```text
type Request = rec op int, data arr 256 byte
type Reply = rec n int, data arr 256 byte
type Port = rec tx wchan Request, rx rchan Reply

fn call p ref Port, q Request -> Reply = {
  let sent = send p.tx q
  if let r = recv p.rx then return r
  Reply { n = if sent then 1 else 0 }
}

fn echo rx rchan Request, tx wchan Reply = {
  for q in rx { let _ = send tx Reply { n = q.op } }
}

fn main = {
  let tx, requests = channel Request 32
  let answers, rx = channel Reply 32
  let _ = spawn coro echo requests answers
  var p = Port { tx, rx }
  var sum = 0
  sum = sum + (call (ref p) { op = 0 }).n
  print "sum " sum "\n"
}
```

| Calls | Generated C | Binary |
|---:|---:|---:|
| 1 | 155,120 | 70,448 |
| 8 | 166,086 | 74,056 |
| 32 | 204,725 | 81,896 |

A further call costs about 1,600 bytes of C and 370 of binary. A counting
build of the compiler added up the second and later copies of each function
that waits, without copies inside copies or functions with block arguments.
Revision `5f0aaab5d`:

| Program | Repeated copies | Their C bytes | Share of its C |
|---|---:|---:|---:|
| `sys.home.drawings.main` | 326 | 3,960,438 | 26% |
| `sys.fs.main` | 80 | 1,859,648 | 33% |
| `tests.fs_wait.main` | 153 | 2,411,241 | 76% |
| `sys.text_editor.main` | 15 | 108,581 | 6% |

## Submitting a request without waiting

`std.mailbox.post` in place of the three `send` in `call` and `exchange` leaves
the receive as the only wait. In C that takes 16,888 bytes off Home's drawings
program, of 3,247,100 at `5f0aaab5d`. Native G writes the waits once in any
case, so there is little to save. `send` stays, for these reasons:

- `post` has to be a second way to submit a request, and it simplifies
  nothing. `exchange s q ""` already leaves one place that sends.
- Native G cannot post a message with a variable-size field, as a request has.
  It waits instead, and the native suite's exporter refuses the program.
- A canceled long path can stop between its parts today. Posted, the MOVE,
  COPY or OPEN in the second part arrives after its caller gave up.

A request without a prefix makes no such difference. The Channel has room for
it, so a canceled save arrives either way.
