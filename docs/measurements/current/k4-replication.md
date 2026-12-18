# K4, 1,000 rows each way, two VMs

Direct 46.02 ms in G and 46.06 ms in C, live 59.52 and 56.62 ms. Medians of
five pairs.

On two 256 MiB disks, one cancellation per live app restarted both
pulls on the same link. One pair from OPEN measured 65,669 µs for
2,010 direct entries and 29,461 µs for 1,000 through an owner.
Unrelated worker exits produced zero rounds.

- [Dec 18, raw storage relief](../kvr-admission.md)
- [Dec 12, replicator in G](../kvr-g.md)
