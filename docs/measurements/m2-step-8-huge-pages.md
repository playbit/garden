# 2026-11-06, M2 step 8, an experiment: huge pages for the stage-2 map

Step 7 found the fills bound by stage-2 faults, one per 4 KiB page at
about 27 µs each under the nested host, the cost of one nested exit,
which the doorbell round trip also shows. The experiment: transparent
huge pages in the Garden kernel (`CONFIG_TRANSPARENT_HUGEPAGE`,
`CONFIG_TRANSPARENT_HUGEPAGE_ALWAYS`), `sv`'s host allocations aligned to
2 MiB (`vm_alloc_host`), and `apps/bench` on the same machine and store.

| Measurement | before | kernel option alone | with `thp_anon=2M:always` |
|---|---|---|---|
| filling 64 MiB through a Memory object | 438 to 459 ms | 438 to 454 ms | 38 ms |
| filling 64 MiB through a space, the dirty log on | 419 to 438 ms | 425 ms | 414 ms |
| filling 512 MiB through a space | 3.3 to 3.6 s | 3.5 s | 3.3 s |
| `SPACE_MAP` of 32 blocks without revisions (`sv` zeroes 64 MiB) | 42 ms | 30 to 42 ms | 20 to 22 ms |
| `COMMIT`, the flush, `SPACE_MAP` with revisions | unchanged | unchanged | unchanged |
| the boot with the store, no cell | 0.193 to 0.195 s | 0.185 to 0.192 s | |
| `apps/hello` | 28.7 to 30.7 µs | 30.3 µs | 29.8 µs |

Two things had to be true for the option to do anything. KVM maps a
2 MiB stage-2 block only where the host address and the IPA agree modulo
2 MiB, and the Memory pool was aligned to 64 KiB; every host allocation
is aligned to a block now. And a kernel without sysfs never hands out
anonymous huge pages, whatever the global default: the per-size policy
the 2 MiB size inherits is set in the sysfs initialisation, so the
policy comes from the command line, `thp_anon=2M:always`, which `run.sh`
passes. With both, an unlogged mapping is filled at memory speed: 64 MiB
in 38 ms, 32 nested faults instead of 16,384.

A logged mapping gains nothing: KVM maps a memslot with the dirty log
on in 4 KiB pages, since the log has one bit per page. That is every
space window a cell can write, and every cell's RAM. The way to the same
win for spaces is to track dirt per block instead of per page: map a
writable window read-only, take the cell's first write to a block as one
exit that marks the block dirty and remaps the window writable without
the log, and put it back to read-only after the commit. One exit per
block per commit instead of 512, at the cost of the per-page log that a
later page-granular revision format would want. That is a design change
to docs/m2.md 3 and docs/project.md 5 and is not made here.
