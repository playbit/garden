# 2027-01-01, a pinned project read several namespaces at a time, trips and calls

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.3 (Darwin 27.3.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 4,096 MiB, EL0 without nesting.

**This measures a prototype.** It repeats the
[Dec 31 entry](pinned-namespace-reads.md) with a preparer that asks for
several namespaces at once, where the one measured there asked for one
folder or file. New is commit `1ac0fd2fc` of
`claude/pinned-project-reads-prototype`. It has the resolver of
`3981338c2`, whose calls to list and read were rewritten to join it to the
reader. Old is `eefafc1e6`, built again to the same program
bytes as on Dec 31. Both prepared from today's Garden tree of 3,816 files,
of which 723 are G.

New ran four times on that tree and once on each of the small, artwork, large
and full trees. Old ran twice, beside the last two runs of new. Its first two
runs failed before they booted, because the built program did not match its
record of inputs. A run is two
boots after the import.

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
  nothing more or a list of namespaces.
- A guess is what a walk wanted after its first unknown name. None
  failed. Home needed all 70, since it read no file and listed no folder more
  than the old one.
- Both ways of reading and both preparers gave the same record root for
  each program.
- The artwork, large and full trees had the trips and reads of the Dec 31
  entry for Hello and Clicker. They ran with new alone.
- Preparing Hello added 52.7 to 53.1 MiB to what Garden held idle, on the four
  big trees and in all boots but one. That one had 67.8 MiB idle instead of
  44.1 and added 29.1. The small tree's own program added 48.4.
- On Dec 31 Hello added 48 MiB on the full tree, so that one rose. Old was not
  run on it again, and the cause is not known.

**The times say nothing about the change.** Other work held the one-minute
load average between 70 and 172 when it was read. The whole capture is the
same code in both. In the two pairs of runs, eight warm captures took a
median of 2.5 s beside old and eight took 6.1 s beside new.
