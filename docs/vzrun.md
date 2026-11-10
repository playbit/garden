# vzrun's own devices: the display and input through custom virtio

Status: done 2026-11-08; the three steps' notes are in section 5.
The problem it solves is docs/m4.md decision 17: the window of a
Linux guest under Virtualization.framework shows 30 frames a second
whatever the guest does, on a screen that does 120. The way past it is
the framework's `VZCustomVirtioDevice` of macOS 27 (docs/m4.md 9, the
note under decision 17): `vzrun` implements the virtio-gpu device the
guest already drives, and shows the frames itself on a Metal layer at
the screen's rate. Since the framework's view is then gone, `vzrun`
carries the input too, over a port of the console device the guest
already has, which is lighter than the USB stack of docs/m5.md and the
same records to `sv`.

## Goal

The guest's frames reach the Mac's screen at the screen's rate, 120 on
a ProMotion display, 60 elsewhere, and the keyboard and pointer reach
the guest as before. Nothing in `sv` or a cell changes: the kernel's
virtio-gpu driver talks to a device that answers the same commands, and
`sv` reads the same records from a console port instead of USB devices.
`vzrun` grows from a runner into the Mac's half of two devices, in the
same Swift file, with no new dependency.

## Scope

- **Mac only, macOS 27 and later.** `vzrun` refuses with a message on
  an older macOS, where the custom device API does not exist; the
  framework's own graphics device and view are not kept as a fallback,
  since nothing is released and the development machine runs 27.
- **virtio-gpu, 2D only**: the commands the kernel's driver sends for
  dumb buffers. No virgl, no blobs, no capsets. One scanout, one mode,
  with an EDID that names the window's refresh rate, so that the
  driver's vblank timer runs at the screen's rate.
- **Input over a console port**: the Mac's events as evdev-shaped
  records on a port of a virtio console device, the same records
  docs/m5.md 2 made from USB; the Mac's key codes map to the kernel's
  `KEY_*` in a table in `vzrun`. Section 2 says why not virtio-input.
- **The window** is `vzrun`'s: an `NSWindow` with one view that owns a
  `CAMetalLayer`, takes the events, and presents on a
  `CAMetalDisplayLink`.
- **Out:** several scanouts, resizing the guest's display with the
  window, a hardware cursor plane (the compositor draws its cursor), the
  clipboard, audio, the Pi (whose display and USB are real), the
  framework's save and restore of the VM.

## 1) The display device

```mermaid
sequenceDiagram
  participant K as kernel: virtio_gpu
  participant D as vzrun: the device, on its queue
  participant V as vzrun: the view, on the main thread
  K->>D: GET_DISPLAY_INFO
  D-->>K: 1280 x 800, enabled
  K->>D: GET_EDID
  D-->>K: an EDID with one detailed timing at the screen's rate
  K->>D: RESOURCE_CREATE_2D, RESOURCE_ATTACH_BACKING (the dumb buffer's pages)
  K->>D: SET_SCANOUT
  loop every frame
    K->>D: TRANSFER_TO_HOST_2D (the damage), RESOURCE_FLUSH, fenced
    D->>D: copy the pages into the resource's pixels, respond at once
    D->>V: the flush copied into a frame slot
    V->>V: at the display link's next tick: blit the slot into the drawable, present
  end
```

- **What the driver expects.** The virtio-gpu driver of Linux 7.3 with
  dumb buffers: `GET_DISPLAY_INFO` for the scanout's rectangle,
  `GET_EDID` when the device offers `VIRTIO_GPU_F_EDID`,
  `RESOURCE_CREATE_2D` with a format of `B8G8R8X8` and the mode's size,
  `RESOURCE_ATTACH_BACKING` with the buffer's pages as guest physical
  entries, `SET_SCANOUT` once per flip to a new resource,
  `TRANSFER_TO_HOST_2D` of the damaged rectangle and `RESOURCE_FLUSH`
  of it, the flush fenced; `RESOURCE_UNREF` and `RESOURCE_DETACH_BACKING`
  when a buffer goes; `UPDATE_CURSOR` and `MOVE_CURSOR` on the cursor
  queue, which the device takes and ignores. Every command gets a
  response with its fence when it asked for one; an unknown command gets
  `ERR_UNSPEC`, which the driver reports and lives with. The structs are
  the kernel's `virtio_gpu.h`, mirrored in `vzrun` as `drm_abi.h` mirrors
  DRM in `sv`.
- **The device** is a `VZCustomVirtioDeviceConfiguration` with device
  id 16, PCI class 3 and subclass 0x80, two queues, the EDID feature
  offered, and a device-specific configuration of 20 bytes, the kernel's
  `struct virtio_gpu_config` with one scanout and no capsets. Its delegate runs on a serial queue of its own: on
  `DRIVER_OK` it takes the two queues; on a control-queue notification
  it reads elements until there are none, each a command header peeked
  for its type, the rest read once into a struct, and a response written
  into the element's write buffers before it goes back.
- **Resources** are a table of `VZGPU_RESOURCES_MAX` entries: id,
  width, height, the backing entries (at most `VZGPU_BACKING_MAX`,
  guest physical address and length each), and a host buffer of the
  resource's pixels. A transfer copies the rectangle from the backing
  pages, each found through `guestMemoryMappingAtPhysicalAddress`, into
  the host buffer; a flush of the scanout resource copies the host
  buffer into a frame slot, a Metal buffer the CPU and the GPU share.
  Nothing else copies on the CPU.
- **Presentation.** The view's `CAMetalDisplayLink` ticks at the
  screen's rate on the main thread; at each tick, if a flush came since
  the last, the view takes its slot and a command buffer blits it into
  the tick's drawable and presents it; the slot is free again when the
  blit is done. There are `VZGPU_FRAME_SLOTS`, four: three can be in
  flight behind the layer's three drawables, and the fourth takes the
  next flush; a flush before the view's tick replaces the one waiting,
  so the view shows the newest. A tick with nothing new presents
  nothing. The device's queue and the main thread share the slots'
  states under one lock, held for the copy.
- **The rate.** The EDID's one detailed timing is the window's size at
  the screen's `maximumFramesPerSecond`, so that the driver's vblank
  timer, and so the cell's frame events, run at 120 Hz on a ProMotion
  screen; `vzrun` tells `sv` nothing, since `sv` reads the mode from the
  driver as it does now. A machine whose screen does 60 gets 60.

## 2) The input port

- **Not virtio-input.** The virtio-input driver asks its device
  questions by writing a selector into the configuration space and
  reading the answer back, and the framework's custom device API tells
  a device of its queues and its life cycle and nothing of writes to
  its configuration (`VZCustomVirtioDeviceDelegate`, macOS 27 SDK). So
  the Mac's events travel on what the guest already has: a port of a
  virtio console device, which `vzrun` writes and `sv` reads as
  `/dev/vport<device>p<port>`, no driver of ours on either side.
- **The records** are evdev's shape without its time, 8 bytes each,
  `type`, `code`, `value` as `<linux/input.h>` numbers it: `EV_ABS`
  `ABS_X` and `ABS_Y` in 0 to 32767, `EV_KEY` for `BTN_LEFT`, `_RIGHT`,
  `_MIDDLE` and the `KEY_*` codes, `EV_REL` `REL_WHEEL` and `REL_HWHEEL`
  in steps, each report ended by `EV_SYN`. `sv/input.c` reads the port
  as it reads an event device, through the same conversion to
  `struct sys_input`, with the pointer's axes scaled from that range as
  the USB pointer's were; the port is found by its node at boot, so the
  look for devices ends at once.
- **The view's events.** `mouseMoved`, `mouseDragged` and the button
  events give the pointer in the view's points, flipped and scaled to
  the axis; `scrollWheel` gives steps, a line per step, in the kernel's
  sense; `keyDown`, `keyUp` and `flagsChanged` give the Mac's virtual
  key codes, mapped by a table of the US layout's keys to `KEY_*`, the
  modifiers from `flagsChanged`. A key the table lacks is dropped and
  counted. Key repeat is the guest's: the Mac's repeats are ignored.
- **The kernel.** `linux/garden.config` loses USB, xHCI, HID and sysfs,
  which only USB needed; the console device and evdev stay. The boot
  sheds what docs/measurements.md M5 step 1 measured.

## 3) The window and the runner

- `vzrun display=<W>x<H>` makes the window, the view, the display link,
  the display device and the input port, and attaches no framework
  graphics, keyboard or pointing device; without `display=` nothing of this exists and
  `sv` runs the memory display, as now. The VM's configuration keeps
  everything else.
- `vzrun` is built as an app bundle, `_build/vzrun.app`, with
  `_build/vzrun` a link to its binary, so that `garden boot` can launch
  it through LaunchServices with `open`: since macOS 14 a process may
  bring itself to the front only when the user launched it or the
  application in front yields, and `open` counts as the user, where a
  `vzrun` spawned by `garden` was refused and its window stayed behind.
  `background=1` shows the window without activating the application
  (`orderFront`, behind the one that has the keyboard, in the Dock to
  bring forward), which `garden boot background=1` pairs with `open -g`;
  `pid=<file>` writes the process id first thing, since `vzrun` is then
  launchd's child and not `garden`'s. Without `display=` there is no
  window and `vzrun` is not in the Dock (`.accessory`).
- `incognito=1` with `disk=` attaches an APFS clone of the image in its
  place, made with `clonefile` as `<image>.<pid>` beside it (135 to
  231 µs for the 17 GB sparse store, no block copied) and unlinked once
  the VM has started and holds it open; not before, since the start
  checks the path. The run's writes go to blocks of the clone's own,
  the image keeps every one of its, and the clone is gone with `vzrun`
  however it ends; only a `vzrun` killed in the few hundred
  milliseconds before its start completes leaves `<image>.<pid>`
  behind, to remove by hand. `garden boot incognito=1` and `run.sh
  incognito=1` pass it (docs/m6.md 7).
- The view is one `NSView` subclass with a `CAMetalLayer`, first
  responder, accepting mouse moved events, with a tracking area over
  itself; its `drawRect` draws nothing. The window's title and placing
  are as now.
- The device queues are serial dispatch queues of their own, so that a
  flush's copy never waits for the main thread and the main thread's
  present never waits for a command.

## 4) Acceptance

1. `./run.sh compositor=0 display=1 _build/apps/framebuffer.bin`: the
   window shows the discs, the cell's frame interval is the screen's
   period (8,333 µs on a 120 Hz screen), and `vzrun`'s last line counts
   as many presents as the cell's frames, at that rate.
2. `sv`'s boot lines name the input port; moving
   the mouse, clicking, scrolling and typing over the window do in
   `apps/clicker`, `apps/typer` and `apps/list` what their scripts do.
3. The kernel's image is smaller than M5 step 1's by what USB cost, and
   `Run /init` is earlier; the numbers in docs/measurements.md.
4. Every headless run is as it was: the memory display, the scripts,
   the hashes.
5. The frames of `apps/slide` on the device hash as on the memory
   display, which they did not in M4 step 2 either when the mode
   differed; with `display=1280x800` and a 60 Hz screen they do.

## 5) Order of work

1. The input port: the view with its events over the framework's
   view, which stays for the frames with the framework's graphics
   device; the console port and its records; `sv` reading the port; USB
   out of the kernel. Observable: `sv: input: vport1p0: the Mac's
   keyboard and pointer` and the clicker by hand. Done 2026-11-07:
   `vzrun` makes a second virtio console device with one port,
   "garden-input", on a pipe it writes; `EventView`, over the
   framework's view, turns the Mac's events into the records of section
   2, a US table of 86 keys among them; `sv/input.c` looks for the port
   at `/dev/vport<n>p0`, where n is the virtio device's index among
   every virtio device (the fifth here: the serial console, the block
   device, the share, the entropy and the graphics device come first),
   skipping the serial console's own port, which the kernel refuses to
   open that way; `sv: input: vport5p0: the Mac's keyboard and pointer,
   over the console port`. The kernel lost USB, xHCI, HID and sysfs:
   4,651,016 bytes from 5,122,056. One thing found on the way: a Swift
   `var` at the top level is initialized where it is written, so one
   declared after its first assignment is nil again; it moved up. The
   hand's path was not seen by the agent, only built; the first person
   to run `apps/clicker` with `display=1` sees it.
2. The display device: the two queues, the commands, the resources, the
   copy; the frames shown through the Metal layer at the display link's
   rate, the EDID at the screen's rate; the framework's graphics device
   and view gone. Observable: acceptance 1 and 5. Done 2026-11-07:
   `tools/vzrun/gpu.swift` is the device, `tools/vzrun/main.swift` the
   runner, the window and the view (the Makefile compiles the directory).
   The kernel's driver finds it, `-virgl +edid`, one scanout, and runs
   its vblank timer at the EDID's rate: `sv: display: 1280x800 at 120
   Hz`, `apps/framebuffer`'s 300 frames 8,333 µs apart every one, 301
   transfers and flushes and no bad command on `vzrun`'s last line
   (docs/measurements.md). What the agent could not see: the Mac's
   screen was locked during every run (the frontmost process was
   `loginwindow`), so the window server showed no window of any
   process; the presented drawables were never displayed and the
   display link stopped ticking once the layer's three were out, which
   a plain Metal window outside `vzrun` reproduced. With the layer not
   shown the device keeps replacing the waiting slot, nothing piles up,
   and the run ends as it should. The first run on an unlocked screen
   shows whether the presents come at the screen's rate; the
   `CAMetalDisplayLink` ticks at 60 while the screen is locked, which
   says nothing about the unlocked rate.
3. The measurements and the docs: the probe's count, the boot, the
   numbers of docs/measurements.md; AGENTS.md section 4; docs/m4.md
   decision 17 closed. Done 2026-11-08: the count came from a run by
   hand on the unlocked Mac, since the agent's screen was locked: 300
   presented of 324 ticks at 120 Hz, 119.3 a second over 2.5 s, 0
   dropped, every frame the cell presented on the screen
   (docs/measurements.md, vzrun step 3); the boot and the headless
   numbers are in step 2's entry; AGENTS.md section 4 and decision 17
   say so. Acceptance 1, 3 and 4 are measured; 2 waits for a hand on the
   window and 5 for a 60 Hz screen.

Each step builds and runs `apps/hello` and the scripted apps. The device
code reads what the guest wrote: every length is checked against the
element's and the table's, every address goes through the framework's
mapping, and a command that does not fit is an error response, not a
crash of the runner.

## 6) Decisions

Proposed 2026-11-07:

1. **`vzrun` is the device model**, not `sv`: the Mac's side of the
   devices lives on the Mac. `sv` keeps driving the kernel's drivers and
   does not know whose device it is.
2. **One device of our own, and a port, and no framework view.** Input
   had to move once the view went; virtio-input would have been the
   natural device, but the custom device API cannot answer a
   configuration-space write, so the records ride a console port, which
   is smaller than USB and the same records to `sv`.
3. **A copy per frame**, from the guest's pages into the resource and
   from there into a buffer the GPU reads, which a blit puts in the
   drawable: under a millisecond of CPU at 1280 × 800, and what the
   driver's dumb buffers imply. Blobs and a shared region come if a 4K
   display asks.
4. **The screen's rate in the EDID.** The guest's vblank timer is the
   only clock the cells have, so it should be the screen's.
5. **macOS 27 only.** The API is new and the project is unreleased; a
   fallback to the framework's view would be code for a machine nobody
   has.

## 7) The GPU port and the ring's device (M7)

Added 2026-11-10 with docs/m7.md step A1; the design and the numbers
are there (section 3) and in cell/gpu.h.

- **`gpu=1`** attaches two things. Port 3 of the console device,
  `garden-gpu`, which `vzrun` serves itself where the agent's and the
  peer's are bridged to sockets. And a second custom virtio device,
  device id 62, which no driver in Linux claims: the guest's virtio
  core lists it and nothing binds. It exists for one call,
  `guestMemoryMapping(atPhysicalAddress:length:)`.
- **The ring.** `sv` writes a `struct gpu_setup` as the port's first
  bytes: the guest-physical addresses of three 2 MiB pieces of its own
  memory. `vzrun` maps each through the device and keeps the mappings,
  writes its hello into the first, and knocks.
- **In C.** tools/vzrun/gpuring.c serves the ring, with a bridging
  header for Swift: the ring's indices are read and written with the
  same atomic operations on both sides, from the same header. It is
  `vzrun`'s first file that is not Swift, compiled with the Command
  Line Tools' clang.
- **The cell is the untrusted side.** A frame or an index of the cell's
  that is not one closes the ring: `vzrun` prints a line, writes the
  reason into the hello's `closed`, puts a last `GPU_GONE` if there is
  room for it then, and reads nothing further. The VM and the other cells go
  on.
- **A guest that never asks.** With `gpu=1` and no `gpu=<cell>` on
  `sv`'s line no setup record comes, and the thread waits in its read
  until `vzrun` ends.

## 8) Dawn (M7)

Added 2026-11-10 with docs/m7.md step A1, its second part; the design
and the numbers are there (section 2).

- **`vzrun` links Dawn**, the WebGPU implementation: two static
  libraries from a package the `Makefile` fetches by the address and
  SHA-256 in `deps/dawn/package`, with the system's libc++ and the
  frameworks Metal, QuartzCore, IOSurface, IOKit, Foundation and Cocoa.
  It is the one third-party code in the repository's programs
  (docs/project.md decision 10), and it is here because the Mac's GPU
  is: Dawn will own the Metal layer of the window.
- **Two C++ files**, tools/vzrun/dawn.cc and dawn_selftest.cc, since
  Dawn's wire server is a C++ class. Two, because Dawn native's C++
  header and its wire client's define the same names. Swift imports
  them, and gpuring.c, through tools/vzrun/bridge.h.
- **The self-test.** `dawntest=metal` or `dawntest=null` runs, before
  the VM starts, Dawn's wire server over a native instance on that
  backend, driven through bytes by Dawn's own wire client: an adapter
  and a device, a WGSL compute shader, a million numbers squared and
  read back. On Metal every number is checked; the Null backend keeps
  no contents, so there the test is that every answer came and the
  device reported no error. An error the device reports fails the test
  on either. The server makes no spontaneous callbacks: Dawn completes
  its events when the test asks it to, and everything runs on one
  thread. `dawntrace=<file>` writes the client's bytes, each flush after
  its length: the reference for a client of our own. It needs
  `dawntest=`, and a file that cannot be written fails the test.
- **Not yet:** the ring is not served from Dawn. A stream that opens is
  still answered `GPU_GONE_NO_SERVICE`.
