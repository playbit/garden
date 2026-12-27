# 2026-12-27, final object release, ns per decision

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#final-object-release)
on 5a5fcc694 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of one ARM64 executable. Each cell gives the median and
range for ten samples, including scheduling delays. C went first in
odd pairs and the shell with G first in even pairs.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Space, C | 7.618 (7.095–11.208) | 7.571 (7.233–8.222) | 7.902 (7.479–10.498) |
| Space, shell and G | 11.190 (10.412–15.925) | 11.247 (10.351–11.523) | 11.504 (11.172–15.953) |
| Channel pair, C | 34.368 (32.171–67.988) | 31.120 (30.614–36.616) | 34.803 (32.216–36.433) |
| Channel pair, shell and G | 30.619 (26.647–52.236) | 26.319 (25.131–50.410) | 29.872 (26.723–33.259) |

Divide elapsed ticks by 24 MHz and 16,384 Bedrock-owned Space entries
or 8,192 drained Channel pairs. Both batches free entries in the same
full table, with the same indirect call site and result check. Setup
and final state checks are outside the timer. The comparison excludes
locking, ring traffic, drop, queue discard, store callbacks and Memory
backing. Each pair returns two objects and two queue reservations. C
updates the parent share for each charge. The shell applies the combined
refund once after two G calls.

Across 30 pairs of samples per case, the median within-pair G/C ratio
was 1.48 (0.97–1.68) for Space and 0.85 (0.41–1.65) for Channels. The
shell with G took longer in 29 Space samples and three Channel samples.
The host was busy. These timings include the different ways of applying
refunds. The live path stays in C and no budget changed.

Linked calls and Clang 23.1.5 frame reports bound returning paths. C
uses at most 112 stack bytes through the adapter (16), pair release
(32), entry release (48) and share subtraction (16). `object_free`
restores its 48 bytes before branching to entry release. The shell uses
176 plus at most 16 for either G or `pool_give`, totalling 192 bytes.
The G function has 804 instruction bytes and no calls. Bounds include
the directed Memory cases and exclude the timer, ABI probe and fatal
diagnostics.
