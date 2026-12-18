# 2026-12-17 · Preparing an unfamiliar G program

Apple M5 Max, macOS 27.2, 16 KiB host pages. Virtualization.framework,
no nesting, four vCPUs, 2 GiB, Linux 7.3.3 with 4 KiB guest pages, EL0.
Built over 8fcf840a. Run `gmake` and `python3 -B tests/prepare.py`.
The host had other builds running. These single samples illustrate
which work a request incurred.

The [driver](../../tests/prepare.py) installs two [editors](../../tests/fixtures/prepared-editor.g)
after building the [launcher](../../src/tests/prepare.g). Changing just
the first worker gives a third selection. Each has two images.
The launcher receives five H values, including a changed declaration
and a dropped pin with the same P as the revised editor. It requests
the original declaration in each case. The last two identities fail
before acquisition. It passes no file authority to preparation.

| Boot of the same offline disk | Compiler jobs | Second editor | Warm first editor | Revised first editor |
| --- | ---: | ---: | ---: | ---: |
| Empty cache, profile key | 6 | 1,558,426 µs | 169 µs | 1,565,410 µs |
| Restart, same key | 0 | 1,944 µs | 146 µs | 1,614 µs |
| Restart after collection, same key | 6 | 1,544,179 µs | 169 µs | 1,605,799 µs |
| Restart outside profile, transient key | 6 | 2,150,332 µs | 159 µs | 2,390,880 µs |

Times span the typed request through receipt. The first request for
the first editor was cancelled after sending. Its retry can wait for
the abandoned build, so the second editor gives a cleaner cold sample.
A separate buffered result went unclaimed. The warm column follows
that request. The live Programs each started twice with new file
channels and revision tokens. Each editor started its worker for the
first time after preparation closed. Collection on boots two and four
removed six stored results before the first start.

In a separate trace over 548cc768 I logged the walk inside `checked_pin`,
the reuse and walk branches of `find_member`, unscoped lookup in
`find_build`, the result of sending the reply, and closure of the
preparation endpoint. Each boot walked four closures once each,
including the refused declaration. No missing pin triggered a walk.
All 18 jobs across the four boots reused the checked model. There were
zero global searches, zero additional walks for compilation and zero
walks or jobs on warm preparation. Only a model that fits beside the
emission buffer and survives intervening graph operations can be reused.

Each boot recorded one failed delivery to a cancelled reader, two
refusals, five successful transfers and closure before launch. Init
and Source stayed alive for their other duties. This measures the
explicit service, separate from [Home's implicit launches](retained-launch.md).
