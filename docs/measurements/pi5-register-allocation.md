# 2026-12-25, compiling Home on the Pi with sparse register scans

Repeat the [title-bar edits](pi5-native-home.md) on the
[warm restart build](pi5-warm-restart.md), Raspberry Pi 5, 8 GiB,
Active Cooler, Touch Display 2, SD and Linux 7.3.10-garden-pi5,
4 KiB pages, EL0 without nesting. A MacBook Pro M5 Max running
macOS 27.2 with 16 KiB pages seeded a separate installation for each
compiler. The Pi compiled the full Home program on every edit. No
new cache. Times below are milliseconds.

| Compiler and BAR | Parse | Check | Code | Link | Home | Prepare to review |
|---|---:|---:|---:|---:|---:|---:|
| Before, 36 | 298 | 1,291 | 2,434 | 11 | 4,035 | 9,124 |
| After, 36 | 298 | 1,292 | 997 | 12 | 2,600 | 7,649 |
| After, 32 | 301 | 1,286 | 1,001 | 12 | 2,600 | 7,690 |
| After, 28 | 301 | 1,288 | 997 | 12 | 2,597 | 7,702 |

Home uses the compiler's four monotonic intervals, summed before
rounding. The last column starts on the Mac before invoking the KVM
F11 command and ends when UART prints the review of the prepared
desktop. It includes the root program, Home, publication and some
USB and serial delay. The prior study started on the first UART
message instead.

For the same edit to 36, Home's source hash matched, both binaries
were 2,344,000 bytes and the Home pictures matched pixel for pixel
after Alt-Space and Escape. All three edited roots after the change
were confirmed on the Pi. This did not compare binary contents.

The change combines skipping empty words in register sets, limiting
dataflow passes to the words needed by this function, clearing only
registers and allocated spill slots between blocks, and sizing parallel
copies by the moves on an edge. This comparison does not separate their
effects. Checking is now the longest interval. The two-second goal
for a full Home compile remains open.
