# Versioned directory history and peer reads, M4 Pro EL0

For 192 edits averaging 64 bytes, a disposable inline archive retained
971 additional 4 KiB Garden pages versus 2,034 for v7. Offline packing
left 456 above the seed. Retaining all 204 groups still leaves a
1,024-group ceiling.

A queued remote read ACK took 17.25 ms at the median across two minis.
Two VMs on one mini with the proposed revision wait took 2.73 ms.
A read-acknowledged queued edit was lost on VM exit.
[2026-12-25, storage, authority, recovery and connected reads](../versioned-projects.md)

With synchronous publication on both minis, a connected edit took
38.768 ms at the median to acknowledge peer publication and 41.547 ms
to confirm a separate client's byte read, measured from the writer
trigger. Read confirmation p95 was 137.915 ms over 128 edits. Two
paired VM kills after the first read preserved the receipt and
body on all four disks.
[2026-12-25, synchronous project edits and verified reads](../project-peer-reads.md)
