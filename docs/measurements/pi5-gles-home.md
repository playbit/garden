# 2026-12-22, Pi 5 compact GLES, Home and window movement

## Physical Pi OS replay

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, 16 KiB pages, no
nesting, kernel 6.18.39+rpt-rpi-2712. The [previous comparison](pi5-webgpu.md)
describes the wire capture, ARM64 Dawn, Node, Mesa and V3D versions.
Both paths here used the hardware GLES compatibility device, surfaceless
EGL and a disabled Mesa shader cache. No Vulkan override.

Capture 1280 × 720 Home with its local gateway, seeded store and no
agent port. Move to Instances and click, then Source and click. Drag
the title bar from (630,56) to (660,74) in five steps, release and
move to (500,300). Generate the commands on the Mac, selecting compact
coverage for the new capture. Apply the compact shader constant to the
older capture as in the previous comparison. Replay the two streams
on the Pi in fresh processes, alternating old/new, new/old, old/new.

Times in ms, median (min–max) across three runs. The first row includes
device creation. The second takes the median interval over 16 subsequent
mapped frames in each run. These are back-to-back replays, excluding the
script delays, app logic, Bedrock's display write and panel refresh.
They measure rendering through GPU readback, not touch latency.

| Measurement | Previous | Updated |
|---|---:|---:|
| First visible Home | 3,462 (3,452–3,473) | 1,568 (1,562–1,572) |
| Subsequent display readbacks | 196.42 (196.33–197.21) | 106.66 (106.59–106.76) |
| Last visible frame, cumulative | 6,585 (6,571–6,600) | 3,257 (3,251–3,263) |

All 17 visible frames matched by SHA-256 in each pair and byte for
byte in the saved first pair. The old capture started with an additional
black clear. No validation error or device loss. The Pi reported
52.1°C, 2,913 RPM and throttled=0x0 after the replays.

The local gateway has no operator to request a picture. Omitting its
inspection tree removes the 7,372,800-byte HDR readback per frame and
retains the 3,686,400-byte SDR readback. The painter specializes solid
boxes, backdrop and blend stages, and copies aligned blend patches
directly. The table measures the combined change.

## Garden on the same board

Boot from SD with the 7-inch Touch Display 2 and wired netconsole.
Linux 7.3.10-garden-pi5 runs directly on the Pi with 4 KiB pages.
The new kernel is 6,760,456 bytes with no loadable modules. Compressing
the assets, compiler and GPU runtime reduced the Home initramfs from
193,159,061 to 155,112,951 bytes before adding test instrumentation.

The earlier image held the kernel for 30 seconds to let the Mac recover
its Ethernet address. Netconsole came up at 36.30 s, the first fb0
write at 38.82 s and the third composite at 40.94 s. Removing the
hold trades away early log delivery over Ethernet.

For the two faster boots, a temporary GPU service hook counted full
1280 × 720 × 4 byte maps and logged their times after the link recovered.
The first maps were at approximately 7.50 and 7.26 s of kernel uptime.
For example, the second boot reported a service age of 25.017 s at
30.277 s with the first map 2.001 s after service start. These times
exclude firmware and SD loading and precede the panel write.

On the first faster boot Linux registered only the KVM input devices.
After extending the GT911 probe retries and keeping Bedrock's device
scan open, the next boot registered both Goodix and the five KVM
devices. The Active Cooler reported 2,942 RPM at 50.15°C, PWM 75.
This single boot cannot establish how often the probe needs a retry.

The operator confirmed that touch worked and felt faster. At 80.26 s
of uptime the GPU service had mapped 93 display frames. The 86 intervals
under 500 ms averaged 149 ms, about 6.7 updates/s during bursts. This
includes one startup interval and gaps between gestures below the cutoff.
It excludes six longer gaps. It does not measure tap-to-photon latency
or the panel refresh rate. The third composite took 129 ms. No GPU
errors appeared in the portion of the log received over Ethernet.

## Review follow-up

The paired timings above describe the original compact optimization
at f867dad7e. After restoring the rounded clip's Bézier shoulder and
preserving wide-box edge precision, a fresh capture of the gesture
yielded 14 frames. One Pi OS replay reached the first map at 2,121 ms
and the last at 3,677 ms with zero validation errors. The changed frame
count precludes a frame-by-frame comparison to the 17-frame sequence.
