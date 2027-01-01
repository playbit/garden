# 2027-01-01, a pinned project with the reviewed preparer, trips and calls

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.3 (Darwin 27.3.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 4,096 MiB, EL0 without nesting.

**This measures a prototype.** It repeats the
[Dec 31 entry](pinned-namespace-reads.md) with the resolver that replaced
the one measured there. New is commit `1ac0fd2fc` of
`claude/pinned-project-reads-prototype`, which has the on-demand preparer
of `3981338c2`. Old is `eefafc1e6`, built again to the same program
bytes as on Dec 31. Both prepared from today's Garden tree of 3,816 files,
of which 723 are G, in turn and with four boots each.

```sh
python3 -B tests/pinned-scale.py --tree garden --out DIR
```

| Program | Files read | Bytes read | Folders listed | Trips | Calls, old | Calls, new | Guesses, new |
|---|---:|---:|---:|---:|---:|---:|---:|
| `tests.hello.main` | 2 | 14,051 | 2 | 756 | 5 | 5 | 0 |
| `tests.clicker.main` | 5 | 40,066 | 4 | 961 | 10 | 8 | 0 |
| `sys.home.main` | 205 | 2,821,125 | 31 | 1,960 | 237 | 139 | 70 |

- Files, bytes, listings and trips were the same in old and new, and in
  every sample. A call is one entry into the preparer, which then wants
  nothing more or a list of folders and files.
- A guess is what a walk wanted after its first unknown name. Home
  needed all 70, since it read no file and listed no folder more than the
  old one.
- Both ways of reading and both preparers gave the same record root for
  each program.
- The artwork, large and full trees had the trips and reads of the Dec 31
  entry for Hello and Clicker. They ran with new alone.
- Preparing Hello had the memory of the Dec 31 entry, 48 to 53 MiB more than
  idle.

**The times say nothing about the change.** Other work held the one-minute
load average between 70 and 172. In the two pairs of runs that are
compared here the whole capture, which is the same code in both, took a median
of 2.5 s beside old and 6.1 s beside new.
