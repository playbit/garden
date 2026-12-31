# 2026-12-30, a project as large as Garden, save, edit and reopen

**A project of 3,930 files and folders is in place in about five seconds.** Ten packs,
one save each, bring 34 MB. After that a save of one file takes 18–25 ms,
where the lookups before this change took 271–285 ms. After a restart the
project is mounted in 0.21–0.25 s, against 0.91 s.

Garden's own tree at `4b275fbc0` has 3,690 tracked files in 280 folders,
34.7 MB in all, and its longest path is 94 bytes. The project here has its
shape, with 9,500 random bytes in each file, so no two bodies are the same.

| | This change, three runs | The lookups before, one run |
| --- | --- | --- |
| Ten packs of 393 entries | 4.8–5.3 s | 5.6 s |
| One pack, first and last | 0.32–0.34 s, 0.51–0.53 s | 0.28 s, 0.79 s |
| Save one file in the large project | 18–21 ms | 271 ms |
| Mount after power off | 208–255 ms | 915 ms |
| Open 280 files and compare their bytes | 88–104 ms | 90 ms |
| The same after the restart | 165–257 ms | 198 ms |
| Save one file after the restart | 21–25 ms | 285 ms |
| What the disk image takes | 189–219 MB | 312 MB |

The older service has the new pack and the limit of 4,096 files. Only its
lookups differ. The image of a disk grows with what was ever written, and
the store had not collected.

A pack writes its bodies without a flush each. The record that shows them
is synchronous and makes them all durable.
A flush for each body made one pack of 393 entries take 7 to 8 s, on a busier Mac.

## Small projects

A project with 500 saves of a few files, mounted 12 times each way, in turns:

| | Smallest | Median | Largest |
| --- | --- | --- | --- |
| This change | 246 ms | 360 ms | 564 ms |
| Before | 223 ms | 375 ms | 1,032 ms |

The ranges overlap, so this shows no difference. The service's static
memory, which Bedrock promises to each project whether it is used or not,
went from 24.4 to 20.9 MB while the limit went from 4,096 to 16,384 files.
The names and the copies' rows now take memory as a project needs it.

## Method and limits

Apple M5 Max (Mac17,7), macOS 27.2, the November
[Garden VM setup](README.md#november-2026-mac-setups) with EL0 cells and a
fresh unencrypted disk image for each run, of 1 GiB for the large project and
256 MiB for the small one. Other work ran on the Mac, with a one-minute load
of 35 to 47 on 18 CPUs for the first table and about 58 for the second. Compare the times only within a
table. See [the recipe](../running.md#a-project-as-large-as-garden).

Not measured: the Raspberry Pi 5, an encrypted mount and sync between two
instances.
