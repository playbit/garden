# 2027-01-01, filesystems without branches, in the replica explorer

One in five of the explorer's own scenarios now gives the three devices a
filesystem without branches. Copies come to it from a project. The filesystem is
`1987a13c6`. No VM and no cell. "Small" has room for 48 saves, 9 files and 28
changes.

Twenty-one bugs were planted in copies of the source, in what a copy or a save goes
through there. Kept scenarios find eighteen: one with a project finds one,
and the seven new ones, without branches, the others:

| Planted bug | Kept scenarios |
|---|---|
| A file can be copied over itself from another session | found |
| The same within one session | found |
| The place may have been taken and freed again | found |
| A change to a file beside the place refuses the copy | found |
| The folder may be another one now | found |
| The place isn't checked again when the copy arrives | found |
| The signature isn't checked | found |
| A packet for an earlier place is taken | found |
| The copy's record isn't made durable | found |
| No record is made durable | found |
| The same request makes a second copy | found |
| The store refuses contents, and the copy goes on | found |
| Files from another device show before their contents are here | found |
| A save is taken as if its writer had seen all that is here | found |
| A record whose writer had not seen all that is here is refused | found |
| More files come from another device than there is room for | found, small |
| A deleted file that comes back is asked for room again | found, small |
| The handle of a place isn't freed | found, small, in a project |
| The file at the place isn't compared | not found |
| A save isn't compared with earlier requests | not found |
| A copy that arrives isn't compared with earlier requests | not found |

Why three aren't found:

- The file at the place: the check of names after it covers it.
- A save: every operation has asked the same before it comes that far.
- A copy that arrives: this takes two places for one copy, and each asks for one.

Of the three that [copies between projects](replica-copies.md) left, one is
found now: File IDs compared without their filesystem.

40,000 full-size seeds from 1,000,001 and 50,000 small ones from 2,000,001 pass,
with only filesystems without branches.
Where the store refused a write, contents that are left over don't count, because
of [a known fault](https://github.com/playbit/garden/issues/1108).

Five new scenarios add 1,790 to the kept ones at full size, 26,942 in all, and two
add 1,379 at the small size, 8,483 in all. Those at full size took 15 s by
themselves, on a shared M4 Pro mini.
