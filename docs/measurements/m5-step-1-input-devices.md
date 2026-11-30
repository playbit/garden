# 2026-11-07, M5 step 1, the input devices

The Mac's keyboard and pointer reach the guest as USB HID devices on an
xHCI controller (docs/m5.md 2); the kernel gains USB, HID, evdev and
sysfs, and `sv` looks for `/dev/input/event*` from a timer until it has
a keyboard and a pointer.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups).

| Measure | Result |
|---|---|
| the kernel's image | 5,122,056 bytes, from 4,585,480: 537 KB for USB, HID, evdev and sysfs (558 options, 499 of them y) |
| the kernel's `Run /init` with the window | 57.7 and 65.4 ms, against 47.9 and 47.3 without: about 10 ms of xHCI probing before init; the controller and hubs registered at 64 to 72 ms |
| the devices | `usb 1-1: new full-speed USB device` at 324 ms, the keyboard an input device at 470 ms; the pointer's at 593 and 738 ms: enumeration is after init, which is why `sv` looks again |
| `sv`'s looks | every 100 ms, both found by the eighth; a headless run does not look |
| `apps/hello` | 31,210 ns per sync round trip, 33 ns per batched op on the kernel with USB (M4 step 8: 30,679 and 33; 29,199 and 31 after the rebase, the same day) |
