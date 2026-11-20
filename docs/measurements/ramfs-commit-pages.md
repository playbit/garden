# 2026-11-19, M2, committing pages populated by another process

An EL0 worker filled a 64 MiB Garden space backed by a shared ramfs
mapping, committed it synchronously, changed the first word in each of its
32 blocks and committed again. A fresh KVM Garden boot read every word back
from the disk. Block zero is stored sparsely. For every other block the
store already considers all its pages.

When the process backend used `/proc/self/pagemap` for sparse page
discovery, the commits recorded 15,872 and 31 pages. The cold read failed
in block zero. With `tools/el0/ramfs.c` linked into that backend, the two
commits recorded 16,384 and 32 pages and all 8,388,608 words matched.
Both runs used ramfs-aware cleanup of recycled units. Apple M5 Max,
macOS 27.2, Garden Linux 7.3.3, four CPUs, 10,240 MiB and 4 KiB Linux
pages. KVM nested under Virtualization.framework for the cold read.

`tools/el0/check-ramfs.sh` exercises these storage hooks in a fresh Garden
Linux boot. A child with its own address space writes the first and last
pages of a sparse block. The parent checks both bits before touching the
mapping, verifies the bytes, recycles the unit and checks that the next
reader gets zeros. A middle page stays absent from the bitmap and from
ramfs after recycling. Run the command from the repository root after `gmake`.

The process supervisor links `--wrap=room_present` and compiles `sv/space.c`
with `-include tools/el0/pages.h`. The normal supervisor uses private
anonymous memory and builds its own page discovery and reclamation paths.
