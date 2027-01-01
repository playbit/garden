# 2026-12-31, Pi 5, time inside the first GLES frame

G4 standalone recovery and M7 acceptance 10. Use the
[protected setup](pi5-protected-home.md#installation) with an 8 GiB
Pi 5, Active Cooler, Touch Display 2 at 1280 × 720, microSD and
native Dawn GLES. Linux 7.3.10, 4 KiB pages, native EL0, no nesting.
The M5 Max MacBook Pro ran macOS 27.2 with 16 KiB host pages.

## Scope

Use a private editable pair on ae9ea0730 with the normal selector,
independent boot slots, ticket flush, watchdog, logo and physical
recovery checks. Skip camera discovery on the Garden path. Leave Pi OS,
the original banks and the EEPROM unchanged. Give the test profile
its own SD and firmware directories.

Compare the kernel default (ondemand) with a request for
`cpufreq.default_governor=performance` on Garden B, at stock clock limits.
The kernel has both governors built in. Keep B's kernel and archive
identical. Copy the same seed **before** preparing the desktop and
confirm both selections in each pair in the VM. The manifest starts
with `07b6ea5d4a4b` and the root with `44d3dd00056d`. B has identity
`1dbf266f9286` on the control and `b664787303b4` with the extra word.

Instrument the test GPU service in memory. Record elapsed host calls
on the Pi, then read the results over paired Ethernet. Report individual
calls of at least 3 ms, rounded down to whole ms. Pipeline and submit
columns sum those calls before the first flip. Queue submission includes
driver work and possible waits. It does not measure GPU execution alone.
Presentation includes the rotation pass, fence and panel acknowledgement.
Do not add its nested rotation time a second time.

The Debug Probe opened but delivered no bytes. Use Linux monotonic
milliseconds for the service, first and second flip columns. This clock
omits firmware, the selector and early kernel work. Each row is a warm
restart through Pi OS. After the link came up, check the Home tree,
send Alt-Space through the physical KeyMod, check Skyview, then Escape
and Home. The connection comes up too late to time that interaction.

## Results in run order

| Policy requested | GPU service | Flip 1 | Flip 2 | Service to flip 1 | Pipeline creation | Queue submission | Present |
|---|---:|---:|---:|---:|---:|---:|---:|
| Default | 1119 | 2589 | 2705 | 1470 | 460 | 398 | 25 |
| Performance | 1190 | 2647 | 2763 | 1457 | 466 | 402 | 25 |
| Performance | 1012 | 2451 | 2568 | 1439 | 477 | 406 | 26 |
| Default | 1131 | 2608 | 2724 | 1477 | 472 | 398 | 53 |

All four boots reported the logo and an active watchdog. The expected
Home, Skyview and Home trees appeared on each. The first control's
initial connection timed out. Read its preserved counters on the same
boot after the cable address appeared.

The 196 ms spread in first flip time between performance runs includes
178 ms of variation before the GPU service was ready. The two controls
differed by 12 ms at that point. Service to first flip took 1439–1457 ms
with the extra word versus 1470–1477 ms on the controls. The final
control spent an extra 28 ms in present alone. Neither pipeline
creation nor submission improved consistently. These four samples
do not establish a speedup. The trace did not sample the actual CPU
frequency or governor at runtime. Leave the installed policy alone.

Eight pipeline creations and four queue submissions account for
858–883 ms of the 1439–1477 ms after the service became ready. The
second submission took 270–277 ms. The first presentation itself took
25–53 ms. The next useful split is inside that second submit, between
GLES program compilation, drawing and waiting. Compare the resulting
pixels and first interaction as well as the first frame to catch work
merely shifted to the next input.

The [last timed cold shortcut](pi5-protected-home.md#physical-cold-start)
was 10.771 s on a different build. Garden Linux first logged at
7.611 s, leaving 389 ms for everything after that banner at the 8 s
target. Even removing all 1.272 s between the kernel banners from
that run would leave 9.499 s. These are budget calculations. The
warm counters above cannot update that cold result.

## Exclusions and recovery

On an earlier instrumented f80093da9 pair, two ordinary-policy
restarts showed first flips at 2587 and 2574 ms. Exclude those from
the comparison. They used another root and preceded the final
recovery deadline checks.

An initial attempt to switch the policy on that older pair changed
the bank identity in the shared header without preparing the matching
boot slots. The test ticket was consumed, the board returned to Pi OS
with marker 71, and the original ticket and store were intact.
`boot_desktop_open` hashes the header into the boot Space name.
`boot_space_index` requires the corresponding prepared Space on an
installed boot. This explains why even a correctly hashed replacement
header cannot reuse the old selections. No UART trace was available
to identify the exact failing instruction. Exclude this attempt.

After the final control, check the trial ticket again in Pi OS. Restore
the original config.txt and tryboot.txt and check their hashes, the
saved Pi OS settings, installed banks and B ticket. The original store
and key still matched their on-board checksums. Remove the test files
and restart normally. The paired bridge reported the logo, watchdog,
two flips and the original Home title at y=12. This installation used
another image and profile. Exclude it from the comparison.
