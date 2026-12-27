# 2026-12-26, Pi 5 USB input discovery and first presentation

M7 acceptance 10. Investigate the [233 ms gap after surface
configuration](pi5-paint-stages.md) on the 8 GiB Pi 5, Active Cooler,
Touch Display 2 at 1280 × 720, SD, Linux 7.3.10-garden-pi5, 4 KiB
pages, native EL0, no nesting. Native Dawn GLES, Mesa 26.2.8,
V3D 7.1.7.0. MacBook Pro M5 Max, macOS 27.2, 16 KiB pages, one
115200 baud Debug Probe reader. The Openterface KeyMod was attached
over USB throughout. No cable changes.

## Where the time went

The desktop already had a scene. It was waiting to process its first
display tick. In the control run the next Dawn request followed the
compositor taking the tick by only 0.14 ms.

```mermaid
sequenceDiagram
    participant H as Home and compositor
    participant G as Native GPU service
    participant B as Bedrock
    participant L as Linux USB HID
    H->>G: Configure surface and request tick
    H->>H: Apply the first scene
    B->>L: Open new input devices during locked scan
    G->>G: Finish configuration
    L-->>B: Return after polling starts and queues drain
    H->>H: Consume tick and sync resources
    H->>G: First resource upload
```

In `bedrock/input.c`, `input_readable` takes the Bedrock lock around
`scan`. Each `look` opens an event node synchronously. In this kernel's
`drivers/hid/usbhid/hid-core.c`, `usbhid_open` normally sleeps 50 ms
after starting interrupt polling to drain queued reports. Four KeyMod
HID opens can hold up unrelated work. Pi OS sysfs showed four HID
interfaces for the five event nodes. System Control and Consumer
Control share the fourth interface.

To isolate this, append `usbhid.quirks=0x1a86:0xfe00:0x400` only to
the one-shot Garden command line for the treatment. This selects
`HID_QUIRK_ALWAYS_POLL` for the observed USB ID. Linux starts polling
at device startup and skips that open-time wait. It changes the
device's power and report handling. No change to the shipped policy.

## Aligned trace

Use a private installed store and the [first presentation
procedure](pi5-first-frame.md). Buffer Home and compositor
`cpuTicks` markers until the second frame. Pair a service read of
`cntvct_el0` with bracketing `CLOCK_MONOTONIC` reads to align them
with the native call trace. Both pairs spanned 18 ns at 54 MHz.
Times in ms relative to the end of the native configure call.
One boot per column, same kernel, initramfs and store.

| Marker | Default | Early USB polling |
|---|---:|---:|
| Home finished first draw and carry | −353.03 | −364.32 |
| Compositor updated local scene | −238.28 | −249.90 |
| Compositor took first tick | 222.73 | 0.29 |
| Next Dawn wire call | 222.87 | 0.40 |
| Start composition | 229.07 | 6.78 |

From the end of the enclosing wire request the gaps were 222.84
and 0.36 ms. The markers time tick consumption, not its emission.
The control UART reported the first four KeyMod nodes at 1.917,
1.972, 2.028 and 2.084 s after Linux. The interval matches the
driver waits. Neither the scan lock duration nor individual opens
were timed directly.

## Reverse the order without probes

Use one-shot boots from Raspberry Pi OS. For the second pair build
48c7fbb73 with the normal Home and service in a new private profile.
Use the same binaries in both boots of each pair. UART seconds from
the Pi OS restart message, except the last column.

| Service | USB polling | Touch retry | Linux | Home log | KMS 1 | KMS 2 | Linux to KMS 1 |
|---|---|---|---:|---:|---:|---:|---:|
| Traced | Default | Yes | 7.111 | 8.744 | 9.893 | 10.051 | 2.782 |
| Traced | Early | Yes | 7.129 | 8.750 | 9.690 | 9.846 | 2.561 |
| Normal | Early | No | 7.209 | 8.744 | 9.699 | 9.816 | 2.490 |
| Normal | Default | Yes | 7.120 | 8.701 | 9.860 | 9.976 | 2.740 |

Linux to first flip fell by 221 ms on the traced pair and 250 ms
on the normal pair. Only the latter differed in touch retries.
Home log to first flip fell by 204 ms on that pair. The first flip
may be a clear. These are individual reboot samples, with no optical
or cold power-on measurement.

On all four boots Goodix and all five KeyMod nodes registered.
After the paired Ethernet link came up, capture Home, send Alt-Space,
capture Skyview, send Escape and capture Home again. Each PNG matched
its counterpart on all four boots byte for byte. Physical touch, KVM
reports and stale keys at enumeration were not exercised. An early
polling quirk for one USB ID cannot address other devices whose open
can sleep under the same lock.
