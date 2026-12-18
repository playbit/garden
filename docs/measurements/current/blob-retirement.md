# Local blob retirement and disk-pressure recovery

Retiring a 2 MiB + 17 byte blob freed 520 pages. Retiring one 12 MiB + 17 byte
victim and committing a 1 MiB file left 2,802 additional pages free on a 256
MiB store.

- [Dec 10, local blob eviction](../local-blob-eviction.md)
