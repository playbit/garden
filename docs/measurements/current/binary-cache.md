# A push that stores, and a cold start, of a binary in the cache: 11 KB / 1 MiB / 3 MiB

Push 1.8 / 12.2 / 21.2 ms, where `main` took 0.5 / 14.0 ms and refused the
third; a cold start a second later 1.1 ms for the small one on both builds,
2.7 and 7.4 ms for the others. Medians of seven boots on a loaded Mac. 48 MiB
is pushed in 0.3 s and started cold in 45 ms.

A start under a new name, which saves the program, took a median 10.6 ms where
its pin took 0.8 ms, on M5 Max.

- [Dec 30, saving all that a named program can start](../saved-programs.md)
- [Dec 9, a cached binary in a Space](../binary-cache-spaces.md)
