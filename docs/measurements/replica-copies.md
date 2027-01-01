# 2026-12-31, copies from another project, in the replica explorer

The replica explorer brings files from another project in the two halves of
`std.fs.copybetween`, with other operations in between. The filesystem is
`5ecb4b080`. No VM and no cell. "Small" has room for 48 saves, 9 files and 28
changes.

Thirteen bugs were planted in copies of the source. Kept scenarios find ten.
The random ones are 1,000 seeds from 40,001 at full size:

| Planted bug | Kept scenarios | Seeds that failed |
|---|---|---:|
| A refused copy leaves its contents in the store | found | 4 |
| A refused copy takes contents back that were there before | found | 1 |
| The place may have been taken and freed again | found | 6 |
| The folder may be another one now | found | 1 |
| The place isn't checked again when the copy arrives | found | 0 |
| The signature isn't checked | found | 20 |
| A packet for an earlier place is taken | found | 0 |
| The record isn't made durable | found | 35 |
| The same request makes a second copy | found | 35 |
| The handle of a place isn't freed | found, small | 0 |
| The file at the place isn't compared | not found | 0 |
| The room isn't checked before publishing | not found | 0 |
| File IDs are compared without their filesystem | not found | 0 |

Seven processes share the seeds and each stops at its fifth failure, so 35 is the
most, and other numbers from 5 on can be low. The first of the three that aren't found is
covered by the check of names after it. The other two matter only where the
filesystem that gets the copy has no branches, and all here are projects.

10,000 full-size seeds from 2,000,000 and 10,000 small ones from 2,100,000 pass.

Six new scenarios add 783 to the kept ones at full size, 23,051 in all, and 319
at the small size, 7,104 in all. By themselves they took 4.9 s and 3.8 s on a
shared M4 Pro mini. With both sizes checked at once, all kept ones took 142 s and
101 s there, at a load of 27 to 44.
