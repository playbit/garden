# 2026-12-26, replicas explored by the build, scenarios a second and coverage

[The replica explorer](../sim.md#replicas) runs the filesystem compiled for the
Mac. This is what its part of the build costs, how much of the filesystem it
reaches, and which planted bugs it finds.

The filesystem is that of `b72dcd545`. No VM and no cell. Both Macs were shared.

| | Mac mini, M4 Pro, load 12 to 22 | M5 Max, load 79 to 112 |
|---|---:|---:|
| Seven kept scenarios, each order and a stop at each write: 3,076 scenarios | 10.5 s, 62 s of CPU | |
| `explore 1 1000`: 1,000 scenarios, 27,310 operations | 3.5 s, 25 s of CPU | 10.2 s, 61 s of CPU |
| `gmake _build/replicas.ok`: both, and building the explorer | | 34 s, 196 s of CPU |
| `explore 6000000 300000`, at the lowest priority, load 25 to 40 | 27 min 21 s | |

The mini has 14 CPUs, macOS 27.0.1 and seven processes. The M5 Max (Mac17,7)
has 18, macOS 27.2 and eight. The filesystem was compiled with `-O1` on the mini
and `-O0`, as the build does, on the M5 Max. The `answers` of the 1,000 seeds were
the same on both. A change to the emitted C adds one compile of about 2 s. More
than half of the CPU time is the kernel's, for the processes.

The 300,000 scenarios took the power 121,898 times, delivered 12.2 million
records and compared 16.1 million looks at everything a device shows. All passed
but for 2,188 that ended at the [known fault](../../tests/sim/replicas/given_up_first.txt).
That run was before open views were compared with all that they had shown.

## Coverage

Lines of the emitted C, from the same `check` and 1,000 seeds with clang's
coverage. It counts functions whose name is defined once in `src/`, since the C
has no namespaces.

| File | Lines | Reached |
|---|---:|---:|
| `views.g` | 219 | 92 % |
| `retention.g` | 435 | 88 % |
| `revision.g` | 573 | 86 % |
| `projection.g` | 696 | 82 % |
| `publication.g` | 650 | 80 % |
| `collection.g` | 1,160 | 75 % |
| `peer.g` | 289 | 75 % |
| `resolver.g` | 1,426 | 67 % |
| `group_wire.g` | 441 | 64 % |
| `tree.g` | 1,060 | 61 % |

`archive.g`, `membership/`, `private_blob.g`, `shared.g` and `transfer.g` are not
reached. Accounts and copies between filesystems are outside it.

## Planted bugs

Each was put into a copy of the source. The run was the build's. A copy without
one passed.

| Bug | Found by 1,000 seeds | By a kept scenario |
|---|---|---|
| A publication may drop a save that the branch shows | yes | no |
| A save is acknowledged before it is durable | yes | yes |
| A record leaves before it is durable | yes | yes |
| The barrier forgets that a commit is waiting | yes | yes |
| A refused save stays in memory | yes | yes |
| One save in three does not move open views | yes | no |
| Collection forgets open views | yes | yes |
| Collection forgets late work | yes | yes |
| Every other late save is not offered | yes | yes |
| A closed branch opens again for a save that had not seen the close | yes | yes |
| Half of the missing contents are not asked for | yes | yes |
| A receipt answers for any branch | yes | yes |
| The last record to arrive wins, not the latest | yes | yes |
| A tie in time goes by sequence before device | yes | yes |

The two about collection passed 5,000 seeds at first. The checks then allowed a
device to say `Unavailable` where it had shown the contents before, and seeds
seldom swept while work was late or a view was open.
