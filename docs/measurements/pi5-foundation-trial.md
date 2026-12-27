# 2026-12-27, an installed Pi desktop on a second foundation

M7 startup, G4 selection. Can a matching Bedrock, init, compiler and
kernel load the edited desktop, build another program and still return
to Raspberry Pi OS without advancing the original profile?

## Control and procedure

M5 Max MacBook Pro, macOS 27.2 with 16 KiB pages. Apple Virtualization,
Garden Linux 7.3.3 with 4 KiB pages, native EL0 cells, no nesting.
One headless `tests/hello` run before and after allowing the second
fixed profile path in Bedrock. Both exited 0. One million synchronous
calls then one million batched calls measured 1,563 → 1,252 ns and
9 → 7 ns per op. Concurrent load differed. No speed conclusion.

On the 8 GiB Pi 5 with Active Cooler, microSD, Touch Display 2, paired
Ethernet and 115200 baud probe, start with the installed [edited
desktop](pi5-editable-boot.md) at 88fcab09. Build at 0672406de with
the second profile path, using `PI5_STORE=installed PI5_DEBUG=1`.
Run the [supervised upgrade](../running.md#trying-a-new-pi-foundation).
Both profiles use 1 GiB files on the Pi OS ext4 partition.

These hardware runs used the initial staging helper at 684a0c34f.
Its temporary Mac disk name selected a volatile compiler key. The runs
demonstrate display and local compilation, but do not establish that
management privileges survived a cold start. The corrected helper
uses the profile disk name, checks management from a new VM and
requires a per-stage ID absent from these UART traces.

## Trial

A prototype that updated the platform constants alone started Home
but failed the management query after restart. Merging the checkout
through Source and rechecking the live gateway preserved the installation
ID and the Pi edit to `sys.home.frame.BAR` (32). The probe identified
the B image paths, Linux 7.3.10-garden-pi5, Bedrock 697a1c59, init
297ed987 and the confirmed current root 8e08970d with binary 7bff222e.
No fallback or second Bedrock ran.

Two warm tryboots. Probe receive times from the first Linux line, rounded
to milliseconds. The initial Goodix probe failed with −121. The retry
registered the multitouch device before selection.

| Event | First | Second |
|---|---:|---:|
| Goodix device opened | 1.088 s | 1.080 s |
| Current slot logged | 1.207 s | 1.200 s |
| First KMS frame | 2.726 s | 3.155 s |
| G root ready | 2.729 s | 3.158 s |
| Second KMS frame | 2.843 s | 3.305 s |

On the first trial, open the frame namespace and run its snapshot. Seven native compile
jobs ran on the board. The first produced a 1,752,440-byte program.
The probe saw the new frame cell start 7.44 s after the first native
build line. The captured pixels showed the sample Home in its window.
This interval includes dependency builds and excludes waiting for the
first compile request. No physical menu gesture was measured.

Paired reboot returned to Pi OS (6.18.39+rpt-rpi-2712, argument 71).
The original store, key and firmware hashes matched. A new snapshot of
B still held the exact confirmed selection. Exercising adoption and
return on temporary boot files left the live default alone. The two
profiles diverge after staging. This does not test arbitrary cuts
during FAT writes or compatibility with future store formats.
