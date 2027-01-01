# 2026-12-30, late work in parts, in the replica explorer

Late saves of several people are offered in parts that fit in a branch
([issue 1027](https://github.com/playbit/garden/issues/1027)). The explorer now
goes on from all late work at the end of each scenario and fails if a save is
missing. The filesystem is `b0f380fb6`. No VM and no cell. "Small" has room for 48
saves, 9 files and 28 changes.

## Planted bugs

Each of eight was put into a copy of the source: everything joined, nothing
joined, a limit one too high and one too low, older saves offered first, an order
that differs between devices, a publication late until all of it is taken, and late
saves that collection lets go. Kept scenarios find all eight. Of the first six,
1,000 small seeds found one, since the others need late work of just the right
size.

## Seeds

All new seeds passed:

| | Full size | Small |
|---|---:|---:|
| Seeds | 20,000 | 25,000 |
| Operations | 551,479 | 688,694 |
| Power cuts | 7,180 | 8,940 |

## Cost

One run on a shared M4 Pro mini:

| | Scenarios | User CPU | System CPU | Time |
|---|---:|---:|---:|---:|
| Kept, small | 6,785 | 151 s | 113 s | 38 s |
| 1,000 seeds, small | 1,000 | 44 s | 13 s | 9 s |
| Kept, full size | 13,094 | 158 s | 150 s | 45 s |
| 1,000 seeds, full size | 1,000 | 25 s | 12 s | 5 s |

The small size had 1,584 kept scenarios in 22 to 23 s before. Most of the new ones
are the 4,200 orders of late work that is too large together. Three new scenarios
have more than 10,000 orders and run only in the one given.
