# vzrun's own devices: the display and input through custom virtio

Status: built; acceptance 1, 3 and 4 of section 4 are met, 2 waits for a
hand on the window and 5 for a 60 Hz screen. Sections 7 and 8 are M7's,
which is being built (docs/m7.md). The problem it solves is docs/m4.md
decision 17: the window of a Linux guest under Virtualization.framework
shows 30 frames a second whatever the guest does, on a screen that does
120. The way past it is the framework's `VZCustomVirtioDevice` of macOS
27: `vzrun` implements the virtio-gpu device the guest already drives,
and shows the frames itself on a Metal layer at the screen's rate. Since
the framework's view is then gone, `vzrun` carries the input too, over a
port of the console device the guest already has, which is lighter than
the USB stack of docs/m5.md and the same records to `sv`.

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
- **The window** is `vzrun`'s: an `NSWindow` with a view that owns a
  `CAMetalLayer` and presents on a `CAMetalDisplayLink`, and one over it
  that takes the events.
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
- **The rate.** The EDID's one detailed timing is the display's size at
  the screen's `maximumFramesPerSecond`, so that the driver's vblank
  timer, and so the cell's frame events, run at 120 Hz on a ProMotion
  screen; `vzrun` tells `sv` nothing, since `sv` reads the mode from the
  driver. A machine whose screen does 60 gets 60.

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
  a USB pointer's are; the port is found by its node at boot, so the
  look for devices ends at once.
- **The view's events.** `mouseMoved`, `mouseDragged` and the button
  events give the pointer in the view's points, flipped and scaled to
  the axis. `isMouseCoalescingEnabled` is off, so that AppKit does not
  put together moves that wait while the main thread is busy: a guest
  that draws the pointer shows it only as often as it is told. With it
  off the reports came at the screen's rate, 117 to 120 a second with
  the pointer posted at 250; a run with it on was not counted. The
  run's end says how many reports of the pointer
  there were, how many in their busiest second, the same of those
  with a button held, and how often the Mac's pointer was hidden;
  `scrollWheel` gives steps, a line per step, in the kernel's
  sense; `keyDown`, `keyUp` and `flagsChanged` give the Mac's virtual
  key codes, mapped by a table of the US layout's keys to `KEY_*`, the
  modifiers from `flagsChanged`, and from a press's own flags where
  they differ, then as the left key. A key the table lacks is dropped and
  counted. The Mac's repeats are ignored, and nothing in the guest
  repeats a key that comes through the port.
  The view keeps what the guest has down, the keys and for each
  modifier the key that was said for it, the left one or the right. A
  press is always sent, and a release only for one of those. When the
  window loses the keyboard, to another window or another application,
  the releases of what is held go there and not to the view, so the
  view sends them itself, at once: a Command held for Command-Tab
  would stay down in the guest otherwise. Caps Lock stays as it is. A
  modifier still held when the window has the keyboard again is up for
  the guest until the modifiers next change or a key is pressed, and
  is then said down first: a press brings the guest's modifiers to the
  event's own before it is sent. One release AppKit withholds: its
  application object does not send a window the release of a key
  while Command is held. `vzrun`'s application is a subclass that
  sends it (`Application.sendEvent`), so the key of a Command chord
  goes up for the guest when the hand lets it go.
- **The kernel.** `linux/garden.config` has no USB, xHCI, HID or sysfs,
  which only USB needs; the console device and evdev stay. The boot
  sheds what docs/measurements/m5-step-1-input-devices.md measured.

## 3) The window and the runner

- `vzrun display=<W>x<H>` makes the window, the view, the display link,
  the display device and the input port, and attaches no framework
  graphics, keyboard or pointing device; without `display=` nothing of
  this exists and `sv` runs the memory display. The VM's configuration
  keeps everything else.
- `vzrun` is built as an app bundle, `_build/vzrun.app`, with
  `_build/vzrun` a link to its binary, so that `garden boot` can launch
  it through LaunchServices with `open`: since macOS 14 a process may
  bring itself to the front only when the user launched it or the
  application in front yields, and `open` counts as the user, where a
  `vzrun` spawned by `garden` is refused and its window stays behind.
  `background=1` shows the window without activating the application
  (`orderFront`, behind the one that has the keyboard, in the Dock to
  bring forward), which `run.sh` passes and `garden boot background=1`
  pairs with `open -g`. Not asking for activation is not enough when
  `vzrun` is started by fork and exec, as `run.sh` starts it: macOS
  activates a program that the application in front started, in most
  runs and not in all, and an accessory as well as a regular one. So
  with `background=1` the application launches with the policy
  `.prohibited`, which is not activated, becomes a regular one when it
  has finished launching (`didFinishLaunchingNotification`; at the run
  loop's first turn is too soon, and it is activated), and shows its
  window a turn after that. A window ordered in sooner was not on the
  screen afterwards in most runs, for a reason that was not found; if
  it is not on the screen after this either, `vzrun` says so.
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
  milliseconds before its start completes, or with `fullscreen=1`
  while it waits for the window to be fullscreen, leaves
  `<image>.<pid>` behind, to remove by hand. `garden boot incognito=1` and `run.sh
  incognito=1` pass it (docs/m6.md 7).
- The window's content is a `ContentView` with two `NSView`
  subclasses in it: `FrameView`, which owns the `CAMetalLayer` and its
  display link, and over it `EventView`, first responder, with a
  tracking area over itself, which draws nothing. The window is titled
  "Garden" and placed at 40, 40.
- **Fullscreen.** The window can be made fullscreen
  (`.fullScreenPrimary`): by its green button, and by the one item of
  the application's menu, "Enter Full Screen", which is there so that
  the system's shortcuts, Control-Command-F and Globe-F, are the
  item's. Without it they are keys for the guest, as every other key
  is. The fullscreen window is the screen's size, less a MacBook's
  strip beside its camera, and leaving fullscreen gives the window its
  size and place back. For that the window is resizable: one that
  cannot be resized is fullscreen at its own size in the middle of a
  black screen, its frames composited as a window's are, and one whose
  delegate answers the screen's size instead keeps that size when
  fullscreen is left. Resized by hand, to no less than 64 points a
  side, the window scales the picture as fullscreen does.
- **The guest's display is scaled and the guest is told nothing.**
  The display and its drawables keep their size. `ContentView` keeps
  the frames' view over the largest rectangle of the display's shape
  that fits in the window, in its middle, and the
  window's black shows beside it: nothing in the window as it is
  made, the display's size in points, and fullscreen on a 14-inch
  MacBook 2 points above and below, the window 1512 by 949 points for
  a display of 1280 by 800. The frames' layer scales its
  drawables to its view with Core Animation's filter, as it does in
  a window on a screen of two pixels a point.
- **The surface is the window's size and its stream is told.** The
  surface's view (section 8) is over all of the window, whatever its
  shape, and the surface is that view's size in the pixels of the
  screen the window is on (`SurfaceView.pixels`): its size in points
  times the window's backing scale, which is also told, as the
  screen's pixels to a point, 1 or 2 on a Mac. The layer shows a
  drawable of that size as it is and scales one of any other size to
  the view, so the stream chooses how many pixels it fills
  (`struct gpu_surface` in cell/gpu.h). The view sets its layer's
  `contentsScale` to the window's scale, which AppKit leaves at 1 for
  a layer the view makes itself: at 1 Core Animation takes a drawable
  of the surface's size for a picture of twice the view's size, scaled
  to half, which comes to the same pixels and lost more ticks on a
  Studio Display (docs/measurements/m7-b1-tick-drawable.md). When the size or the scale
  changes, by a resize, fullscreen or a move to a screen of another
  scale (`setFrameSize`, `viewDidChangeBackingProperties`), and has
  stayed for a tenth of a second
  (`SurfaceView.settle`), the view stores both for a stream that takes
  the surface from then on and tells the ring (`gpuring_surface_news`),
  whose thread tells the stream that has the surface, which configures
  it anew (docs/m7.md 6; `GPU_SURFACE` in cell/gpu.h). Not at every
  size: a configure loses the frames on their way to the screen, and
  a window that is dragged would show little that is new. Until the stream's
  first frame of the new size, the layer scales what it has to the
  view, stretched where the shape changed.
- **The Mac's pointer is hidden over a surface a stream has.** The
  cell that draws on the surface draws its own pointer, in the frame of
  what it drags; the Mac's, which is some frames ahead, would show the
  lag beside it. It is hidden for the application (`NSCursor.hide`)
  whenever the pointer is reported from inside the view, and shown
  again when it leaves the view, when a button comes up outside it,
  when the window loses the keyboard and when the stream gives the
  surface up; and only while the window has the keyboard, so that a
  drag that goes on after the window lost it, or a right click in a
  window that is not in front, hides nothing. Over the guest's
  display, which has no stream, the Mac's pointer stays.
- **The events' view is over the picture that is shown**: the surface
  while a stream has it, and the guest's display otherwise. Its bounds
  are that picture's, so a pointer's record names the same place of the
  picture at any size; over the black beside the display the pointer's
  moves are not reported, and a drag that leaves the picture stays at
  its edge. `sv` scales the records to the Display's mode either way
  (section 2): for a stream on a surface of another size, they are
  that mode's pixels and not the surface's, which are the screen's
  (docs/m7.md 6).
- `fullscreen=1`, which `run.sh` passes, asks for fullscreen when the
  application's run loop first turns and starts the VM when the window
  is fullscreen, so that all of a run is shown so. Not before the run
  loop: a window made fullscreen before the application has launched
  fills the screen all the same, and its surface's frames take a
  window's three refreshes to the glass for as long as it stays
  fullscreen (docs/measurements/m7-b1-fullscreen.md). macOS refuses
  while another fullscreen window is closing, as that of a run that
  has just ended: `vzrun` asks again half a second later, five times
  in all, and then ends with a message, as it does when the window is
  not fullscreen by the time a run may take. `vzrun` refuses it with
  `background=1`, and `garden boot` refuses it, having no caller for
  it. What fullscreen does to the surface's frames, one refresh to the
  glass in place of three and a tick in 50 to 600 without a frame, is
  docs/m7.md 6; the 2D display's frames were not measured fullscreen.
- The device queues are serial dispatch queues of their own, so that a
  flush's copy never waits for the main thread and the main thread's
  present never waits for a command.

## 4) Acceptance

1. `./run.sh compositor=0 display=1 _build/tests/framebuffer.bin`: the
   window shows the discs, the cell's frame interval is the screen's
   period (8,333 µs on a 120 Hz screen), and `vzrun`'s last line counts
   as many presents as the cell's frames, at that rate.
2. `sv`'s boot lines name the input port; moving
   the mouse, clicking, scrolling and typing over the window do in
   `tests/clicker`, `tests/typer` and `tests/list` what their scripts do.
3. The kernel's image is smaller than M5 step 1's by what USB cost, and
   `Run /init` is earlier; the numbers in docs/measurements/.
4. Every headless run is as it was: the memory display, the scripts,
   the hashes.
5. The frames of `tests/slide` on the device hash as on the memory
   display, which they did not in M4 step 2 either when the mode
   differed; with `display=1280x800` and a 60 Hz screen they do.

## 5) Order of work

The steps it was built in, which docs/measurements/ names by number.

1. The input port: the view with its events; the console port and its
   records; `sv` reading the port; USB out of the kernel. `vzrun` makes
   a second virtio console device with one port, "garden-input", on a
   pipe it writes; `EventView` turns the Mac's events into the records
   of section 2, a US table of 86 keys among them; `sv/input.c` looks
   for the port at `/dev/vport<n>p0`, where n is the virtio device's
   index among every virtio device, skipping the serial console's own
   port, which the kernel refuses to open that way. A Swift `var` at
   the top level is initialized where it is written, so one declared
   after its first assignment is nil again.
2. The display device: the two queues, the commands, the resources, the
   copy; the frames shown through the Metal layer at the display link's
   rate, the EDID at the screen's rate; the framework's graphics device
   and view gone. `tools/vzrun/gpu.swift` is the device,
   `tools/vzrun/main.swift` the runner, the window and the view (the
   Makefile compiles the directory). While the Mac's screen is locked
   the window server shows no window, the presented drawables are never
   displayed, and the display link ticks at 60 and stops once the
   layer's three drawables are out; the device keeps replacing the
   waiting slot, nothing piles up, and the run ends as it should.
3. The measurements and the docs: the probe's count, the boot, the
   numbers of docs/measurements/; AGENTS.md section 4. Acceptance 1,
   3 and 4.

The device code reads what the guest wrote: every length is checked
against the element's and the table's, every address goes through the
framework's mapping, and a command that does not fit is an error
response, not a crash of the runner.

## 6) Decisions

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

The design and the numbers are in docs/m7.md section 3 and in
cell/gpu.h.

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
- **Streams.** `GPU_OPEN`, `GPU_WIRE` and `GPU_CLOSE` name a stream, 1
  to 8, the `gpu` cell's number for a client. Each open stream has a
  wire server of Dawn's (section 8). What a `GPU_WIRE` frame holds is
  that server's to judge; when it refuses the bytes, `vzrun` prints a
  line, drops the server with every object it held and answers
  `GPU_GONE` with `GPU_GONE_WIRE`, and the other streams go on. A
  `GPU_WIRE` for a stream that is not open is answered `GPU_GONE` with
  `GPU_GONE_NO_STREAM`.
- **A guest that never asks.** With `gpu=1` and no `gpu=<cell>` on
  `sv`'s line no setup record comes, and the thread waits in its read
  until `vzrun` ends.

## 8) Dawn (M7)

The design and the numbers are in docs/m7.md section 2.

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
- **The self-test.** `dawntest=surface` runs, before the VM starts,
  Dawn's wire server over a native instance on Metal, driven through
  bytes by Dawn's own wire client: an adapter and a device, a surface
  made of a `CAMetalLayer` that is in no window, injected into the
  server and configured by the client, four frames of a moving gradient
  drawn and presented, and a row of a fifth read back and compared with
  the shader's arithmetic. An error the device reports fails the test.
  The server makes no spontaneous callbacks: Dawn completes its events
  when the test asks it to, and everything runs on one thread.
  `dawntrace=<file>` writes the client's bytes, each flush after its
  length. It needs `dawntest=surface`, and a file that cannot be
  written fails the test. The app language's `wgpu` (src/wgpu.g) does
  the rest of a client's work itself, and the self-test stays for what
  it does not do yet: its trace is the reference the library's calls
  of the surface will be checked against (docs/m7.md decision 21), and
  where `tests/gpugradient`'s bytes are from.
- **The streams' servers.** A wire server per open stream of the ring
  (section 7), over one native instance that is made when the first
  stream opens, on whatever backend the client's adapter request names;
  with `wgpu=null` beside `gpu=1`, on Dawn's Null backend whatever it
  names, which runs nothing and answers everything (docs/m7.md 6).
  tools/vzrun/gpuring.c calls dawn.cc for each frame, on the one thread
  that serves the ring, and runs Dawn's events after every frame and at
  every tick a stream asked for, which is when callbacks that are due
  are written back. An answer no frame brings, a map or a submit's
  completion, is looked for when Metal says work is done, and every
  millisecond while Dawn says work is under way (docs/m7.md 6): each
  submit and each work-done a server asks for is followed by a
  work-done of `vzrun`'s own on the same queue, which Dawn calls on
  Metal's completion thread, or at once on the ring's when the work was
  done already or the device is gone, and which only wakes the ring's
  thread through its pipe. Dawn makes no call of a server's back on another thread. The instance and the servers have no
  destructor that runs at exit: `vzrun` ends by `exit` on its main
  thread while the ring's thread may be inside Dawn. When the ring's
  use ends, every stream's server is dropped.
- **The run's end.** The guest's stop reaches `vzrun`'s main thread
  about a tenth of a second after the surface's stream has ended
  (docs/measurements/gpu-ring-end.md), and the ring's thread may not
  have served the cell's last frames by then, a stream's close among
  them. So before it exits, the main thread sets the ring's end and
  waits for the ring's thread (`gpuring_finish`): that thread serves
  what the cell left in the queue, ends every stream, the surface's
  with its line, and serves no more; a frame toward the cell that
  finds no room is dropped, the cell being gone.
  The wait is a second at most, and `vzrun` says when the thread did
  not end in it. Then the main thread says the surface's line itself,
  since the block that says it is put on the main queue by the ring's
  thread, behind the exit. A run that ends another way, by the timeout
  or a failure, says none of this.
- **The window's surface.** With `display=` and `gpu=1` the window has
  a third view, between the frame view and the event view: a
  `CAMetalLayer` that Dawn owns, hidden until a stream of the ring
  takes the surface (docs/m7.md 6) and again when that stream ends.
  `vzrun` draws nothing on it. The surface is the view's size in the
  screen's pixels, which is the window's (section 3). The view's layer is made before the ring
  is served and the view with the window; Dawn says on the ring's
  thread when the surface is taken or free, and the view is shown or
  hidden on the main queue.
- **A thread that asks for drawables.** The layer makes whoever asks
  for its next drawable wait when none is free, so a thread that does
  nothing else asks (`SurfaceView.startTicks`): Dawn says when the
  stream that has the surface, configured, has none waiting for its
  next frame, the thread asks the layer and hands what it gets to
  Dawn; when the layer answers with none, it is asked again when Dawn
  next says so, at a configure, a frame's texture or a present. Each
  ask is in an autorelease pool of its own, since the thread never
  returns to one: a drawable still referenced from it when Dawn
  releases it without a present would be lost to the layer. The layer
  has two drawables, not its default three. It has no
  display link of its own: a `CAMetalDisplayLink` was tried, and shows
  a frame five refreshes after its hand-over on the MacBook's display
  whatever its latency is set to, and a layer with one throws when it
  is asked for a drawable or told to have two
  (docs/measurements/m7-b1-latency.md).
- **One display link, the window's**, is the clock: it counts the
  screen's refreshes by its own times, and every refresh is told to
  the ring. For the stream that draws on the surface, a refresh's tick
  is said when a drawable is there for the frame it will draw, at the
  refresh or at the hand-over, and without one after two refreshes;
  the ring keeps that count beside the screen's and tells each stream
  by its own, so that the other streams' ticks do not wait with it.
  Whether a drawable is there is said in the tick
  (`GPU_VSYNC_DRAWABLE`), and looked at by the ring's thread as it
  tells the stream (`garden_gpu_drawable_ready`), after every frame of
  the cell's it has served: the main thread's look decides only when
  a tick is said. The ring's thread is woken through a pipe of its own whose
  write never blocks. A window on no display is documented to get no
  calls, and a minimized window is that case: a stream that waits for
  a tick waits with it.
- **The display's sleep.** The surface's view watches its window's
  occlusion state (`SurfaceView.shownChanged`): while nothing of the
  window is shown, the display sleeps for the stream that has the
  surface, which is told when that begins and ends and gets no tick
  between (docs/m7.md 6; `GPU_SURFACE_ASLEEP` in cell/gpu.h). Until
  the window is first shown, the display sleeps.
- **Dawn is given the drawable.** The streams' wire servers call Dawn
  through its table of calls with four of the surface's replaced, as
  well as the queue's submit and work-done (tools/vzrun/dawn.cc): the
  texture of a frame is made of the drawable handed over, by the call
  deps/dawn's patch adds, after a check in Swift that the drawable is of the layer as configured now, which a
  tick's telling makes as well; a drawable that waits is taken by the
  ring's thread alone, and one handed over while it waits is released.
  A frame asked for with no drawable there gets none, and nothing on
  the ring's thread waits for the screen. The self-test goes the same
  way, through the same four calls: it asks its layer for a drawable
  before each turn and hands that over, and it fails when a frame found
  none.
- **What it says.** At a surface stream's end `vzrun` prints how many
  frames were drawn and how many were asked for with no drawable
  there, and how long the frames took from Dawn's present to the
  glass, by the drawables' presented times, of the drawables that have
  reported by then: the last two or three of a run have not. When
  none of those that reported was shown, it says that none was and how
  many were presented.

## 9) The time port

Port 4 of the console device, `garden-time`, which `vzrun` attaches
always, so the console device is there with or without a window: `sv`
asks for the Mac's time and zone on it and `vzrun` answers, and says
unasked when the Mac woke or its clock or zone changed. The design, the
record and the test are docs/time.md; `vzrun`'s half is
tools/vzrun/time.swift. `pause=<seconds>` pauses the VM three seconds
after the start for that long, which stops the guest's clocks as a
sleep of the Mac does. Without a window `vzrun` runs the main run loop
where it ran the main queue alone, since the notifications of a wake
and of a changed clock or zone are delivered there.
