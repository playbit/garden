# vzrun's own devices: the display and input through custom virtio

Status: specification, 2026-11-07, first version, for discussion before
step 1. The problem it solves is docs/m4.md decision 17: the window of a
Linux guest under Virtualization.framework shows 30 frames a second
whatever the guest does, on a screen that does 120. The way past it is
the framework's `VZCustomVirtioDevice` of macOS 27 (docs/m4.md 9, the
note under decision 17): `vzrun` implements the virtio-gpu device the
guest already drives, and shows the frames itself on a Metal layer at
the screen's rate. Since the framework's view is then gone, `vzrun`
implements the input devices too, as virtio-input, which is lighter
than the USB stack of docs/m5.md and the same evdev to `sv`.

## Goal

The guest's frames reach the Mac's screen at the screen's rate, 120 on
a ProMotion display, 60 elsewhere, and the keyboard and pointer reach
the guest as before. Nothing in `sv` or a cell changes: the kernel's
virtio-gpu driver talks to a device that answers the same commands, and
evdev names a virtio keyboard and a virtio pointer instead of USB ones.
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
- **virtio-input**: a keyboard and a tablet, the absolute pointer, the
  same records as docs/m5.md 2 made from USB. The Mac's key codes map
  to the kernel's `KEY_*` in a table in `vzrun`.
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
    D->>V: the frame is new
    V->>V: at the display link's next tick: into the drawable, present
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
  offered, and a device-specific configuration of 16 bytes, one scanout
  and no capsets. Its delegate runs on a serial queue of its own: on
  `DRIVER_OK` it takes the two queues; on a control-queue notification
  it reads elements until there are none, each a command header peeked
  for its type, the rest read once into a struct, and a response written
  into the element's write buffers before it goes back.
- **Resources** are a table of `VZGPU_RESOURCES_MAX` entries: id,
  width, height, the backing entries (at most `VZGPU_BACKING_MAX`,
  guest physical address and length each), and a host buffer of the
  resource's pixels. A transfer copies the rectangle from the backing
  pages, each found through `guestMemoryMappingAtPhysicalAddress`, into
  the host buffer; a flush of the scanout resource marks the frame new.
  Nothing else copies.
- **Presentation.** The view's `CAMetalDisplayLink` ticks at the
  screen's rate on the main thread; at each tick, if the frame is new,
  the scanout's pixels go into the next drawable's texture with
  `replaceRegion` and the drawable is presented. A frame that is not new
  presents nothing. The device's queue and the main thread share the
  frame under one lock, held for the copy.
- **The rate.** The EDID's one detailed timing is the window's size at
  the screen's `maximumFramesPerSecond`, so that the driver's vblank
  timer, and so the cell's frame events, run at 120 Hz on a ProMotion
  screen; `vzrun` tells `sv` nothing, since `sv` reads the mode from the
  driver as it does now. A machine whose screen does 60 gets 60.

## 2) The input devices

- **Two devices**, each a `VZCustomVirtioDeviceConfiguration` with
  device id 18, PCI class 9 and subclass 0x80, two queues (events,
  status), and the virtio-input configuration: the device answers the
  driver's selection of `ID_NAME`, `ID_DEVIDS`, `EV_BITS` per event type
  and `ABS_INFO` per axis through the device-specific configuration,
  which the driver reads and writes through the configuration space as
  the specification says, `vzrun` updating it with
  `updateDeviceSpecificConfiguration` when the selection changes. The
  keyboard offers `EV_KEY` for the codes the table maps and `EV_REP`;
  the pointer `EV_KEY` for three buttons, `EV_REL` for two wheels, and
  `EV_ABS` for x and y in 0 to 32767, which is what the USB pointer
  reported and `sv` scales.
- **Events.** The driver fills the event queue with 8-byte buffers; the
  view's events become `virtio_input_event` records (type, code, value)
  and a `SYN_REPORT`, each written into the next element, which goes
  back to the guest: the framework raises the interrupt. No element
  available means the driver is not ready or is behind: the event is
  dropped and counted, said at exit.
- **The view's events.** `mouseMoved`, `mouseDragged` and the button
  events give the pointer in the view's points, scaled to the axis;
  `scrollWheel` gives steps, a line per step, inverted to the kernel's
  sense; `keyDown`, `keyUp` and `flagsChanged` give the Mac's virtual
  key codes, mapped by a table of the US layout's keys to `KEY_*`, with
  the modifiers from `flagsChanged`. A key the table lacks is dropped
  and counted. Key repeat is the guest's: the Mac's repeats are ignored.
- **The kernel.** `linux/garden.config` gains `CONFIG_VIRTIO_INPUT` and
  loses USB, xHCI, HID and sysfs, which only USB needed; evdev stays.
  The boot sheds what docs/measurements.md M5 step 1 measured.

## 3) The window and the runner

- `vzrun display=<W>x<H>` makes the window, the view, the display link
  and the three devices, and attaches no framework graphics, keyboard
  or pointing device; without `display=` nothing of this exists and
  `sv` runs the memory display, as now. The VM's configuration keeps
  everything else.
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
   period (8,333 µs on a 120 Hz screen), and a probe of the view's layer
   as docs/measurements.md M4 step 3 did shows the drawable presented
   at that rate.
2. `sv`'s boot lines name a virtio keyboard and a virtio pointer; moving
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

1. The input devices: the view with its events, the two virtio-input
   devices, the kernel's option, USB removed; the framework's graphics
   device and view stay for the frames, the custom view over the
   framework's for the events. Observable: `sv: input: event0: Garden
   keyboard, a keyboard` and the clicker by hand.
2. The display device: the two queues, the commands, the resources, the
   copy; the frames shown through the Metal layer at the display link's
   rate, the EDID at the screen's rate; the framework's graphics device
   and view gone. Observable: acceptance 1 and 5.
3. The measurements and the docs: the probe's count, the boot, the
   numbers of docs/measurements.md; AGENTS.md section 4; docs/m4.md
   decision 17 closed.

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
2. **Two devices, our own, and no framework view.** Input had to move
   once the view went; virtio-input is smaller than USB and the same
   evdev to `sv`.
3. **A copy per frame**, from the guest's pages into the resource and
   from there into the drawable: under a millisecond at 1280 × 800, and
   what the driver's dumb buffers imply. Blobs and a shared region come
   if a 4K display asks.
4. **The screen's rate in the EDID.** The guest's vblank timer is the
   only clock the cells have, so it should be the screen's.
5. **macOS 27 only.** The API is new and the project is unreleased; a
   fallback to the framework's view would be code for a machine nobody
   has.
