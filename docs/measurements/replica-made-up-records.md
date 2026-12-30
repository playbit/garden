# 2026-12-29, records that no device wrote, in the replica explorer

All devices of the [replica explorer](../sim.md#replicas) run the shipped
filesystem, so none had ever been sent a record that breaks a rule. One of them
now also makes records up. It takes one that it has, puts it in the name of a
writer that no device is, changes one or two things in it and sends it. It goes
on until the receiver takes one, 24 times at most. The last is sent as it is, with
nothing but the name changed.

The filesystem is that of `402b540be`. No VM and no cell. "Before" is the same
explorer without made-up records. The Macs were shared and busy.

## Rules reached

The filesystem has 75 places that refuse a received record for what it says. A
copy that prints the place ran the build's 1,000 seeds.

| | Before | Now |
|---|---:|---:|
| Places that refused a record | 3 of 75 | 36 of 75 |

Of the other 39, some repeat what an earlier place has refused already, such as
another record under a stamp that is known or one of another filesystem. Some are
about aliases and copied folders, which no scenario has.

## Planted bugs

Each of 38 was put into a copy of the source, mostly a check of a received
record that is left out. A copy without one passed.

| Outcome | Bugs |
|---|---:|
| Found by the build's 1,000 seeds | 13 |
| Found by 5,000 seeds | 3 |
| A record is answered otherwise, and nothing that a person sees is wrong | 7 |
| No answer changed in 1,000 seeds | 15 |

Found are, among others, a device that takes a record in its own name, a File ID
that is taken for two files, one outside the interval that the link allows, a
closed Main, a branch that loses saves, damaged contents and a refused record
that stays. Of the three that need more seeds, two let an entry follow another
past than its branch has, and one lets a save name an event of the list of
branches as its past.

Of the seven, five take what other devices take too. For example, a record names a
folder that is not there, or removes a file that nobody asked it to. The other
two leave a record for later that should be refused.

When the fifteen were turned into a crash instead, the seeds hit three. Such a
record is refused again further on. They did not reach the other twelve.

## Seeds

50,000 new seeds passed with 1,374,052 operations and 18,112 power cuts. Of about
948,000 made-up records 46,931 were taken, 606,605 refused and 290,871 left for
later, as they name something that is not there. About one in six of those taken
was the last try, which changes nothing but the name.

The 50,000 before them had one failure. It was the explorer's: it didn't know that
a save over a given-up file on a closed branch answers `Unavailable`.

The first seeds found that two devices which save with one request ID refuse
each other's saves for good
([issue 961](https://github.com/playbit/garden/issues/961), fixed since). A
program could do that without any lie.

## Cost

`explore 1 1000` on an M5 Max, three runs each, turn and turn about, while others
used the machine.

| | User CPU | System CPU | Time |
|---|---:|---:|---:|
| Without made-up records | 26.8 to 27.4 s | 34.0 to 37.7 s | 12.9 to 16.5 s |
| With them | 28.1 to 28.7 s | 36.4 to 37.8 s | 13.0 to 16.7 s |

On a shared M4 Pro mini the build's 1,000 seeds took 5.8 and 7.2 s, and the
12,242 kept scenarios 73 s and 360 s of CPU. The new kept one is 1,170 of them
and takes 35 to 43 s of CPU. A second one, for a save after a close, came later and
adds 432 in 2 s.
