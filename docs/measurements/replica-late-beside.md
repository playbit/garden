# 2026-12-31, late work beside files that were given back, in the replica explorer

A device that gave back files of a closed branch offers the late work that it can
open before what it can't. The replica explorer checks this after every operation.
The filesystem is `256f97fb5`. No VM and no cell. "Small" has room for 48 saves, 9
files and 28 changes.

Fourteen bugs were planted in copies of the source, eight of them those of
[late work in parts](replica-late-parts.md). Kept scenarios find all fourteen.
Random scenarios at full size, 8,000 seeds from 1,200,000 in 32 groups:

| Planted bug | Groups that failed |
|---|---:|
| Everything offered together, as before the change | 6 |
| What can't be opened offered first | 6 |
| A save that can't be opened hides what it follows | 2 |

Without the random story made for this, none of the 32 groups found the first one.

With the change, 10,000 full-size seeds from 1,600,000 and 10,000 small ones from
1,700,000 pass.

Six new scenarios add 8,766 to the kept ones at full size, 21,860 in all. By
themselves they took 30 s, 99 s of user and 112 s of system CPU time, on a shared M4
Pro mini at a load of 48. With both sizes checked at once at a load of about 24, all
kept scenarios took 122 s.
