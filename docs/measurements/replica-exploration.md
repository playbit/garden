# 2026-12-27, replicas explored by the build, scenarios a second and coverage

[The replica explorer](../sim.md#replicas) runs the filesystem compiled for the
Mac. This is what its part of the build costs, how much of the filesystem it
reaches, and which planted bugs it finds.

The filesystem is that of `96eb4a597`. No VM and no cell. The Macs were shared.

| | Mac mini, M4 Pro | M5 Max |
|---|---:|---:|
| Fourteen kept scenarios, each order and a stop at each write: 6,512 scenarios | 23.1 s, 146 s CPU | |
| `explore 1 1000`: 1,000 scenarios, 27,310 operations | 4.6 s, 31 s CPU | |
| `gmake _build/replicas.ok`: both, and building the explorer | | 33 s, 263 s CPU |
| `explore 500000000 300000`, at the lowest priority | 29 min 9 s | |

Two more kept scenarios show the known fault of
[late_without.txt](../../tests/sim/replicas/late_without.txt) and run once.

The mini has 14 CPUs, macOS 27.0.1 and seven processes. The M5 Max (Mac17,7)
has 18, macOS 27.2 and eight. The filesystem was compiled with `-O1` on the mini
and `-O0`, as the build does, on the M5 Max. The `answers` of the 1,000 seeds were
the same on both. More than half of the CPU time is the kernel's, for the
processes.

The wide run is 8,249,092 operations with 124,615 power cuts. Nothing failed. It
met the known fault four times.

## Coverage

Lines of the emitted C, from the same `check` and 1,000 seeds with clang's
coverage. It counts functions whose name is defined once in `src/`, since the C
has no namespaces.

| File | Lines | Reached |
|---|---:|---:|
| `views.g` | 183 | 92 % |
| `retention.g` | 271 | 90 % |
| `revision.g` | 573 | 87 % |
| `projection.g` | 696 | 82 % |
| `publication.g` | 650 | 80 % |
| `peer.g` | 356 | 78 % |
| `collection.g` | 1,120 | 73 % |
| `resolver.g` | 1,406 | 67 % |
| `group_wire.g` | 441 | 64 % |
| `tree.g` | 1,153 | 56 % |

`archive.g`, `membership/`, `private_blob.g`, `shared.g` and `transfer.g` are not
reached. Accounts and copies between filesystems are outside it.

## Planted bugs

Each was put into a copy of the source. The run was the build's. A copy without
one passed.

| Bug | Found by 1,000 seeds | By a kept scenario |
|---|---|---|
| A publication may drop a save that the branch shows | yes | yes |
| Every publication conflicts | yes | yes |
| A save is acknowledged before it is durable | yes | yes |
| Every save fails once the device has restarted | yes | yes |
| A record leaves before it is durable | yes | yes |
| The barrier forgets that a commit is waiting | yes | yes |
| A refused save stays in memory | yes | yes |
| A full disk answers that a name is taken | yes | yes |
| A removal is acknowledged and leaves the file | yes | yes |
| Changing a file's kind gives it another file's contents | yes | yes |
| A save clears the file's kind | yes | yes |
| A copy has no kind | no | yes |
| Renaming a branch renames another one too | yes | no |
| Closing a branch closes another one instead | yes | no |
| One save in three does not move open views | yes | no |
| Collection forgets open views | yes | yes |
| Collection forgets late work | yes | yes |
| Every other late save is not offered | yes | yes |
| Late saves are not kept from a sweep | yes | yes |
| A closed branch opens again for a save that had not seen the close | yes | yes |
| Half of the missing contents are not asked for | yes | yes |
| A device refuses contents that it has | yes | no |
| A branch is shown before the files it needs are asked for | yes | yes |
| Files that came as given up count as being here | yes | yes |
| Contents are given up although an open branch has them | no | yes |
| Contents of a branch's own record are given up while it is open | no | no |
| No branch can start once a sweep gave something up | yes | yes |
| A listing ends at the first file without contents | no | yes |
| A record without its files is taken into Main | no | no |
| A file of over 100 bytes is read with one wrong byte | yes | yes |
| An open view answers `Offline` after a sweep | yes | no |
| A receipt answers on every branch | yes | yes |
| A receipt answers on Main only | yes | yes |
| The last record to arrive wins, not the latest | yes | yes |
| A tie in time goes by sequence before device | yes | yes |

Two are not found by the build. The one about Main needs a peer that says
wrongly that nobody needs a file. These devices all run the same filesystem, so
none does. The one about a branch's own record takes 14 steps on three devices.
The explorer finds it with those, but they have 60,060 orders, so they are not
kept.

Most of the checks behind this table came from bugs that passed at first. The
first version found 14 planted bugs, and two of those only after its checks on
collection were made stricter. Later reviews planted bugs that it let
through: a refusal that wrote nothing was always accepted, of a removal, move,
copy, kind or close only the record was checked, and much was excused once a
device had given contents up. A last one found that only the first 16 bytes of a
file were read, and that an open view could stop answering.
