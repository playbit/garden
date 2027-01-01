# Forgetting compiler results at a restart, on M4 Pro

After a restart one edit trace took 2 compiler jobs with the persistent cache,
8 with reuse confined to the boot and 7 when named selections were also kept.
Against the persistent cache, that added a median 4.4 s and 3.1 s of waiting per
boot. Reopening an exact Sketch took 0.1 s under all three. A kept program whose
draft was discarded lost its child with reuse confined to the boot.

- [Dec 30, saving all that a named program can start](../saved-programs.md), which keeps that child
- [Dec 29, forgetting compiler results at a restart](../build-reuse.md)
