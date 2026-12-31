# 2026-12-31, late work beside files that were given back, in the replica explorer

A device that gave back files of a closed branch offers the late saves that it
can open before those that it can't. The replica explorer checks this after every
operation. The filesystem is that of `26cc9e70a` with this change. No VM and no
cell. "Small" has room for 48 saves, 9 files and 28 changes.

Three bugs were planted in copies of the source: everything offered together, as
before, saves that can't be opened never offered, and such saves added to a part
that can be opened. The new kept scenario `late_beside.txt` finds all three.

Random scenarios at full size, 8,000 seeds from 1,200,000 in 32 groups:

| | Groups that failed |
|---|---:|
| As before, with the older random stories | 0 |
| As before, with the new one | 6 |
| With the change | 0 |

16,000 small seeds from 1,300,000 pass as well.

The new scenario adds 2,256 to the kept ones at full size, 15,350 in all. By itself
it takes 6.7 s on a shared M4 Pro mini at a load of 26, and 21 s of user and 27 s of
system CPU time. With both sizes checked at once at a load of 24 to 32, all kept
scenarios took 106 s.
