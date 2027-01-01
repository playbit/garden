# Machine stacks of native G coroutines, KiB reserved, M4 Pro

Each coroutine's stack is sized for the function it runs. An idle Home
reserves 1,308 KiB for five, from 2,800 KiB with one size for the program.
The filesystem service with a project open reserves 668 KiB, from 1,024 KiB.
One deep coroutine with 100 small ones reserves 5,436 KiB, from 20,604 KiB.
A switch takes 10.7 → 10.9 ns and a small spawn 50.8 → 51.7 ns, medians.
[2026-12-27, a machine stack sized for each coroutine's function](../coroutine-machine-stacks.md)

A `select` adds 48 bytes a case to the frame of its own function. No coroutine
stack of Home or the filesystem service grew for it. A coroutine's record
went from 1,488 to 472 bytes, and the 129 of a cell from 187 to 59 KiB.
M5 Max.

- [2027-01-01, room for a select's cases in its own frame](../select-storage.md)
