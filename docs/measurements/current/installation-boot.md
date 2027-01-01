# Boot of a verified installation

## Raspberry Pi 5

With the same experimental banks and a smaller shader module, the
warm median from opening the shared desktop to first flip fell from
1,329 to 1,209 ms. One cold boot reached the header at 7.816 s,
Home at 8.906 s and the shortcut response at 9.119 s.
[Jan 1, first paint](../pi5-first-paint.md)

On the independent loader, starting the RP1 display while Linux
discovered the SD card reduced Linux to the shared desktop from
1,165–1,187 ms to 950–969 ms. Two warm boots each, isolated store.
[Jan 1, early panel](../pi5-early-panel.md)

With a compressed kernel in the independent loader, one physical
cold boot reached Garden Linux at 6.859 s and responded to Alt-Space
at 9.537 s. Two alternating warm pairs saved 153–154 ms in firmware
reading and verification combined.
[Jan 1, firmware payload](../pi5-firmware-payload.md)

The experimental independent loader started Garden Linux at 7.290 s
and reached the first visible Alt-Space response at **10.030 s** on
one physical cold start. A corrupted bundle reset to A. A separate
cold start with an intact bundle and spent ticket also selected A.
[Jan 1, independent loader](../pi5-loader.md)

One protected cold start with the corrected experimental V3D driver
reached the Garden Linux banner at 7.630 s and responded to Alt-Space
at 10.457 s on the firmware clock. The original installation and
Pi OS recovery were restored and verified.
[Jan 1, cold start](../pi5-cold-shader.md)

On an untraced warm pair, overlapping V3D compilation reduced the
GPU service to first flip interval from 1418 to 1169 ms. Earlier
startup varied enough to reverse the result at the keyboard, from
10.694 to 10.888 s on the firmware clock.
[Dec 31, shader preparation](../pi5-shader-overlap.md)

Four protected warm boots reached the first flip at 2.589–2.608 s
with the default CPU policy and 2.451–2.647 s with a performance
request, on Linux's monotonic clock. Keep the default. A changed
command line also needs newly prepared shared boot slots.
[Dec 31, paired startup trials](../pi5-first-frame-budget.md)

On two confirmed warm starts, listening during startup reduced the
touch detection to selection interval from 109–112 to 40–55 ms.
The first frame appeared earlier but the USB shortcut response was later.
[Dec 30, recovery during startup](../pi5-gesture.md)

One earlier protected cold start responded at 10.771 s on the firmware clock.
The original touch check missed both attempts to enter recovery.
A diagnostic that waited for a fresh touch confirmed both the previous
desktop and Pi OS recovery on the physical panel.
[Dec 30, touch recovery](../pi5-protected-home.md#touch-recovery-on-the-glass)

On an isolated editable pair, a mismatched B failed before init.
The selector's fallback route displayed the edited A desktop at
19.564 s including the restart. Its draft survived. A separately
prepared pair booted offline without a compiler and confirmed B.
The original installation used a different manifest and stayed in place.
[Dec 30, standalone recovery](../pi5-protected-home.md)

Over three rounds bypassing the selector, the median first Home flip
on Linux's monotonic clock took 2.304 s with the service (ae23c3ed5)
and 2.319 s with the direct grant (8d9f9a8c2) on a fresh store. With a
saved run the medians were 2.616 s and 2.641 s. The ranges overlapped.
The direct grant reduced median microSD reads by 0.41 and 0.59 MiB
respectively. A separate idle check found 80 KiB resident in the service.
[Dec 29, paired boots and recovery](../pi5-installation-grant.md)

## M4 Pro

From the start of `vzrun` to a ready Source on a fresh disk: 326 ms at the
median of 40 boots on a busy Mac mini. Replacing the Linux process that read
the installation's key with a message from Bedrock changed this by less than
its spread.

- [Dec 29, installation grant](../installation-grant.md)
