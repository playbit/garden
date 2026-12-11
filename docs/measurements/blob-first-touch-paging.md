# 2026-12-10, first touch of a public range, cold and cached faults

The [usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB pages, four vCPUs,
2,048 MiB and EL0 cells without nesting. A headless reader uses a disposable
1 GiB store. The Mac serves the HTTP/3 origin over VZ NAT with the garden-ap
test peer at `17c89c1`. The fixture has four full 2 MiB chunks and a 97-byte
tail. [Guest recipe](../running.md#first-touch-public-blob-paging)

## First load

Four runs on fresh stores. The third includes nonblocking worker admission
for siblings sharing a pager. The fourth includes the single-lease launch
and four-waiter admission limit. Each cold sample includes the HTTP/3 request,
verification, durable commit, grant and mapping. Each cached sample boots a
new instance on that store with the provider disconnected and includes a
fresh grant and mapping. The G reader samples its monotonic clock immediately
before and after the ordinary load, then checks and prints the byte. Each
column gives the samples in run order.

| Byte offset | Cold | Reboot-cached |
|---:|---:|---:|
| 2,097,152, first byte of chunk 1 | 1,484.16 / 1,553.83 / 1,630.03 / 1,791.53 ms | 2.221 / 2.565 / 2.468 / 2.125 ms |
| 8,388,704, last byte of the 97-byte tail | 18.640 / 19.748 / 20.502 / 20.678 ms | 0.157 / 0.216 / 0.137 / 0.360 ms |

The first load at offset 7 also fetches the manifest. The fixture holds that
response to prove launch order, so its elapsed time depends on the host
test driver. Offset 2,097,151 already has a mapping and incurs no fault.

After integrating whole-blob eviction and removing the pager coroutine’s
temporary request, a fresh four-boot run measured 1,545.86 ms cold and
2.036 ms reboot-cached for chunk 1. The tail took 19.544 ms and 0.114 ms.
With LRU eviction integrated, chunk 1 took 1,690.25 ms cold and 2.651 ms
reboot-cached. The tail took 19.478 ms and 0.276 ms respectively.
After moving descriptor lookup outside session admission, chunk 1 took
1,519.74 ms cold and 1.347 ms reboot-cached. The tail took 18.797 ms and
0.127 ms.

## Synchronous and batched NOPs

Before implementation, one incognito `tests/hello` boot measured 3,996 ns
synchronous and 9 ns batched. After building both versions, three more boots
per build ran in alternating pairs, starting with main, pager and main.
The reference checkout was `2b86c0b7`. The branch also contains the
documentation-only change at `ba0244e8`. Every guest exited zero after one
million synchronous and one million batched operations.

| Build | Sync ns / round trip | Median | Batched ns / op | Median |
|---|---|---:|---|---:|
| Main | 1,126 / 1,146 / 1,159 | 1,146 | 5 / 5 / 5 | 5 |
| Pager | 1,142 / 1,155 / 1,142 | 1,142 | 5 / 5 / 6 | 5 |

A check after changing worker admission measured 1,241 ns synchronous
and 6 ns batched. The subsequent pager admission fixes measured 1,151 / 1,245 ns
synchronous and 6 / 6 ns batched in single before/after boots. The paired
sync ranges overlap. With whole-blob eviction integrated, hello measured
1,255 / 1,147 ns synchronous and 6 / 6 ns batched before and after
removing the temporary request. Single boots before and after changing
descriptor admission measured 1,178 / 1,324 ns synchronous and 5 / 6 ns
batched while other guest fixtures were running. These are Mac guest measurements. There is no
Raspberry Pi sample for this change.
