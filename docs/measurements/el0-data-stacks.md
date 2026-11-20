# 2026-11-20, EL0 cells, data stack page-in and trim

On the production EL0 backend a warm 4 KiB stack page-in took 32.9 µs
at the median. The same test using KVM took 0.154 µs. The former sends
a request to the supervisor for each alias. The latter installed a page
table entry inside the running cell. Both return to the instruction
that touched the page.

Three pairs of boots on an Apple M5 Max, macOS 27.2. The host VM used
Garden Linux 7.3.3 with 4 KiB pages, 2,048 MiB and four CPUs under
Virtualization.framework. The KVM baseline used PR 248's EL1 cells and
nested virtualization. The EL0 build ran the cells as Linux tasks with
nesting off. Each boot ran `./run.sh incognito=1 _build/tests/stack.bin`.
The first backend in the three pairs was KVM, EL0 and KVM respectively.
The table shows the median across boots, with the range in parentheses.
The shared Mac was under load. No temperature or CPU idle samples were
taken during these three pairs.

| Operation | KVM | EL0 |
|---|---:|---:|
| First access to a fresh 4 KiB page, mean over 4,096 pages | 2.610 µs (2.609–2.616) | 29.66 µs (29.06–38.45) |
| First access after trim on warm RAM, mean over 4,096 pages | 0.154 µs (0.143–0.177) | 32.93 µs (28.22–40.89) |
| Grow by 1 MiB on warm RAM, 256 page-ins | 25.0 µs (23.8–58.2) | 7.29 ms (7.23–10.46) |
| Touch one byte on each of the same 256 mapped pages | 2.17 µs (2.04–2.38) | 3.13 µs (2.79–3.29) |
| Trim 4,096 pages and release eight directory pages | 519 µs (511–528) | 208 µs (207–219) |

The two passes over the same pages distinguish growth from access after
growth. The supervisor grants exactly the touched page and charges new
RAM in order. Granting adjacent pages speculatively would also take
backing for untouched stack addresses and could move a quota refusal
earlier. Trim already revokes the entire range in one request and then
returns its backing pages to the cell's pool. The test checks the pool
counts and preserved contents after trim and regrowth on every boot.

After review, each live alias carries a conservative 16 KiB charge against
the slot for a mapping record and up to three page-table pages. Backing RAM
has its own charge. Dense stack pages typically share those tables. On a
2,048 MiB guest with a 224 MiB slot share, the normal runaway-stack test
was refused at byte 47,583,232. In one integrated run the revised fault
event took 35.3 µs per warm page, and warm growth by 1 MiB took 9.01 ms.
