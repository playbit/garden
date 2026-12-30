# Forgetting compiler results at a restart, on M4 Pro

One edit trace after a restart took 2 compiler jobs with the persistent cache,
8 with reuse confined to the boot and 7 when named selections were also kept.
Waiting grew by a median 4.1 to 5.0 s per boot without them. Reopening an exact
Sketch took about 0.09 s under all three. Results took 3.1 MB for 12 jobs.

- [Dec 29, forgetting compiler results at a restart](../build-reuse.md)
