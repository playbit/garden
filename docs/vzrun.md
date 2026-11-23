# vzrun: the runner, its window and its ports

Status: built; acceptance 2 and 3 of section 3 are met, 1 waits for a
hand on the window. Sections 6 and 7 are M7's, which is being built
(docs/m7.md). `vzrun` boots the Garden image under
Virtualization.framework (docs/m1.md 1.3) and is the Mac's half of what
the guest has beyond the framework's own devices: a window that shows
what a cell draws on its WebGPU surface, the Mac's keyboard and pointer
over a port of the console device, the GPU port and the ring behind it,
which Dawn serves, and the time port. The guest has no display device:
`sv`'s Display is in memory (docs/m4.md 2), and what a window shows
goes from a cell to Dawn over the ring and never through the guest's
kernel.

On Apple silicon, Virtualization.framework boots one arm64 Linux guest.
Its cells are confined EL0 processes inside that guest. Nested virtualization
can stay disabled. The runner targets macOS 27 and later for its custom
GPU device.

`gmake` builds Linux 7.3.3 from the verified stable tarball with
`linux/garden.config` and installs Garden’s shmem ioctl from
`linux/task-map.inc`. The kernel provides strict seccomp and shared memory.
Only the supervisor retains the backing memfd and grants or revokes ranges
in a sealed child. Both the development initramfs and the loader bundled in
Garden.app include the trusted task launcher at `/cell`. To run on the Mac:

```sh
gmake
./run.sh incognito=1 _build/tests/hello.bin
tools/check-child-pages.sh
```

The last command boots a disposable guest to check that pages written only
by a child reach the store's page accounting, and that recycling its block
returns those pages to the kernel.

## Goal

A cell's frames reach the Mac's screen at the screen's rate, 120 on a
ProMotion display, 60 elsewhere, drawn on a WebGPU surface that is the
window's Metal layer, and the keyboard and pointer reach the guest as
records on a console port. No graphics, keyboard or pointing device of
the framework's is attached, and the kernel has no driver for a display
or for USB.

## Scope

- **Mac only, macOS 27 and later.** `vzrun` is built for 27.0 and an
  older macOS does not load it: the framework's custom device API,
  with which the ring's device is made (section 6), does not exist
  there; nothing is kept for an older one, since nothing is released
  and the development machine runs 27.
- **The window's picture is a WebGPU surface**: a `CAMetalLayer` that
  Dawn owns, on which the stream of the GPU ring that has the surface
  draws (sections 2 and 7; docs/m7.md 6). `vzrun` draws nothing on it,
  and the window is black while no stream has it.
- **Input over a console port**: the Mac's events as evdev-shaped
  records on a port of a virtio console device, the same records
  docs/m5.md 2 made from USB; the Mac's key codes map to the kernel's
  `KEY_*` in a table in `vzrun`. Section 1 says why not virtio-input.
- **The window** is `vzrun`'s: an `NSWindow` with a view whose layer is
  the surface's `CAMetalLayer`, and one over it that takes the events.
- **Out:** several displays, resizing `sv`'s Display with the window
  (the surface follows the window, section 2), a hardware cursor plane
  (the compositor draws its cursor), the clipboard, audio, the Pi
  (whose display and USB are real), the framework's save and restore of
  the VM.

## 1) The input port

- **Not virtio-input.** The virtio-input driver asks its device
  questions by writing a selector into the configuration space and
  reading the answer back, and the framework's custom device API tells
  a device of its queues and its life cycle and nothing of writes to
  its configuration (`VZCustomVirtioDeviceDelegate`, macOS 27 SDK). So
  the Mac's events travel on what the guest already has: a port of a
  virtio console device, which `vzrun` writes and `sv` reads as
  `/dev/vport<device>p<port>`, no driver of ours on either side.
- **The word.** The port is there when the window is. `vzrun` puts
  `window=1` on the kernel's line when it shows a window, as it puts
  `time=host` (docs/time.md), and `sv` looks for the port with that word
  and not without it (sv/main.c, `devices_open`): a run without a
  window has a script's input or none (docs/m5.md 2).
- **The records** are evdev's shape without its time, 8 bytes each,
  `type`, `code`, `value` as `<linux/input.h>` numbers it: `EV_ABS`
  `ABS_X` and `ABS_Y` in 0 to 32767, `EV_KEY` for `BTN_LEFT`, `_RIGHT`,
  `_MIDDLE` and the `KEY_*` codes, `EV_REL` `REL_WHEEL` and `REL_HWHEEL`
  in pixels of the screen, each report ended by `EV_SYN`. `sv/input.c` reads the port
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
  `scrollWheel` gives the distance the content is to move, in pixels
  of the screen, in the kernel's sense, positive away from the hand: a
  trackpad's or a Magic Mouse's precise deltas, momentum included, are
  points, and a notched wheel's lines are the event's point delta, what
  macOS makes of them, each times the screen's pixels to a point, what
  is less than a pixel kept for the next event; `keyDown`, `keyUp` and
  `flagsChanged` give the Mac's virtual key codes, mapped by a table of
  the US layout's keys to `KEY_*`, the modifiers from `flagsChanged`,
  and from a press's own flags where they differ, then as the left key.
  In the standalone app, Command-V follows the active Mac layout and sends
  the guest `KEY_V` with or without Caps Lock. Its key-up uses the code
  sent at key-down, even after a layout or modifier change.
  A key the table lacks is otherwise dropped and counted. The Mac's repeat of a
  held key, at the rate the person set, is sent as the record's repeat,
  value 2, for a key the guest has down; nothing in the guest repeats
  one. A key pressed with Command reaches the view as any other, with
  Command's own press before it, and its release too, which the
  application sends the window itself (the class `Application`).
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

## 2) The window and the runner

- `vzrun display=<W>x<H>`, the window's size in points, 1280 by 800
  for `display=1`, makes the window, the surface's view with its layer,
  the events' view and the input port, and attaches no framework
  graphics, keyboard or pointing device. The window shows what a stream
  of the GPU ring draws on its WebGPU surface and nothing else, so
  `display=` needs `gpu=1` (section 6), and `vzrun` refuses without it:
  `vzrun: display= needs gpu=1: a window shows what is drawn on its
  WebGPU surface`. Without `display=` nothing of this exists. `sv`'s
  Display is in memory either way (docs/m4.md 2), and what a window
  shows is not on it. The VM's configuration keeps everything else.
- `vzrun` is the application of an app bundle, `_build/Garden.app`,
  the bundle's executable, `Contents/MacOS/GardenVM`, with
  `_build/vzrun` a link to it, so
  that `garden boot` can launch it through LaunchServices with `open`: since macOS 14 a process may
  bring itself to the front only when the user launched it or the
  application in front yields, and `open` counts as the user, where a
  `vzrun` spawned by `garden` is refused and its window stays behind.
  `background=1` shows the window without activating the application
  (`orderFront`, behind the one that has the keyboard, in the Dock to
  bring forward), which `run.sh` passes and `garden boot background=1`
  pairs with `open -g`. Not asking for activation is not enough when
  `vzrun` is started by fork and exec, as `run.sh` with explicit binaries
  starts it: macOS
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
- A serial queue drives the VM and receives its start, pause, resume and
  stop callbacks. An ordinary boot starts the VM while the main thread
  initializes AppKit. The time-port reader starts before the VM so it can
  answer the guest's first clock request during AppKit startup. A fullscreen
  boot starts the VM from `windowDidEnterFullScreen`. Once the VM starts,
  the GPU control port can map or return a ring, even when a trial root
  fails during AppKit startup. The ring serves GPU streams once the host
  has configured the rendering backend. The VM start callback unlinks the
  incognito disk and arms the boot watchdog independently of AppKit.
  An ordinary run without an agent has 120 seconds from its VM start
  request. The main thread updates the window and shows alerts.

  ```mermaid
  flowchart LR
    C[VM configured] --> V[VM starts on its queue]
    C --> W[Main thread prepares AppKit and the rendering backend]
    V --> R[GPU control port can map or return the ring]
    R --> G[Serve GPU streams]
    W --> G
    G --> P[Home's frame presented]
  ```

  This diagram shows an ordinary windowed boot. [First-frame timings](measurements/home-first-frame.md)
- `Garden.app` holds the Mac's programs: `vzrun`, whose file is
  named `GardenVM` so that a list of the Mac's processes says what it
  is: `top` shows that name however it was started, and `ps` shows the
  link's, `vzrun`, for one started through the link, as `run.sh` with
  explicit binaries starts it; beside it in
  `Contents/MacOS`, `garden` (docs/m6.md 7), which launches the bundle
  it is in, with `_build/garden` a link to it; and `lang`, the app
  language's compiler built from `_build/lang`'s sources without the
  sanitizers, whose runtime is a library of the toolchain that built
  it, for a `Garden.app` by itself to build programs with (section
  9). The bundle's identifier
  is `playbit.garden`, and its icon is `host/macos/Garden.icon`. `make`
  signs `garden` and `lang` ad hoc, then the bundle with the
  virtualization entitlement, which is
  enough on the Mac that built it. This bundle is a repository's: it
  holds the programs, `vzrun` in it runs when given a kernel, an
  initramfs and a line, and `garden` works on the repository's
  `_build`. The app a person is given, which runs by itself, is made
  from it (section 9).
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
- The window's content is two `NSView` subclasses, each over all of
  the window whatever its size: `SurfaceView`, whose layer is the
  surface's `CAMetalLayer`, hidden while no stream has the surface,
  when the window is its own black, and over it `EventView`, first
  responder, with a tracking area over itself, which draws nothing. The
  window is titled "Garden" and placed at 40, 40.
- **Fullscreen.** The window can be made fullscreen
  (`.fullScreenPrimary`): by its green button, and by the one item of
  the application's menu, "Enter Full Screen", which is there so that
  the system's shortcuts, Control-Command-F and Globe-F, are the
  item's. Without it they are keys for the guest, as every other key
  is. The fullscreen window is the screen's size, less a MacBook's
  strip beside its camera, and leaving fullscreen gives the window its
  size and place back. Over a fullscreen window the Mac's menu bar and
  Dock are hidden and do not come down at the screen's edge: while
  macOS draws over the window, the window server composites it and
  frames are lost (docs/m7.md 6), and the menu bar is what the pointer
  at the top edge would bring. The shortcuts leave fullscreen, since
  the green button is in the title bar that would come down with the
  menu bar. The window is resizable, by hand to no less
  than 64 points a side, and the surface is its size, whatever that
  becomes, fullscreen as well.
- **The surface is the window's size and its stream is told.** The
  surface's view (section 7) is over all of the window, whatever its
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
  whenever the pointer is reported from inside the view, and when a
  stream takes the surface or the window gets the keyboard back with
  the pointer standing inside the view, over this window and not the
  Dock or a menu, which reports nothing until it moves; it is shown again when it leaves the view, when a button
  comes up outside it, when the window loses the keyboard and when the
  stream gives the surface up; and only while the window has the keyboard, so that a
  drag that goes on after the window lost it, or a right click in a
  window that is not in front, hides nothing. While no stream has the
  surface, the Mac's pointer stays.
- **The events' view is over all of the window**, as the surface's
  is, so a pointer's record names the same place of the picture at any
  size, and a drag that leaves the window stays at its edge. `sv`
  scales the records to the Display's mode, 1280 by 800 (section 1):
  for a stream on a surface of another size, they are that mode's
  pixels and not the surface's, which are the screen's (docs/m7.md 6).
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
  glass in place of three, and up to a tick in 200 without a frame
  with nobody at the Mac and many more while macOS draws over the
  window or the pointer crosses into the strip beside the camera, is
  docs/m7.md 6.

## 3) Acceptance

1. `sv`'s boot lines name the input port; moving
   the mouse, clicking, scrolling and typing over the window do in
   `tests/clicker`, `tests/typer` and `tests/list` what their scripts do.
2. The kernel's image is smaller than M5 step 1's by what USB cost, and
   `Run /init` is earlier; the numbers in docs/measurements/.
3. Every headless run is as it was: the Display in memory, the
   scripts, the hashes.

## 4) Order of work

The steps it was built in, which docs/measurements/ names by number.

1. The input port: the view with its events; the console port and its
   records; `sv` reading the port; USB out of the kernel. `vzrun` makes
   a second virtio console device with one port, "garden-input", on a
   pipe it writes; `EventView` turns the Mac's events into the records
   of section 1, a US table of 86 keys among them; `sv/input.c` looks
   for the port at `/dev/vport<n>p0`, where n is the virtio device's
   index among every virtio device, skipping the serial console's own
   port, which the kernel refuses to open that way. A Swift `var` at
   the top level is initialized where it is written, so one declared
   after its first assignment is nil again.
2. A display device of `vzrun`'s own: a 2D virtio-gpu device that the
   kernel's driver drove, its frames shown through a Metal layer at
   the screen's rate, in place of the framework's graphics device and
   view, which show a Linux guest at 30 frames a second
   (docs/measurements/m4-step-3-mac-window.md). M7 deleted it
   (docs/m7.md 9, B4): the window shows the WebGPU surface of section
   7, and the guest has no display device.
3. The measurements and the docs: the probe's count, the boot, the
   numbers of docs/measurements/; AGENTS.md section 4. Acceptance 2
   and 3.

## 5) Decisions

1. **`vzrun` is the device model**, not `sv`: the Mac's side of the
   devices lives on the Mac. `sv` keeps driving the kernel's drivers and
   does not know whose device it is.
2. **A port for the input, and no framework view.** The window and its
   events are `vzrun`'s own; virtio-input would have been the natural
   device, but the custom device API cannot answer a
   configuration-space write, so the records ride a console port, which
   is smaller than USB and the same records to `sv`.
3. **macOS 27 only.** The custom device API is new and the project is
   unreleased; code for an older macOS would be code for a machine
   nobody has.

## 6) The GPU port and the ring's device (M7)

The design and the numbers are in docs/m7.md section 3 and in
cell/gpu.h.

- **`gpu=1`** attaches three things. Port 3 of the console device,
  `garden-gpu`, the GPU port, which `vzrun` serves itself where the
  agent's and the peer's are bridged to sockets: the ring's knocks,
  the `gpu` cell's and `vzrun`'s. Port 5, `garden-gpu-ring`, the ring
  port, which only `sv` holds: its records about the ring and `vzrun`'s
  answer (`struct gpu_control`). And a custom virtio device,
  device id 62, which no driver in Linux claims: the guest's virtio
  core lists it and nothing binds. It exists for one call,
  `guestMemoryMapping(atPhysicalAddress:length:)`.
- **The ring.** `sv` writes `GPU_RING_SETUP` on the ring port: the
  guest-physical addresses of three 2 MiB pieces of its own memory.
  `vzrun` maps each through the device and keeps the mappings, writes
  its hello into the first, and knocks. The GPU port's bytes it never
  parses: the cell writes there too, and a setup record of the cell's
  would have `vzrun` map memory of the cell's choosing.
- **A release.** Before it executes itself `sv` writes
  `GPU_RING_RELEASE`: the ring's thread ends every stream at its next
  look and returns, `vzrun` drops the mappings, prints how long that
  took and answers `GPU_RING_RELEASED`. The next life's
  `GPU_RING_SETUP` starts a new ring's thread (docs/m7.md 4).
- **In C.** host/macos/gpuring.c serves the ring, with a bridging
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
  wire server of Dawn's (section 7). What a `GPU_WIRE` frame holds is
  that server's to judge; when it refuses the bytes, `vzrun` prints a
  line, drops the server with every object it held and answers
  `GPU_GONE` with `GPU_GONE_WIRE`, and the other streams go on. A
  `GPU_WIRE` for a stream that is not open is answered `GPU_GONE` with
  `GPU_GONE_NO_STREAM`.
- **A guest that never asks.** With `gpu=1` and no GPU cell, neither
  `gpu=<cell>` on `sv`'s line nor `gpu=<hash>` on a root's (docs/m7.md
  4), no setup record comes, and the ring port's thread waits in its
  read until `vzrun` ends. `garden boot` gives `gpu=1` always, for a
  root that may name one; with a window the surface stays hidden until
  a stream takes it, and the window is black meanwhile. Its display
  link runs at the screen's rate all the same.

## 7) Dawn (M7)

The design and the numbers are in docs/m7.md section 2.

- **`vzrun` links Dawn**, the WebGPU implementation: two static
  libraries from a package the `Makefile` fetches by the address and
  SHA-256 in `deps/dawn/package`, with the system's libc++ and the
  frameworks Metal, QuartzCore, IOSurface, IOKit, Foundation and Cocoa.
  It is the one third-party code in the repository's programs
  (docs/project.md decision 10), and it is here because the Mac's GPU
  is: Dawn owns the Metal layer of the window.
- **One C++ file**, host/macos/dawn.cc, since Dawn's wire server is a
  C++ class. Swift imports it, and gpuring.c, through
  host/macos/bridge.h.
- **The streams' servers.** A wire server per open stream of the ring
  (section 6), over one native instance that is made when the first
  stream opens, on whatever backend the client's adapter request names;
  with `wgpu=null` beside `gpu=1`, on Dawn's Null backend whatever it
  names, which runs nothing and answers everything (docs/m7.md 6).
  host/macos/gpuring.c calls dawn.cc for each frame, on the one thread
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
- **The window's surface.** A window has the surface's view, under
  the event view (section 2): a
  `CAMetalLayer` that Dawn owns, hidden until a stream of the ring
  takes the surface (docs/m7.md 6) and again when that stream ends.
  `vzrun` draws nothing on it. The surface is the view's size in the
  screen's pixels, which is the window's (section 2). The view's layer is made before the ring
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
  a tick is said. A frame the client drew after it asked for the tick
  may still be on its way then, and the drawable the flag is of is that
  frame's: the tick says how many presents of the stream's were served
  (`garden_gpu_presents`), and a client that has presented more takes
  nothing from it (cell/gpu.h, `struct gpu_vsync`). The ring's thread is woken through a pipe of its own whose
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
  well as the queue's submit and work-done (host/macos/dawn.cc): the
  texture of a frame is made of the drawable handed over, by the call
  deps/dawn's patch adds, after a check in Swift that the drawable is of the layer as configured now, which a
  tick's telling makes as well; a drawable that waits is taken by the
  ring's thread alone, and one handed over while it waits is released.
  A frame asked for with no drawable there gets none, and nothing on
  the ring's thread waits for the screen.
- **What it says.** At a surface stream's end `vzrun` prints how many
  frames were drawn and how many were asked for with no drawable
  there, and how long the frames took from Dawn's present to the
  glass, by the drawables' presented times, of the drawables that have
  reported by then: the last two or three of a run have not. A
  drawable with no presented time is counted apart, as one with no
  time, which does not say that it was not shown. Core Animation gives
  none with no glass, to a frame presented while the display sleeps
  or dropped at a configure, and on the MacBook's display to the first
  frame after a pause of 1.5 s or more and the next a refresh after
  it, which captures of the window saw on the screen, and to one frame
  near the start of a run of frames after a pause of a third of a
  second (docs/m7.md 6).

## 8) The time port

Port 4 of the console device, `garden-time`, which `vzrun` attaches
always, so the console device is there with or without a window: `sv`
asks for the Mac's time and zone on it and `vzrun` answers, and says
unasked when the Mac woke or its clock or zone changed. The design, the
record and the test are docs/time.md; `vzrun`'s half is
host/macos/time.swift. `pause=<seconds>` pauses the VM three seconds
after the start for that long, which stops the guest's clocks as a
sleep of the Mac does. Without a window `vzrun` runs the main run loop
where it ran the main queue alone, since the notifications of a wake
and of a changed clock or zone are delivered there.

The first ask is also how `vzrun` knows that `sv` is up. `sv` asks
once it has the store and before any cell runs, and `vzrun` puts
`time=host` on every line: the ask came 89 to 385 ms after the VM had
started, over 24 boots on a busy Mac
(docs/measurements/vzrun-start-check.md). A guest that has not asked
ten seconds after the VM started has no `sv` and is not going to have
one. It never ends by itself, so `vzrun` ends the run, with `agent=`
as well, where no other clock would: `vzrun: sv has not asked for the
time 10 s after the VM started: the guest stalled before sv was up,
and the run is ended (docs/vzrun.md 8)`, status 3. The seconds of a
`pause=` are not the guest's and are added to the ten, and
`Garden.app` by itself says it in its alert with, in place of the
pointer here, what to do: to open Garden again.

One such guest is known, and its console shows nothing at all, not the
kernel's two lines before init. Virtualization.framework's console
device refuses the first bytes the kernel sends on `hvc0`, says so
once in the Mac's log, `VirtioConsoleDevice: Cannot transmit data for
closed port id 0.`, and never gives the kernel its buffer back: by the
disassembly of the VM service, `com.apple.Virtualization.VirtualMachine`
308.2.7 of macOS 27.2, its transmit path writes that line, returns
without marking the buffer used and stops reading the queue. The
kernel's console write waits for that buffer with interrupts off and
the console held (Linux 7.3.3, drivers/char/virtio_console.c,
`__send_to_port`), every later line of the kernel's waits behind it,
and init is never run. It is rare, three of the 4,242 VMs started on
the Mac in a morning, and was seen only while the Mac was busy: the
same entry has the counts. The cause is the framework's, and why it
has the port closed at that moment is not known. `vzrun` knows that
`sv` is not up, not why, so the Mac's log decides. A boot with that
line there at its time stalled before init: a change to what runs from
init on, `sv`, the cell runtime or a cell, did not stall it, and it is
run again. A change to what runs before init, the kernel, its
configuration or its line, or `vzrun`'s devices, may move how often
the stall happens, which only a count of boots shows; the entry's
boots were all of one kernel and one line. One with `vzrun`'s line
alone and no such line in the log stalled another way, as a kernel
started with `console=ttyS0` does, which has no console to run `sv`
on, and that is the change's to explain. The Mac's log has the line
for as long as it keeps its entries:

```
/usr/bin/log show --last 10m --predicate 'process == "com.apple.Virtualization.VirtualMachine" AND eventMessage CONTAINS "Cannot transmit data for closed port"'
```

```mermaid
sequenceDiagram
  participant V as vzrun
  participant F as Virtualization.framework
  participant G as the guest
  V->>F: start the VM
  F->>G: the kernel boots
  alt a boot as it goes
    G->>F: the kernel's two lines and sv's on hvc0
    G->>V: sv's first ask on the time port, 0.1 to 0.4 s in
    Note over V: sv is up, and the run ends when the guest powers off
  else the console's first bytes refused
    G->>F: the kernel's first line on hvc0
    F--xG: port 0 is closed#59; the buffer is never given back
    Note over G: the console write waits, interrupts off: no init, no sv
    Note over V: ten seconds and no ask
    V->>F: the run is ended, status 3
  end
```

## 9) Garden.app by itself

`host/macos/package.sh` makes `_build/release/Garden.app`, the app a
person is given: a copy of the bundle `make` built, with what a
repository otherwise hands `vzrun` on its line in `Contents/Resources`,
and what it hands the build of a program. It removes the last run's
app first, makes this one in `_build/release/part` and moves it into
place when every step and check has passed, so that a run that fails,
however early, leaves no app for `notarize.sh` to take.

The bundle's directory has the date of its build as its modification
date: `make` sets it when it signs the bundle, `package.sh` when it has
made the package and `notarize.sh` before it makes the zip that is
handed over. A build changes files below that directory and none of
its own entries, so the date would otherwise stay that of the day
`_build/Garden.app` was first made, through every copy and zip. macOS
keeps the icon it draws for a running application, in the Dock and the
application switcher, by the bundle's path and that date: an app
unpacked where an earlier build was, with that build's date, is drawn
with that build's icon, or with the placeholder when that build had
none, whatever the Finder shows for it.

| file | what |
|---|---|
| `Image` | the kernel |
| `initramfs.cpio` | the loader, `_build/loader.cpio`, containing `sv` as `/init` and the trusted `/cell` launcher |
| `disk.tar.xz` | the first disk: a tar of one sparse file, `disk.img`, a store of 16 GiB of which a few MiB are written |
| `disk.version` | that disk's version, one line |
| `sdk/` | what a program is built with: `tools/build-app.sh`, its record, the cell runtime's objects, its linker script and the headers a program's C includes, half a megabyte |
| `licenses/` | the licence of what the app holds that is not ours: Departure Mono's, the OFL, whose glyphs are the kit's font in the home's binary and in the disk's source graph (src/std/ui/font.g) |

- **The disk** is a store whose boot space holds a root, current and
  good (docs/store.md, "The boot space"): this build's `sv` and init,
  and a line that names the compositor, the gateway, the source cell,
  the GPU's cell and the home, `sys.home`, which is on screen when
  nothing else is. Its source graph holds `src/`. `package.sh` makes it
  by running it: an instance named `package` booted without a window on
  a new store, the root staged and activated and `src/` imported with
  `garden`, as a person would, then halted. `src/` is imported from a
  copy, since an import writes `.base` into the directory. Two runs
  make two disks, since a store's ids are random, that hold the same
  root. The Mac's `tar` records the file's holes, so the 16 GiB are
  about 650 KB packed and unpack in a few hundredths of a second; `xz`
  over the whole device was five times the size and took seconds to
  unpack, and macOS has no `xz` of its own, where its `tar` reads one.
- **The SDK** is what the build of a program reads in a repository,
  each at its path there, so that `tools/build-app.sh` runs its steps
  in it as it does in a repository: the script; `app.env`, a record
  `make` writes from the variables `_build/app.env` is written from
  (`_build/sdk.env`), naming the bundle's `lang` and each tool by its
  name alone; the cell runtime's objects and `cell/cell.ld`, which the
  record names; and the headers a program's C includes, which
  `package.sh` takes from the compiler, `-MM` over the C of every
  program the build emitted. Given a program, a source tree and a
  directory, the script builds the program's binary there with the
  bundle's `lang` and the person's LLVM, which Garden does not bring:
  `clang`, `ld.lld`, `llvm-nm` and `llvm-objcopy`, looked for in
  Homebrew's places, `/opt/homebrew/opt/llvm/bin` and
  `/opt/homebrew/opt/lld/bin`, then on `PATH`. In that order because
  the `clang` on `PATH` is Apple's on every Mac, which compiles a
  program's C with a cell's flags but has no `lld`, refusing
  `-fuse-ld=lld`, and with Homebrew's `ld.lld` links a binary other
  than `make`'s, being another compiler; Xcode has an `llvm-nm` and no
  `llvm-objcopy`. Homebrew's `clang` is the one `make` builds with, so
  on a Mac whose Homebrew LLVM is the version that built the app a
  program the SDK builds is the binary a repository builds, which
  `package.sh` checks for the home and for a program with a persistent
  root before it seals the bundle. Another version compiles the
  program and links it with the runtime's objects as they were built,
  which runs the same and is other bytes, and may warn where this one
  does not, which `-Werror` makes a failed build; nothing checks the
  version yet. Without one of the four the build fails with one
  message that names what is missing and `brew install llvm lld`.
- **The loader.** With no binary on the line `sv` boots the root the
  disk holds, executing the root's `sv` when that is not itself, so the
  initramfs needs `sv` and nothing else: 244 KB where the repository's,
  with every app and test, is 10.8 MB.
- **A start with no arguments**, which is what a double click, `open`
  and `garden boot` give it, in a bundle that holds a disk
  (host/macos/standalone.swift). The disk and the run's files are the
  **profile**, a directory: `~/.garden`, or the one `GARDEN_PROFILE`
  names in the environment, for a second Garden beside the first and
  for a test. `vzrun` makes the directory, takes its lock (below),
  opens `garden.console` as its own output and the guest's, checks the
  disk (below), and then runs as if given
  `<Image> <initramfs.cpio> "<the kernel's words>" 2048 4
  disk=<profile>/disk.img display=1 gpu=1 agent=<profile>/garden.sock
  service=1 pid=<profile>/garden.pid`: no share and no binary.
- **The agent service** runs beside the instance, as with every
  `garden boot` (docs/m6.md 7, `garden agent`): `service=1` has `vzrun`
  start the `garden` beside it in the bundle, `garden agent`, with its
  lines in `<profile>/garden.agent.log`, and end it at its exit. It
  answers Garden Home's threads with Claude Code, found by the person's
  login shell's PATH, and runs what Home's Run asks for, building with
  the SDK; with no Claude Code, Home says that no agent is connected,
  and a thread that waits gets a note that says why. Nothing is set up
  by the person.
- **A skill for agents outside**: the bundle holds one, a directory of
  plain files, `Contents/Resources/skill`, which is `host/macos/skill`
  with a link beside its `SKILL.md`, `garden`, to the bundle's own
  program of that name (the Makefile puts both there). At every start
  the agent service links `~/.agents/skills/garden` to that directory
  (`linkSkill`, host/macos/cli/skill.swift): when nothing is there, and
  when a link is there to another Garden.app's skill, which is this app
  before it was moved or another copy of it; a link to this app's is
  left as it is, and anything else there, a directory, a file or a
  link to another place, is a person's and is left alone, which the
  service's log says; nor is a link made while macOS runs the app from
  a temporary place, as it does one opened where it was unpacked (App
  Translocation), since that place is gone when the app quits. The text
  says what Garden is, that
  `~/.agents/skills/garden/garden mcp` is an MCP server over stdio and
  how to add it to Claude Code or to another harness, and the handful
  of things an agent does with it: list the apps, read source by name,
  write a program on a thread's session, build and run it, look and
  give input, and say in the thread what was done; the instructions
  `garden mcp` gives at `initialize` are the fuller text. It names no
  path of the app's, so it is the same wherever the app is, and the
  command an agent was given stays right when the app is moved, once
  it was opened again.
- **One `vzrun` to a profile**, from its first look at the disk to its
  end: a record lock on `garden.lock`, which the kernel drops when the
  process ends, however it ends. A second start is refused with an
  alert while the first runs, and while it waits for the person at its
  dialog, when it has not come to its arguments yet. The pid file is
  written as the lock is taken and removed when `vzrun` exits; one that
  a killed `vzrun` left names nobody, since `garden` by itself asks who
  holds the lock, with `F_GETLK`, which takes nothing, and not whether
  a process of that number exists. The last run's socket is removed
  with the lock in hand, so that a `garden` finds no socket where it
  would find one nobody answers. The console is opened next and is
  this start's from there: what is said before there is a disk, `tar`'s
  lines and that the start waits at its dialog among it, is what a
  `garden boot` that waits for the start reads.
- **The disk's version** is the hash of the root the app's disk holds,
  which `package.sh` writes beside the disk when it has staged that
  root. A root is named by its `sv`, its init and the binaries of its
  roles (docs/store.md, "The boot space"), so the version is another
  when the system an app brings is, and when the compiler and the
  linker that built it are, whose versions its binaries name: one tree
  packaged twice with one toolchain has one version. What an app brings
  speaks
  to what a disk's root holds: the kernel, the loader and `vzrun` to
  the root's `sv`; a program the app's SDK builds to that `sv` and to
  the root's cells and stores; the app's `garden` to the root's gateway
  and source cell; the app's `lang` to the tree the disk's graph holds.
  Nothing brings a disk's root to a newer one yet, so an app is known
  to go only with the root it was made beside, and a person has an
  app's system only on that app's disk: a disk that an app of another
  root unpacked is offered a new one. Nobody raises a number for this
  and no file in the repository records it. It asks more often than a
  disk needs replacing: at every app whose root is another, also where
  the earlier disk would have gone on working. And it does not see a
  change to what an app brings that leaves the root's binaries as they
  were: such an app boots the disk an earlier one unpacked. With that
  disk's root it goes as with its own, which is the same root. It
  matters for what a disk holds that the root does not name: a root
  the person activated themself, which then meets another kernel,
  loader or `vzrun`; and what programs stored and the source in the
  graph, which a program of the newer SDK and the newer `lang` then
  read, where the store's contract (docs/store.md) is what holds a
  stored format. A profile's `disk.version` is the version of
  the app that unpacked its disk, not the root the disk boots now,
  which a person may have changed (`garden activate`). With no disk,
  the bundle's is unpacked. With a disk of the bundle's version, it is
  booted. With a disk of another version, or of none, a dialog says
  both versions, a hash by its first twelve digits, and offers
  **Quit**, the default, which leaves the disk as it is, and **Backup
  & Replace**, which renames the disk and its version to
  `disk-backup-<date>-<time>.img` and `.version` beside them and
  unpacks the bundle's. Nothing converts a disk: those who have the app
  now are asked to replace theirs when the version changes.
- **What ends it** is a halt, whoever asks: `garden halt`, as anywhere,
  and closing the window, Quit in the menu or the Dock, and the Mac's
  own end of the application at a logout, for each of which `vzrun`
  sends the record `garden halt` sends, a HALT on the agent port, and
  exits when the guest has stopped; the window is there until then. The
  bridge writes a record to the guest whole, under a lock, and a
  client's records reach the guest only whole (docs/m6.md 2), so
  `vzrun`'s HALT goes between two records, never into one, and at once,
  whatever turn is in the guest; since the run is ending, `vzrun` ends
  every connection first and drops what the guest sends from then on,
  the DONE that answers a record no client sent among it. A guest that
  has not stopped ten seconds after it was asked is not going to: the
  run is ended then as a cut of the power ends it, which the store is
  made for, the console says so, and the status is 3. A run that was
  given its arguments has none of this: its window closes with the
  guest.
- **Command-Q** is the menu's Quit while Garden is a window among the
  Mac's. Fullscreen, Garden has the keyboard as a game has: the key is
  the guest's like any other, and what is not is what macOS lets no
  application take, and the menu's fullscreen keys, Control-Command-F
  and Globe-F, which are the way back to a window until Garden has one
  of its own.
- **What cannot go on** is said in an alert, since a person who
  double-clicked has no terminal, and in the console when the start had
  come to have one: a profile that cannot be made or locked and a
  second start beside a running one, in the alert alone, the console
  being the first one's; then a bundle that is not whole, a disk that
  cannot be unpacked, whatever `vzrun` fails on after that, on whichever
  of its threads, and a run the guest ended that nobody asked to end,
  `sv` refusing a disk with no root to boot or init gone. That one
  says that the system ended its run unasked, as it does when
  something in it fails, and quotes the console's last thirteen lines
  without what stands in the way of reading them: `vzrun`'s own lines,
  each from its `vzrun: ` to the end of its line wherever it begins,
  since `vzrun` and the guest both write to the file and a line of
  `vzrun`'s lands inside one of `sv`'s as a run ends; `sv`'s counts of
  the run, which are its lines of no cell that end with its count of
  objects; and the registers of a fault record. What is left ends in
  `sv`'s last word, with before it what the cells and `sv` said as
  the run ended, in their order. A run that `sv` ends without counts,
  in its own words, as when it refuses a disk, has only `vzrun`'s
  lines and registers left out. The lines are quoted, not judged:
  where more followed from the failure that ended the run than fit,
  it is further up in the file, which the alert names, also when it
  finds no line in it to quote.
  The whole console is the file, which the next start replaces. A
  failure with no
  guest running, before the call that starts the VM, when that call
  fails, or after the VM's stop, and a run the guest ended give the
  profile up before their alert waits for the person: the pid file and
  the socket are removed, the `garden` whose connection is being
  served hears it end, and the lock is dropped, so that `garden` sees
  no Garden running there and can start one. A failure
  while the guest runs, a port's or the bridge's, keeps the profile
  until the alert is answered, since the guest may still write the
  disk. While a dialog or an alert is up the
  application takes no Quit from the Dock or from a logout: its own
  button ends it.
- **`garden` by itself** (docs/m6.md 7) is the `garden` of such a
  bundle. Its one instance, `garden`, is the app as a double click
  starts it, and its files are the profile's, so `garden mcp` reaches
  the Garden a person opened. `garden boot` opens the app with no
  arguments, passing `GARDEN_PROFILE` on, since `open` gives an app none
  of its caller's environment. What needs a repository is refused with
  a message: binaries and options on a boot's line, another instance's
  name and `garden try`. The profile stands in for the repository: a
  file in it is named by its path there, so that a binary built there
  is loaded under the name a repository gives it,
  `/garden/_build/apps/<name>.g.bin`, and a persistent root or a heap
  made under one is found under the other; a file elsewhere is named by
  its path whole.
- **A program is built from the instance's source graph** (docs/m6.md
  7). `garden_build rsms.pong.main`, for example, writes
  the tree at `main`'s head with the mirror's export (docs/source.md 7)
  into a new directory, which takes the place of `<profile>/src` whole,
  so that no link a person put in the last one is written through, and
  runs the SDK's `build-app.sh` on it, which writes the binary into
  `<profile>/_build/programs/rsms/pong.g.bin`. System cells and tests keep their
  paths under `_build/apps` and `_build/tests`. A typical build takes about a third of a
  second on an M5 Max, the export of every file some 35 ms of it. Two builds never
  share the directory: each takes its lock (`src.lock`) for the export
  and the build, since garden processes run side by side on one
  instance. `<profile>/src` is the build's,
  written again at every build: the source is changed through
  `garden_src`, which the agent is told. A program that does not check
  never reaches `main`: the graph refuses the commit with the
  compiler's diagnostics (docs/source.md 6), and the tree's check holds
  every `main` to what a build of it refuses. A build fails, then, for
  a program `main` does not hold, with `lang`'s line, and for a tool
  the Mac lacks. `garden_apps` lists the app index of `main`'s head
  through `garden src apps`: each record's program, the namespace's
  `main` when that main's code hash is the one in the record, and
  whether its binary is built in the profile.
- **For another Mac**, `host/macos/notarize.sh <identity> <profile>`
  signs that app where it is with a Developer ID certificate and the
  hardened runtime, under which `vzrun` needs no entitlement but the
  virtualization one, sends it to Apple's notary service, staples the
  ticket and writes `_build/release/Garden.zip`. The zip is made
  without extended attributes: macOS puts `com.apple.provenance` on
  every file, a zip carries each as a `._` entry, and `unzip` on the
  other Mac makes files of those, which the bundle's seal does not
  know.

```mermaid
flowchart TD
  S["GardenVM, no arguments,<br/>Resources holds disk.tar.xz"] --> R{"the profile's lock<br/>is another's?"}
  R -- yes --> A1["alert: running already"] --> X["exit"]
  R -- no --> P["lock taken: pid file written,<br/>console opened"] --> D{"profile has<br/>disk.img?"}
  D -- no --> U["unpack disk.tar.xz,<br/>write disk.version"]
  D -- yes --> V{"disk.version is<br/>the bundle's?"}
  V -- yes --> B
  V -- no --> Q{"dialog"}
  Q -- "Quit" --> X
  Q -- "Backup & Replace" --> N["rename disk.img and disk.version<br/>to disk-backup-(time)"] --> U
  U --> B["boot: kernel, loader, disk#59;<br/>sv boots the root in slot current"]
  B --> H["compositor, gateway, source, gpu, home"]
```

```mermaid
flowchart LR
  A["agent"] -- "garden_src: open, put, commit" --> G["the source cell's graph"]
  A -- "garden_build rsms.pong.main" --> E["export of main's head"]
  G --> E
  E --> T["(profile)/src"]
  T --> L["the bundle's lang build"]
  L --> C["Homebrew's clang#59; ld.lld with<br/>the SDK's runtime and cell.ld#59;<br/>llvm-nm, llvm-objcopy"]
  C --> B["(profile)/_build/apps/(name).g.bin"]
  B -- "garden_load, client" --> I["init starts it as<br/>/garden/_build/apps/(name).g.bin"]
```

The programs are built for macOS 27.0 and later (`MACOS_MIN` in the
`Makefile`, `LSMinimumSystemVersion`), the first with the custom virtio
device. The Dawn package they link was built for the Mac that made it,
27.2: until the package is made again for 27.0 (deps/dawn/build.sh),
nothing here says the app runs on 27.0 or 27.1.

Not built: anything that brings a disk a person has to a newer root
than the one it was made with, short of replacing it; a build with no
LLVM on the person's Mac, which waits for a compiler in Garden; and a
home that keeps the screen to itself or follows its tile: the
compositor gives a second client half the display and tells the first
nothing, so the home's text is cut at the tile's edge while another
program runs.
