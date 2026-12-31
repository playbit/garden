# Branches of one history on Garden's store, M5 Max, EL0

A fork keeps 5.4 pages of 4 KiB and copies no file, in 25–31 ms with 64
earlier saves. The first 64-byte save on it keeps as much as on a project
without branches. It takes 12–19 ms against 10–11 ms, and writes 207–228
KiB against 173–198 KiB. Every project has had Main since these runs, so each
save of a project costs what a branch's does. A reopen takes 43–47 ms at 65 records against
39–42 ms, and 2.3–2.5 s at 513 against 2.2–4.2 s.
[2026-12-26, branches of one history](../fs-branches.md)
These reopens are of a program on its default store, before its lookups
[used their own mapping](../default-store-lookup.md). They were not timed again.
The filesystem service [opens 500 saves faster](record-lookup.md).

On an M4 Pro, on the service's archive with 40 forked branches and 400
saves, an exact view opens in 0.4 ms and a fork takes 13–15 ms.
[2026-12-26, small bodies kept in memory](../fs-small-bodies.md)
