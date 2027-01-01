# 2027-01-01, one test of a project version here and on a hosted worker

A small test took 0.13 s on this computer once its version was built, and 7.2 s
on a worker. Sending it also took more CPU here than running it, 0.31 s
against 0.06 s. **A worker is not a faster place for one small test.** It is for
a machine this computer lacks, or for work that is long next to the 7 s. No
larger batch and no compilation on a worker was measured.

The workers were local VMs under Virtualization on the same Mac. Nothing ran
on AWS or under Nitro for this entry. [Graviton's own start](hosted-graviton.md)
was 0.5 s for Hello.

## What ran

M5 Max, 18 CPUs, macOS 27.3.1, load 80 to 110 from other work, Garden Linux
7.3.3, 16 KiB host pages, no nesting. Garden at `5b895bbea` in one VM with the
real Home, AP client and Source. garden-ap's test peer and the hosting service
ran on the Mac, and the account was a fixture.

`python3 tests/hosted-ap.py --project` saves six tests to a branch of a project.
It runs each here and then, from the same version, on a worker of its own with
1 CPU and 256 MB. The worker is released before the next test. Three rounds. CPU is
of the process that runs Home's VM, in steps of 10 ms, and has everything in
that VM. The times are the guest's.

## Results

Medians, with the range, of 15 runs here and 18 there. The first run here is
not among the 15, since it also compiled the library.

| | Here | On a worker |
|---|---:|---:|
| Build from the version's files | in the next line | 81 ms (60 to 102) |
| Press to verdict | 125 ms (104 to 179) | 7,165 ms (7,124 to 8,254) |
| CPU of Home's VM | 0.06 s (0 to 0.12) | 0.31 s (0.24 to 0.48) |
| Bytes of the program sent | 0 | 62,536 to 71,192 |
| Usage recorded | none | 5.6 CPU-seconds (5.2 to 5.8) |

The first test of a round took 4.8 to 6.9 s here, with 3.2 to 3.8 s of CPU. All 18
pairs had the same state, exit code, verdict, output, version and input digest:
two passes, wrong output, no stated output, a fault and more output than a log
keeps.

Usage is the worker's reservation, from ready to the end of service, so it is
mostly waiting. This entry does not split the 7 s. The bytes leave out the
messages around the program.
