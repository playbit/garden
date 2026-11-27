# 2026-11-26, G2, explicit builds from the instance graph

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), Darwin 27.2.0, 16 KiB Mac
pages. Garden Linux 7.3.3 used 4 KiB pages, four virtual CPUs and
2,048 MiB under Virtualization.framework. Cells ran at EL0 with nesting
disabled. The development build used the checkout based on `ed39fb48`.
The packaged build used the starter disk and its pinned LLVM 23.1.6 SDK.

## Elapsed time and transfer size

Each time covers command launch to exit on the Mac. For each program,
one warm-up pair preceded five measured pairs, each comprising
`garden src build` followed by the direct one-app build. Times are medians
with the observed range in parentheses. Each pair compared the entire
flat binary. VM startup, initial graph import and SDK snapshot preparation
preceded the builds. The Mac was shared during the measurements.

| SDK | Program | C bytes to host | Binary bytes to cell | Source build (ms) | Direct build (ms) |
|---|---|---:|---:|---:|---:|
| Development | Hello | 104,404 | 46,740 | 378.7 (377.3–381.2) | 259.3 (258.3–261.7) |
| Development | Clicker | 221,397 | 75,748 | 472.4 (470.5–473.1) | 350.4 (346.8–351.4) |
| Packaged | Hello | 104,404 | 46,740 | 313.8 (309.6–315.0) | 181.4 (179.5–181.8) |
| Packaged | Clicker | 221,397 | 75,748 | 523.2 (521.5–525.7) | 376.4 (374.6–378.8) |

On the wire add 16 bytes to the request and 48 bytes to the binary reply.
The first INFO on each stream costs 48 bytes. Home exercised a 13,589,129-byte
translation unit and returned a 984,372-byte binary, covering backpressure
beyond the port's 4 MiB output ring.

## Repeat

With the same source imported at `main` on a running trusted instance,
run one warm-up and five measured passes, timing each command separately.
The release comparison uses the installed SDK script with the exported
tree and a private output directory as its second and third arguments.

```sh
for program in tests.hello.main tests.clicker.main; do
  built=$(_build/garden src build "$program")
  direct=$(tools/build-app.sh "$program")
  cmp "$built" "$direct"
done
```

## Guest hello

One incognito boot each of `./run.sh incognito=1 _build/tests/hello.bin`
on the base and on this change. The million synchronous round trips
averaged 30,065 ns on the base and 21,990 ns on this change. The million
batched operations averaged 35 ns and 27 ns respectively. Each guest
exited zero. There was no compiler port on these bare boots.
