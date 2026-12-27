# 2026-12-26, branches of one history, fork, save, reopen and storage

**A fork is one small save.** It adds 5.4 pages (22 KiB) and copies no
file, with 64 earlier saves or 512. A save on a branch keeps as much as the
same save on a project without branches. With 64 earlier saves, 64 bytes
took 12.0–18.7 ms against 10.1–10.7 ms, and 207–228 KiB written against
173–198. Reopening costs what the project's whole history costs, and at 512
saves that takes over two seconds, with branches or without.

Every project has had Main since. A save there costs what a save on a branch
costs, so the rows without branches are from before that, at `d3e0594f9`.

This compares three ways of working on the same project:

- **Branches** of one history, [GRDNFIL9](../store.md#projects-with-branches-grdnfil9).
- **No branches**, the same saves on a plain project.
- **Prefix forks**, the older [GRDNBRN1](../store.md#local-project-branches-grdnbrn1)
  copy of a whole project's record prefix, one boot for each fork.

## 64 earlier saves

32 forks, then a save of 64 bytes on each branch, then one of 64 KiB. Three rounds, with the order of the
three ways changed. Times are the range of each round's median.

| Per operation | Pages kept | Written to the disk | Time |
| --- | --- | --- | --- |
| Fork, new entry | 5.3–5.5 | 198–215 KiB | 24.9–30.7 ms |
| Open a branch in a running service | 0 | 0 | 0.2 ms |
| First edit, 64 bytes, on a branch | 5.4 | 207–228 KiB | 12.0–18.7 ms |
| Same save, no branches | 5.6 | 173–198 KiB | 10.1–10.7 ms |
| Second edit, 64 KiB, on a branch | 26.5–26.6 | 525–583 KiB | 22.2–37.6 ms |
| Same save, no branches | 26.6 | 496–501 KiB | 22.0–25.0 ms |

A page is 4 KiB. For 64 bytes the disk takes about 3,300 to 3,650 times the
bytes saved on a branch and 2,800 to 3,200 times without. For 64 KiB it is
8 to 9 times and 8 times. The branches were measured after the forks, so
their history was 33 records longer. How much of the difference that
explains was not measured. Each fork and save ends with SYNC and
two to three flushes.

A project's first mount also sets 2 MiB aside once, so that a branch can
be closed on a full disk.

A prefix fork needs a boot of its own. It wrote about 176 KiB more than an
idle boot, and that boot verified the whole prefix.

## 512 earlier saves

Two ways, three rounds, with the order changed.

| Per operation | Pages kept | Written to the disk | Time |
| --- | --- | --- | --- |
| Fork | 5.4 | 307–557 KiB | 89.8–99.2 ms |
| 64 bytes on a branch | 5.6 | 208–464 KiB | 24.9–37.3 ms |
| 64 bytes, no branches | 5.4 | 547–567 KiB | 17.8–30.8 ms |
| 64 KiB on a branch | 26.6 | 570–1,065 KiB | 29.6–36.4 ms |
| 64 KiB, no branches | 29.8 | 958–967 KiB | 27.1–46.1 ms |

What a save on a branch keeps does not grow with history. Without branches
64 KiB kept 29.8 pages here and 26.6 with 64 saves, for a reason not looked
into. What is written does grow, with and without branches. In one round of the branches the store wrote about half
as much from the first boot on. The pages kept were the same. The cause is
not known.

## Cold reopen

| Records in the project | Branches | No branches |
| --- | --- | --- |
| 64 or 65 | 43–47 ms | 39–42 ms |
| 96 or 97 | 97–100 ms | 88–95 ms |
| 128 or 129 | 221–225 ms | 200–202 ms |
| 161 | 383–397 ms | not measured |
| 512 or 513 | 2.3–2.5 s | 2.2–4.2 s |
| 576 or 577 | 1.9–2.1 s | 2.0–2.5 s |

The mount checks every record against the revision it was made from, so the
time grows faster than the history. A project holds at most 1,024 records.
Up to 129 records the project with branches took about 8 to 11%
longer in these runs, with one record more. At 512 the ranges overlap. A
branch also adds its own records to the one history. A prefix fork with 64 to 66 records took 81 to 200 ms, since it
verifies the prefix before it replays it.

Between about 512 and 545 records the reopen got faster both ways. The
cause was not looked into.

## Method and limits

Apple M5 Max (Mac17,7), macOS 27.2, the November
[Garden VM setup](README.md#november-2026-mac-setups) with EL0 cells, and a
fresh 256 MiB unencrypted disk image for each way and round. Other work ran
on the Mac, with a one-minute load of 9 to 19 on 18 CPUs. Compare the times
only within a table. Pages kept come from the store's free count between
clean boots. They include a share of the small record that marks each boot.
Flushes and bytes come from a Bedrock with two added counters, in the loop
of `ostore_host_write` and in `ostore_host_sync`. The bytes of an idle boot
are taken off. They are what Garden asks Linux to write, not what the Mac's
SSD writes. The counters are not in the tree.

To repeat all three ways, check out `d3e0594f9`. Later commits have no
project without branches, and no Garden from then on makes a prefix fork.

```sh
gmake build _build/storeverify
python3 -B tools/branch-study/branches.py        # 64 earlier saves, all three
python3 -B tools/branch-study/branches.py 512 02 # 512, branches and no branches
```

Not measured: the Raspberry Pi 5, an encrypted mount, sync between two
instances, a real power cut, and time spent collecting on a full disk.
