# 2026-11-29, executable resource slots, hello

The usual machine, an Apple M5 Max running macOS 27.2. Linux 7.3.3,
4 KiB kernel pages, 16 KiB Mac pages, four vCPUs, 2 GiB RAM and no nesting.

Three paired boots of main at `295f6549` and the resource loader. Both
images ran the same `tests/hello` binary on a private clone of the store.
The second pair ran the changed supervisor first.

| Round | Main sync, µs | Loader sync, µs | Main batch, ns | Loader batch, ns |
|---|---:|---:|---:|---:|
| 1 | 25.419 | 26.635 | 30 | 29 |
| 2 | 33.406 | 26.435 | 30 | 36 |
| 3 | 28.307 | 33.554 | 29 | 31 |

All six boots reported 1,001,037 exits. The sync difference changed sign
between boots. Hello exercises the ordinary ring path and has no resource
slots. These results do not measure font loading or change a ring budget.
