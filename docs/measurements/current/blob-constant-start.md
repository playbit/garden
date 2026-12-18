# A start of a program with one blob constant from the store, 3 bytes / 5 MiB

1.19 ms / 2.26 ms, medians of 40 starts in two boots (1.06–4.60 / 2.06–3.38
ms), where `main` took 1.21 / 14.17 ms in the same sitting. The cell is handed
a 4 KiB blob table and the store's own blocks, where it was handed a copy
charged to its slot.

- [Dec 9, blob constants mapped from the store](../blob-constant-start.md)
