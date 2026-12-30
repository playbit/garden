# 2026-12-29, records that no device wrote, in the replica explorer

All devices of the [replica explorer](../sim.md#replicas) run the shipped
filesystem, so none had ever been sent a record that breaks a rule. One of them
now also makes records up. It takes one that it has, puts it in the name of a
writer that no device is, changes one or two things in it and sends it. It goes
on until the receiver takes one, 24 times at most.

The filesystem is that of `402b540be`. No VM and no cell. "Before" is the same
explorer without made-up records. The Macs were shared and busy.

## Rules reached

The filesystem has 75 places that refuse a received record for what it says. A
copy that prints the place ran the build's 1,000 seeds.

| | Before | Now |
|---|---:|---:|
| Places that refused a record | 3 of 75 | 34 of 75 |

Of the other 41, some repeat what an earlier place has refused already, such as
another record under a stamp that is known or one of another filesystem. Some are
about aliases and copied folders, which no scenario has.

## Planted bugs

Each of 38 was put into a copy of the source, mostly a check of a received
record that is left out. A copy without one passed.

| Outcome | Bugs |
|---|---:|
| Found by the build's 1,000 seeds | 14 |
| Found by 5,000 seeds | 2 |
| A record is answered otherwise, and nothing that a person sees is wrong | 7 |
| No answer changed in 1,000 seeds | 15 |

Found are, among others, a device that takes a record in its own name, a File ID
that is taken for two files, one outside the interval that the link allows, a
closed Main, a branch that loses saves, damaged contents and a refused record
that stays. The two that need more seeds let an entry follow another past than
its branch has.

Of the seven, five take what other devices take too. For example, a record names a
folder that is not there, or removes a file that nobody asked it to. The other
two leave a record for later that should be refused.

When the fifteen were turned into a crash instead, the seeds hit three. Such a
record is refused again further on. They did not reach the other twelve.

## Seeds

10,000 new seeds passed with 275,040 operations and 3,658 power cuts. Of about
168,000 made-up records 9,542 were taken, 98,807 refused and 59,119 left for
later, as they name something that is not there.

The first seeds found that two devices which save with one request ID refuse
each other's saves for good
([issue 961](https://github.com/playbit/garden/issues/961), fixed since). A
program could do that without any lie.

## Cost

`explore 1 1000` on an M5 Max, three runs each, turn and turn about, while others
used the machine.

| | User CPU | System CPU | Time |
|---|---:|---:|---:|
| Without made-up records | 25.7 to 26.1 s | 31.6 to 34.6 s | 9.1 to 10.8 s |
| With them | 27.6 to 27.8 s | 32.3 to 33.4 s | 9.3 to 10.7 s |

On a shared M4 Pro mini the 12,242 kept scenarios took 57 s and 338 s of CPU. The
new kept one is 1,170 of them and takes 36 to 43 s of CPU.
