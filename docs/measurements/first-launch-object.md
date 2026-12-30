# 2026-12-29, filling the object of a first launch three ways, ms and MiB

**After a build, init reads the binary back from the store to launch it. A
right-sized copy taken while storing saves 4 ms for Home, and keeping the
compiler's own output saves under 1 ms more but holds 4 MiB for every program.**
Neither is in Garden. A first start of Home takes seconds, nearly all in the
compiler.

## What was compared

A private version of init made the compiler's 4 MiB output, kept a handle to
read it and gave the compiler the only one that writes. The compiler, Source
and init's checks ran as usual: Source and init each required that no writer was
left, init hashed its own draft in the store and committed it before launching.
Bedrock then checked ownership and the hash again (`bedrock/program.c`).
Each build in turn filled the object that Bedrock launches from by

- **reading back** the committed binary and hashing it, as Garden does,
- a **right-sized copy** of init's checked draft,
- **keeping the output** itself.

One Mac mini (M4 Pro, 14 cores, 48 GB, 16 KiB pages), EL0, Linux 7.3.3 with
4 KiB pages, no nesting, busy with other work at a load average near 150. One boot
built and started 12 small programs and 15 of Home's size, each different.

## Time

From init having the result to the object being ready, medians and range.

| | Reading back | Right-sized copy | Keeping the output |
|---|---:|---:|---:|
| 87,684 bytes, 4 each | 1.74 (1.57 to 1.90) | 1.23 (0.88 to 1.46) | 0.90 (0.48 to 2.22) |
| 2,428,092 bytes, 5 each | 9.46 (8.84 to 11.46) | 5.32 (4.83 to 13.79) | 4.61 (3.52 to 7.50) |

Reading back takes 5.2 ms of the 9.5 for the large ones. Few samples on a
busy Mac: the order holds in the medians, the last two columns overlap.

## Memory

| Charged to init for a program, MiB | Reading back or a copy | Keeping the output |
|---|---:|---:|
| 87,684 bytes | 0.1 | 4 |
| Home's size | 4 | 4 |

A Memory of 2 MiB or more is charged in whole blocks of 2 MiB, so Home loses
nothing by it. A small program holds over 30 times its size, for as long as it runs
or init's pool of 16 keeps it. The outputs kept in the run were still held
after their programs had been replaced. Init is also charged for the output
during every build, which the compiler's own share pays today.

## What a running program holds

Whichever way the object is filled, the program keeps verified bytes of its
own and does not need the record of which source they were built from. The
[preparation test](../../tests/prepare.py) collects six stored builds before
their programs are first launched. All of them start, and the next boot has
to build them again. [Charge while such a build is in use](build-result-memory.md#a-result-used-once-and-discarded)

## Conclusion

The handoff needs no new ownership operation: init owns the output, so Bedrock
admits it. The right-sized copy gets most of the gain with none of the
memory, and needs no change to the compiler. It would give up one thing: today
the first launch proves that the stored binary can be read back. For 4 ms of
a start that takes seconds, reading back stays. After a restart, one program
of each size started from the store without a build.
