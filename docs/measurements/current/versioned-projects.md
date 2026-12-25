# Versioned directory history and peer reads, M4 Pro EL0

For 192 edits averaging 64 bytes, a disposable inline archive retained
971 additional 4 KiB Garden pages versus 2,034 for v7. Offline packing
left 456 above the seed. Retaining all 204 groups still leaves a
1,024-group ceiling.

A queued remote read ACK took 17.25 ms at the median across two minis.
Two VMs on one mini with the proposed revision wait took 2.73 ms.
A read-acknowledged queued edit was lost on VM exit.
[2026-12-25, storage, authority, recovery and connected reads](../versioned-projects.md)
