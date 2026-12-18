# A `WAIT`'s deadline, how late the cell wakes, a sleep of 1 ms

300 to 1,032 µs late, means of 100 sleeps in each of six boots, the worst
sleep of a boot 0.4 to 26 ms late, on a Mac under load: the host's wake of an
idle vCPU. `tests/hello` and the hand-off's round trip are as `main`'s in the
same sitting.

- [Dec 9, a WAIT with a deadline](../wait-deadline.md)
