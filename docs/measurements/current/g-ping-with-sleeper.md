# G two-cell request/reply beside a coroutine asleep until a deadline

5.9 µs median of six boots (4.8–8.4), every round trip a hand-off, where it
took 23.6 µs (17.3–50.0) in the same sitting; 2.9 µs without the sleeper. The
one more doorbell a round trip is the clock's. `tests/hello` and the
hand-off's round trip as before.

- [Dec 9, a WAIT with a deadline lends](../wait-deadline-lend.md)

M5 Max at a load of 4 to 8: 3,370 ns built by the native compiler, 3,336 ns
before its scheduler gave turns in a busy cell and 3,086 ns through C. 24
rounds in turn, with overlapping quartiles for the two native builds. Not
comparable with the figures above.

- [Dec 29, turns in a busy cell](../native-turns.md)
