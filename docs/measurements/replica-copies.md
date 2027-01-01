# 2026-12-31, copies from another project, in the replica explorer

The replica explorer brings files from another project in the two halves of
`std.fs.copybetween`, with other operations in between. The filesystem is
`5ecb4b080`. No VM and no cell. "Small" has room for 48 saves, 9 files and 28
changes.

Sixteen bugs were planted in copies of the source. Kept scenarios find thirteen.
The random ones are 1,000 seeds from 70,001 at full size:

| Planted bug | Kept scenarios | Seeds that failed |
|---|---|---:|
| A refused copy leaves its contents in the store | found | 6 |
| A refused copy stops at the first drop that fails | found | 0 |
| A refused copy takes contents back that were there before | found | 0 |
| The place may have been taken and freed again | found | 2 |
| A change to a file beside the place refuses the copy | found | 13 |
| Nothing looks at what is at the place, or was | found | 26 |
| The folder may be another one now | found | 1 |
| The place isn't checked again when the copy arrives | found | 0 |
| The signature isn't checked | found | 11 |
| A packet for an earlier place is taken | found | 0 |
| The record isn't made durable | found | 35 |
| The same request makes a second copy | found | 35 |
| The handle of a place isn't freed | found, small | 0 |
| The file at the place isn't compared | not found | 0 |
| The room isn't checked before publishing | not found | 0 |
| File IDs are compared without their filesystem | not found | 0 |

Seven processes share the seeds and each stops at its fifth failure, so 35 is the
most, and other numbers from 5 on can be low.

Why three aren't found:

- The file at the place: the check of names after it covers it.
- The room: a packet is asked the same while it is read. Within a project it
  matters when a device runs out of File IDs, which none does here.
- File IDs: this matters only where the filesystem that gets the copy has no
  branches, and all here are projects.

50,000 full-size seeds from 5,000,000 and 50,000 small ones from 5,100,000 pass.

Thirteen new scenarios add 2,884 to the kept ones at full size, 25,152 in all, and 319
at the small size, 7,104 in all. Those at full size took 17 s by themselves, on a
shared M4 Pro mini at a load of 25. With both sizes checked at once, all kept ones
took 170 s and 109 s there.
