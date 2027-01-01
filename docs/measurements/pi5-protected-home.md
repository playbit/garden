# 2026-12-30, Raspberry Pi 5, protected startup and recovery

G4 recovery and M7 item 10. Physical 8 GiB Pi 5, Active Cooler, microSD,
Touch Display 2 at 1280 × 720, V3D GLES, KeyMod USB keyboard and Debug
Probe at 115200 baud. Linux 7.3.10 on both kernels, 4 KiB pages, native
EL0 without nesting. M5 Max MacBook Pro on macOS 27.2, 16 KiB host pages.

## Installation

On f14842939, the whole-tree check passed but both the host graph
import and the installed Pi seed stopped at the 2,359,296-token limit
while reading back the full forms. The test images used ad1ee0039,
the same revision plus the pending source limit increase. They
imported the entire tree.

Keep the installed selector, both banks, original key and shared volume
in place. Use a scratch build of Bedrock and the selector with only
the private SD and firmware directory prefix changed from
`garden-shared` to `garden-qualif`. Check the original recovery files,
bank identities and armed ticket before staging. Give the test pair
its own ticket and reset route, 75 to test A, then 71 to Pi OS.
Use only the original Pi OS settings on recovery. Leave the EEPROM alone.

Try the new foundation once on a byte-checked SD copy of the existing
profile with a disposable key. Bedrock rejected the older shared
header (manifest prefix `3bd3b27d30dc`) before starting init. Pi OS came back automatically and the
copy still matched the original volume. This tests the header guard.
It cannot demonstrate an upgrade of the existing desktop.

## Editable pair

Seed a private editable installation and use `shared.prepare` to
confirm the same desktop independently on A and B. The images use
the same kernel and archive. Give A a nine-second panic timeout and B
ten seconds to distinguish their identities. The manifest digest
starts with `d583a7fffbc5`.

On A, edit `sys.home.frame.BAR` from 24 to 32 in Home. Commit,
request local review of main and use the physical KVM to prepare,
select and restart. The new root `2b076f38c1c4` replaced
`00ae855abafd`. Init confirmed binding `952518e2e6a9` after the
first frame. The title moved from y=8 to y=12. Save 33 as a draft.

For a negative trial, give the selector the correct identity of a
compiler-free B. Leave the editable shared header untouched, so both
the manifest and the B identity differ. The selector consumed the
test ticket and launched B. Bedrock rejected the header and reset.
A displayed the confirmed 32-pixel desktop 19.564 s after the Pi OS
restart line, including the second firmware pass. Reopening the editor
showed the 33-pixel draft. In Pi OS the test ticket was all zero and
the original ticket still selected B.

After restoring the matching B and explicitly rearming the test ticket,
B started its own original desktop, binding `96310cdcc70c`, with
the title at y=8. On both banks the main revision shown in Home was
`6WNDcz...` and the editor reopened on 33. The paired bridge
answered and the watchdog remained active. Use the unchanged root,
code, binary and binding together to check a return. Checking the
source ref alone would miss a wrong executable.

## Timing method

Use the [selector timing procedure](pi5-selector-startup.md). For a
warm boot, time from the Pi OS restart message. Send Alt-Space on
the second KMS message with the USB keyboard. The third flip bounds
a visible response including USB, scheduling and UART delay. Check
Skyview and Home after Escape on paired boots. Keep the two kernels,
ticket flush, image checks, watchdog and touchscreen recovery enabled.

## Compiler-free restart

Prepare a separate pair with the same compiler digest, the compiler
flag cleared and no compiler file. Both banks must have the same
manifest. Write the matching header and confirm both selections before
leaving the Mac. Exclude the debugging service and its key from both
Pi archives. In the test copy only, have the local review operator
read the current slot and request a clean halt after 20 idle seconds.
No Ethernet or filesystem service on the Mac supplies the running Pi.

The first attempt booted Pi OS because the temporary marker 75
was still set. Run the recovery configuration to clear it and handle
it explicitly in the lab's one-shot file. Exclude that attempt from
the timings. The next B boot ran the original Home binding without
a compiler job and rearmed its own ticket after the second flip.
The local operator reported current binding `96310cdcc70c` and the
board returned to Pi OS automatically.
Authenticated kept-build records were available. This does not test
service admission after those records are removed. That still
depends on `verified_service` in init.

## Protected restarts

Build B again with `CONFIG_DEFERRED_STRUCT_PAGE_INIT=y`. Keep the same
selector, archive, command line and root. Since changing the kernel
changes the identity, prepare its header on a separate copy and verify
both selections before boot. Return to the editable pair for the final
control. The offline and failure trials above are excluded.

The rows are in run order, in ms from the Pi OS restart message.
The Linux columns mark the first version line from each kernel.
The selector rearmed B after the second frame on every run. All four
runs had the same root, code, binary and binding, no compiler jobs,
an active watchdog, and the expected Skyview and Home trees.

| Kernel | Firmware handoff | Selector Linux | Garden Linux | First flip | Second flip | B rearmed | Shortcut response |
|---|---:|---:|---:|---:|---:|---:|---:|
| Control | 6399 | 6446 | 7717 | 10670 | 10786 | 10796 | 10886 |
| Deferred | 6383 | 6431 | 7702 | 10621 | 10736 | 10775 | 10836 |
| Deferred | 6462 | 6510 | 7781 | 10754 | 10870 | 10915 | 10954 |
| Control | 6375 | 6422 | 7694 | 10691 | 10808 | 10817 | 10890 |

Deferral moved the first timer diagnostic from 332–334 ms after the
Garden banner to 209 ms. At Bedrock's first line the difference had
shrunk to 42–54 ms. The controls took 2953 and 2997 ms from Garden's
banner to first flip, versus 2919 and 2973 ms with deferral. Measuring
only from Linux's monotonic clock misses early kernel work. That clock
reported 2600 and 2645 ms for the controls and 2688 and 2742 ms for
deferral. With two samples each and overlapping end-to-end times,
keep the current configuration.

The two controls spent 1271–1272 ms between kernel banners. Even
eliminating that entire interval would leave about 9.62 s on these
restarts. In both controls the compositor reported its first completed
composition 626–645 ms before KMS reported the first flip. That interval
includes asynchronous GPU work and presentation. Splitting it needs
a trace on the GPU side. Avoid deriving a GPU execution time from the
two console messages.

## Return to the installed system

Before booting the original desktop, verify the original configuration,
one-shot recovery file, saved Pi OS configuration, foundation files
and B ticket. The private key and shared store still matched the
pre-test checksums computed on the Pi. Remove the test directories.
An ordinary restart selected B (`d5c007bf9ef8`), ran its confirmed
root `ca013720cda7` and rearmed the selector. The first flip took
11.916 s and the shortcut response took 12.149 s. Escape returned to
Home. This was a different installation with its own firmware settings
and store. Exclude it from the kernel comparison.

## Physical cold start

Rebuild the editable pair on ad1ee0039 with the control kernel.
On a fresh isolated store, confirm the 32-pixel edit on A and leave
B on the original 24-pixel desktop. Use the protected selector on
ordinary power-on, with camera discovery disabled for this path.
Check reset 75 leads to A and 71 leads to Pi OS before shutdown.

The probe recorded `Power down` and `Halt`. Disconnect only USB-C power
for ten seconds and reconnect once. The probe recorded `power-on-reset 1`.
Anchor UART block arrivals and the KVM write on the same host clock to
the firmware's `Starting OS 6293 ms`. This excludes any time between
plugging in the cable and the firmware clock starting. One cold sample,
with the ordinary touch check and no diagnostic delay.

| Event | From firmware timer start |
|---|---:|
| First BOOTSYS message | 1.016 s |
| BOOTLOADER | 4.184 s |
| Read /config.txt | 5.096 s |
| Firmware handoff | 6.293 s |
| Selector Linux banner | 6.339 s |
| Garden Linux banner | 7.611 s |
| Touchscreen detected | 8.989 s |
| Init started the G root | 9.383 s |
| First Home presentation | 10.604 s |
| Second presentation | 10.721 s |
| Selector confirmed B | 10.744 s |
| Host sent Alt-Space | 10.753 s |
| Third presentation | 10.771 s |

B (`dd5b13222e59`) ran binding `96310cdcc70c` with the watchdog active.
The paired bridge showed Skyview twice, then Home at y=8 after Escape.
The response was 2.771 s over the 8 s target. The
[earlier cold measurement](pi5-selector-startup.md#physical-cold-start)
used a different build and installation. The differences between these
single samples cannot isolate an individual optimization.

## Touch recovery on the glass

**The normal startup check missed both attempts.** On the editable
pair used for the cold start, boot A twice with fingers held on the
top corners. On each restart Bedrock found the Goodix multitouch
device, skipped the menu and ran the confirmed 32-pixel Home. The
first attempt had uncertain finger placement.

For diagnosis only, build a separate pair. At the 70 ms check in
`input_boot_previous`, record the panel's current contacts and keep
sampling with `contacts_restore` every 25 ms for up to four seconds.
Stop when both corners are down. Keep the physical bus check, corner
geometry, menu, lift requirement and confirmation logic unchanged.
The diagnostic changes the Bedrock identity, so prepare a new store
with its own confirmed 24- and 32-pixel builds. Exclude both runs
from the startup measurements.

Hold both corners through startup, lift and touch both again after
the logo appears. Times below start at the ordinary contact check.
They include the person's wait before retouching.

| Physical menu choice | Contacts at check | First contact | Both corners |
|---|---:|---:|---:|
| Return to the previous desktop | 0 | 375 ms | 401 ms |
| Start Raspberry Pi OS | 0 | 1782 ms | 1807 ms |

On the first run, lift both fingers and tap the middle row. Init
installed the previous selection on A and restarted. The running
binding changed from `a26b691d74d6` to `d69ce9283dcc`. The first
flip confirmed that selection without a compiler job. Home returned
to y=8 while the editor still showed `const BAR int = 32`.

On the second run, keep holding until about two seconds after the
logo appears. Linux still showed zero contacts at 1508 ms after the
check. Lift, touch both corners again, lift and tap the bottom row.
The probe recorded `operator: start Pi OS` and SSH reached Pi OS
`6.18.39+rpt-rpi-2712` with marker 71.

Bedrock reads current tracking IDs and positions with
`EVIOCGMTSLOTS`. The kernel's Goodix polling callback reads every
contact in each ready report. The observations are consistent with
the panel missing fingers already present at startup. They do not
locate the loss inside the controller or the driver. The longer
sampling window is a diagnostic, and the normal image still has
the 70 ms check.
