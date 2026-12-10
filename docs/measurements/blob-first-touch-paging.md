# 2026-12-10, first touch of a public range, cold and cached faults

The [usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB pages, four vCPUs,
2,048 MiB and EL0 cells without nesting. A headless reader uses a disposable
1 GiB store. The Mac serves the HTTP/3 origin over VZ NAT with the garden-ap
test peer at `17c89c1`. The fixture has four full 2 MiB chunks and a 97-byte
tail. [Guest recipe](../running.md#first-touch-public-blob-paging)

## First load

Two runs on fresh stores. Each cold sample includes the HTTP/3 request,
verification, durable commit, grant and mapping. Each cached sample boots a
new instance on that store with the provider disconnected and includes a
fresh grant and mapping. The G reader samples its monotonic clock immediately before and after the
ordinary load, then checks and prints the byte. The two values in each column follow run order.

| Byte offset | Cold | Reboot-cached |
|---:|---:|---:|
| 2,097,152, first byte of chunk 1 | 2,150.09 / 2,435.65 ms | 2.789 / 3.865 ms |
| 8,388,704, last byte of the 97-byte tail | 21.086 / 22.240 ms | 0.559 / 0.567 ms |

The first load at offset 7 also fetches the manifest. The fixture holds that
response to prove launch order, so its elapsed time depends on the host
test driver. Offset 2,097,151 already has a mapping and incurs no fault.

## Synchronous and batched NOPs

Before implementation, one incognito `tests/hello` boot measured 3,996 ns
synchronous and 9 ns batched. After building both versions, three more boots
per build ran in alternating pairs, starting with main, pager and main.
The reference checkout was `2b86c0b7`. The branch also contains the
documentation-only change at `ba0244e8`. Every guest exited zero after one
million synchronous and one million batched operations.

| Build | Sync ns / round trip | Median | Batched ns / op | Median |
|---|---|---:|---|---:|
| Main | 1,430 / 1,358 / 1,331 | 1,358 | 7 / 7 / 7 | 7 |
| Pager | 1,427 / 1,327 / 1,502 | 1,427 | 8 / 6 / 8 | 8 |

The sync ranges overlap. These are Mac guest measurements. There is no
Raspberry Pi sample for this change.
