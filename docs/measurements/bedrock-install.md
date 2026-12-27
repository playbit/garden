# 2026-12-26, clone through installation and charging, ns per submission

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#clone-installation-and-charging)
on 226c7d41c with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of the same ARM64 executable, ten pairs per case per boot.
C ran first in odd pairs and the shell with G first in even pairs.
Each entry gives the median and range, including scheduling delays.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Space SNAPSHOT, C | 21.947 (21.027–29.042) | 22.063 (20.930–22.874) | 22.240 (21.000–25.608) |
| Space SNAPSHOT, shell and G | 30.969 (29.810–34.328) | 32.002 (30.537–40.628) | 32.717 (30.340–41.608) |
| Memory READ, C | 12.873 (12.095–20.649) | 12.496 (11.922–15.436) | 12.388 (11.800–17.324) |
| Memory READ, shell and G | 27.089 (24.831–30.551) | 24.977 (24.380–30.427) | 26.773 (24.018–28.642) |

Each runner starts with a 32,768-slot table and a single source in slot
one. It clones that source into slots 2 through 32,767. Space starts
with exactly 32,766 object charges available at both share levels, each
192 bytes including 24 bytes of side tables. Memory starts with no room
for a charge. Both use the same indirect call site. Divide elapsed ticks
by 24 MHz and 32,766 submissions. The timer includes checking every
returned handle. Setup, prediction and final byte comparison are outside
it. These runs exclude table growth, locking, ring traffic and eviction.

Across 30 pairs per case the median within-pair G/C ratios were 1.45
(1.03–1.93) for Space and 2.02 (1.22–2.55) for Memory. The shell and G
took longer in every pair. Keep C on the live path. No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound returning paths,
including growth. C uses at most 224 bytes, 16 for the adapter, 80 for
`op_cap_clone`, 64 for `cell_cap_grow` and 64 for `cap_table_grow`.
The shell and G use at most 352 bytes, 128 for the installer including
its 64-byte record plus 224 for [admission](bedrock-admit.md). The new
G function runs after admission and uses 16 stack bytes and 860 bytes
of instructions. Bounds exclude the timer, ABI probe and fatal diagnostics.
