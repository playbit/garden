# 2026-12-27, choosing an earlier desktop on the Pi

G4 source selection and M7 startup. Does a physical choice made before
launching the desktop use the existing verified return path?

## Host control

M5 Max MacBook Pro, macOS 27.2, 16 KiB pages. Apple Virtualization
guest with Garden Linux 7.3.3, 4 KiB pages and native EL0 cells,
no nesting. One run of `background=1 ./run.sh incognito=1 _build/tests/hello.bin`
per build, starting from 2c3a90a41. Both exited 0. One million NOPs
per mode measured 1,545 ns synchronous and 8 ns batched before and
1,563 ns and 9 ns after. A single pair under concurrent build load
does not establish a speed change.

A local harness exercised the evdev report parser and menu with
ASan and UBSan. Check each row, an out-of-row drag, another finger,
a stale report, contacts still down, the space between buttons, lost
synchronization, no input and a replacement contact. Only a fresh
single contact down and up in the same row requested a change.

The 2 GiB live staging run exhausted Source's compiler allocation
on the initial build. With 4 GiB, the test exercised a refused
return with a missing executable, an interrupted selection and a
successful offline return. The prepared candidate, personal source
and later draft survived. These checks exercise the owner in a VM.
They do not measure the physical gesture.
