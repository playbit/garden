# 2026-12-31, first-use V3D compilation during a protected Pi boot

G4 standalone recovery and M7 acceptance 10. Pi 5, 8 GiB, Active Cooler,
Touch Display 2 at 1280 × 720, microSD, Linux 7.3.10 with 4 KiB pages,
native EL0, no nesting. M5 Max MacBook Pro, macOS 27.2, 16 KiB host
pages. Garden ae9ea0730, native Dawn GLES and Mesa 26.2.8.

## Where the submission time went

The [previous trace](pi5-first-frame-budget.md) showed 270–277 ms in
one queue submission. For four warm boots, trace the Dawn submit call,
the GLES functions returned by EGL and the V3D driver's calls to
`v3d_compile`. Buffer events on the Pi and print after flip three, with
a 350 µs cutoff. Identify the work by its draws, since a small extra
submit preceded them in the last control.

| In run order, ms | First submit | Image and outline submit | Synchronous V3D compilation inside it | GPU service ready to first flip |
|---|---:|---:|---:|---:|
| Control | 103.616 | 273.248 | 268.396 | 1445 |
| Workers | 52.371 | 20.294 | 18.733 | 1248 |
| Workers | 18.208 | 20.355 | 18.773 | 1212 |
| Control | 104.302 | 282.684 | 277.382 | 1474 |

Two `glDrawArraysInstanced` calls took 107.662 and 161.471 ms on
the first control. The six nested compiler calls account for 98.2%
of the entire submit. By pipeline link order, the fragment shaders
for `imageBox` and `outlineInk` cost 92.611 and 156.591 ms. The
vertex and coordinate variants cost another 19.194 ms. These are CPU
wall times inside the driver. They do not measure GPU execution.

## Overlap

The [experimental patch](../../tools/pi5-startup/v3d.patch) gives
Mesa two workers and an eight-job queue. At fragment state creation
each job gets its own NIR clone and predicts the ordinary single-target
variant. At the first draw the GL thread waits and compares the entire
key. A mismatch or failure discards the result and uses the actual
draw state for synchronous compilation. Upload stays on the GL thread.
There is no persistent shader cache.

The measurements below predate a review fix. Mesa 26.2.8 signals job
completion with a release exchange, but the Linux wait can return
after a relaxed load. The published patch adds an acquire fence before
the GL thread reads or frees the worker's results. The revised driver
has been cross-compiled but has no new physical timing sample.

In the first worker run, image compilation started at 1621 ms and
took 104 ms. Outline started at 1779 ms and took 188 ms. Both finished
before the submit began at 2094 ms on Linux's monotonic clock. They
overlapped later pipeline creation while Home assembled its first
frame. They still started after Home launched. The first eight pipeline
creations themselves grew from 476 to 528 ms in this pair. Counting
the whole interval from GPU service readiness to the first flip gives
a 197–262 ms reduction across the four runs. Do not add the worker
times to the main thread.

## Boot and interaction

Use the [protected pair](pi5-protected-home.md#installation), default
CPU policy, separate test directories and the same editable seed before
preparing each pair. Verify both selections in the VM. The source root
starts with `44d3dd00056d` and the manifest with `07b6ea5d4a4b`.
A stayed at `b30260290171`. B was `a621da8eaf50` and `709c8d580f8f`
in the trace, then `d990509cbe66` and `10010cffefc8` without the
trace. Each pair keeps both kernels, image verification, the ticket
flush, watchdog and touch recovery.

Align Debug Probe timestamps with the firmware's `Starting OS` timer
on each run. Garden Linux is its first version line. Send Alt-Space
through USB after the second KMS message. Key marks the host write.
The third flip bounds the visible response including serial delay.
Verify Skyview and then Home after Escape over paired Ethernet.
All columns below are milliseconds from the firmware clock origin.
A warm restart cannot establish a power-on time.

| Boot | Firmware handoff | Garden Linux | Flip 1 | Flip 2 | Key | Response |
|---|---:|---:|---:|---:|---:|---:|
| Warm control, traced | 6357 | 7650 | 10578 | 10712 | 10754 | 10778 |
| Warm workers, traced | 6366 | 7659 | 10377 | 10509 | 10546 | 10577 |
| Warm workers, traced | 6596 | 7923 | 10705 | 10855 | 10878 | 10906 |
| Warm control, traced | 6443 | 7718 | 10690 | 10806 | 10838 | 10873 |
| Warm control | 6356 | 7674 | 10526 | 10644 | 10675 | 10694 |
| Warm workers | 6517 | 7843 | 10686 | 10836 | 10866 | 10888 |

On the untraced warm pair, service readiness to first flip fell from
1418 to 1169 ms. The driver's work did not explain all the variation.
The service itself started 238 ms later on the Linux clock. Home's
startup message arrived at 9910 versus 9522 ms on the firmware clock.
From that message to the first flip took 776 versus 1004 ms. The
shortcut response was 194 ms later overall.

Five of the six warm Garden boots logged a failed first Goodix probe
(`-121`), including both traced controls. All six found multitouch
before Home. The interaction check used a USB keyboard.

The [desktop](../../src/sys/desktop.g) already calls
[`gpu.start`](../../src/sys/desktop/gpu.g) before entering its event
loop. On the first worker boot the compositor reported the display at
9574 ms, the GPU backend at 9603 and Home at 9628. Simply moving
[`paint.start`](../../src/std/paint.g) to the beginning of that function
offers little lead time. The earlier opportunity is between GPU service
readiness and the first client request. On that run the service reported
ready at 1114 ms and the adapter call started at 1517 ms on Linux's
clock. Preparing shaders there would need the right program and device
before the editable compositor sends its commands. Avoid hard-coding
Home's shaders into the service.

All six warm boots confirmed B, reported the matched logo and an
active watchdog, and had zero frame copies in the GPU counters.
The paired Home and Skyview PNGs after the shortcut and Escape
matched byte for byte across runs. The control and worker variants
showed no GPU fault or validation error. The Goodix retry and the
known EL2 virtual timer warning were independent of shader selection.

## Repeating the experiment

In an isolated worktree with the Pi sysroot, build the runtime so the
pinned source has been verified and unpacked. For the experimental build only,
apply the patch and force the runtime recipe to run again.

```sh
gmake _build/kms/runtime.zst
patch -d _build/mesa/mesa-26.2.8 -p1 < tools/pi5-startup/v3d.patch
PI5_DEBUG=1 PI5_STORE=installed gmake -W host/pi5/runtime.sh pi5-kms
```

For these runs, rebuild just the affected object with the same Ninja
commands and relink a separate Gallium library. Replace the Mesa archive
in B before computing its identity and preparing both slots. Follow the
[board guide](../pi5.md) for handoff and recovery. Keep the patched
source out of the ordinary build directory.

The prototype assumes one process-lifetime driver. It can compile
unused variants and wait for a wrong prediction before retrying.
It also reserves extra space in every shader object. Leave it out
of normal images pending a bounded startup policy, driver lifetime
tests and measurements on other workloads.
