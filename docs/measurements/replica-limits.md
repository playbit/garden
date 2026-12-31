# 2026-12-30, projects at their limits, in the replica explorer

A project holds 1,024 saves and 11,268 file changes, and its open branches 4,096
files together. No scenario of the [replica explorer](../sim.md#replicas) came
near. `replicas-small` runs the same filesystem with room for 48, 28 and 9.

The filesystem is that of `e604efc1a`. No VM and no cell. "Full size" is
the explorer with the shipped limits. The Macs were shared.

## Limits reached

In 12 places that the explorer can drive, the filesystem compares with one of these
limits before it answers `Full`. A copy that prints the place ran the build's 1,000
seeds.

| | Full size | Small |
|---|---:|---:|
| Places that answered `Full` | 0 of 12 | 7 of 12 |

An eighth, a save of an open file with a full journal, is reached by a kept scenario.
The other four are not: a second look at a full journal, which an earlier place has
refused, a journal full of the marks of other writers, more branches than saves, and
a copied folder with as many files as a whole branch.

## Planted bugs

Each of 21 was put into a copy of the source: a limit that is not checked or is
one off, `Full` for what fits, room that is not given back, or a record that is
written and then refused. 1,000 seeds each.

| | Full size | Small |
|---|---:|---:|
| Found | 7 of 21 | 19 of 21 |

The two that are not found are the limit on files that merges moved in open views,
which nothing reached, and the second look at a full journal.

Two of the 21 came from the review. The first version of the checks missed one and
found the other with one seed. It guessed how many files a revision has, and closed
sessions to look again without asking if that had been needed.

## How many saves a small journal needs

After a shortage everyone deletes files, and then the devices must agree. Each
delete is a save, so a short journal fills up first and nothing is compared.

| Saves and changes | Of 1,000 seeds, short of room for files | Of those, agreed later | Short of room for changes |
|---|---:|---:|---:|
| 32 and 28 | 246 | 48 | 16 |
| 48 and 28 | 246 | 190 | 16 |
| 64 and 40 | 261 | 242 | 0 |
| 96 and 60 | 261 | 260 | 0 |

48 and 28 still reaches the limit on changes.

## A fault

Late saves of several people are offered as one revision, also when they do not
fit into one together
([issue 1027](https://github.com/playbit/garden/issues/1027)). It was found by
hand. Of 2,200 seeds at another small size none met it.

## Seeds

New seeds with the checks as they are now, all of which passed:

| | Full size | Small |
|---|---:|---:|
| Seeds | 20,000 | 26,500 |
| Operations | 550,175 | 728,565 |
| Power cuts | 7,194 | 9,355 |
| Ended with a device short of room for files | | 5,957 |
| Of those, agreed after files were deleted | | 4,257 |

Before the review's last two rounds changed how the checks count files, 50,000
seeds at full size and 100,000 at the small size had passed too.

An earlier wide run found three errors, all of the explorer's. It gave
two made-up records one name, called a late save lost that had no room beside an
open session, and expected people to delete files with names that it cannot type.

## Cost

The build's part of `replicas-small` on an M4 Pro mini, three runs:

| | User CPU | System CPU | Time |
|---|---:|---:|---:|
| 1,584 kept scenarios | 84 to 86 s | 68 s | 22 to 23 s |
| 1,000 seeds | 45 to 46 s | 17 s | 10 s |

The one that fills a journal is 907 of them and most of the time.
