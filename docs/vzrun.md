# vzrun: the runner, its window and its ports

On Apple silicon, `vzrun` boots one arm64 Linux guest under
Virtualization.framework. Cells run as confined EL0 processes with nesting
disabled. The runner owns the window, keyboard and pointer ports, GPU ring
and time port. Dawn presents a window's WebGPU surface. An offscreen boot
uses Bedrock's memory Display. The custom GPU device requires macOS
27 or later. [Input](#1-the-input-port) · [GPU and display](m7.md) · [Time](time.md)

`gmake` fetches the pinned Linux package. When updating it,
`linux/build.sh` builds the kernel with Garden's config and shmem mapping
interface. Both packaged and development initramfs images include the
trusted launcher at `/cell`. [Kernel package procedure](running.md#build-dependencies)

To run on the Mac:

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
- **Out:** several displays, resizing Bedrock's Display with the window
  (the surface follows the window, section 2), a hardware cursor plane
  (the compositor draws its cursor), audio, the Pi
  (whose display and USB are real), the framework's save and restore of
  the VM.

## 1) The input port

- **Not virtio-input.** The virtio-input driver asks its device
  questions by writing a selector into the configuration space and
  reading the answer back, and the framework's custom device API tells
  a device of its queues and its life cycle and nothing of writes to
  its configuration (`VZCustomVirtioDeviceDelegate`, macOS 27 SDK). So
  the Mac's events travel on what the guest already has: a port of a
  virtio console device, which `vzrun` writes and Bedrock reads as
  `/dev/vport<device>p<port>`, no driver of ours on either side.
- **The word.** The port is there when the window is. `vzrun` puts
  `window=1` on the kernel's line when it shows a window, as it puts
  `time=host` (docs/time.md), and Bedrock looks for the port with that word
  and not without it (bedrock/main.c, `devices_open`): a run without a
  window has a script's input or none (docs/m5.md 2).
- **The records** start with an 8-byte little-endian header, a 16-bit
  type and code and a signed 32-bit value. A Mac pointer sample is one
  32-byte record of type `0x8003`. The code and value carry the evdev
  button and state. With code zero the value carries the `SYS_WHEEL_*`
  phase or zero. A lift or cancellation reaches Garden even when the
  fingers stopped moving before lift. Four signed 32-bit words give absolute
  x and y in 0 to 32767 and horizontal and vertical scroll in display pixels.
  The final 64 bits are the Quartz event timestamp in nanoseconds of Mac
  uptime. Both scroll axes share one timestamp, as do the position and
  transition of a button. A resolved key uses type `0x8001`, the physical
  code and its up, down or repeat value. Its tail is three little-endian
  32-bit words (paste ticket, logical key and UTF-8 byte count) and 32
  bytes of text storage. Keyboard reports end with `EV_SYN`.
  `bedrock/input.c` reads the port into `struct sys_input`. A port axis spans the full view extent. A USB
  axis maps its endpoints to the first and last pixels. Both retain
  fractions of a Display pixel until the compositor snaps the pointer
  to a surface pixel. Finding the port at boot ends the device search.
- **The input method.** The window implements `NSTextInputClient`. It
  keeps only text the Mac supplied. A native mark, decision or cancellation
  uses port type `0x8002`, with the action in the code and a host generation
  in the value. Four little-endian 32-bit words give the selection’s start
  and end in UTF-8 bytes, the number of preceding graphemes to replace and
  the text length. The record has 192 bytes of text storage. In the reverse
  direction, a 24-byte caret report carries the generation, field kind and
  four display fractions measured from the top left. The view converts the
  rectangle to screen coordinates for the candidate window. A change of
  target discards the native mark. A secret field accepts no composition.
  Substring queries return nil. A suffix replacement can use complete
  graphemes of text supplied by the Mac or one preceding grapheme of
  unknown content. The host refuses other unknown replacement ranges.
- **Pointer delivery.** A listen-only Quartz tap for the runner's PID
  receives moves, drags and scrolls on a dedicated run
  loop. It needs no system-wide Input Monitoring grant. The view publishes
  its screen rectangle, backing scale and focus changes from the main
  thread. Presses inside the focused view can drag beyond its edge. Losing
  focus releases held buttons. The runner disables AppKit mouse coalescing
  after launch. AppKit handles native cursor visibility and text input.
  The view delivers Quartz button transitions in order with keys, paste
  and composition. When the tap sees a press or release first, it asks
  the main thread to dispatch queued events through that transition.
  The main thread takes up to 32 events in queue order, including earlier
  keys. It leaves nested dispatch, tracking and modal loops alone. If
  the queue is empty, ordinary AppKit dispatch handles the event later.
  The tap holds up to 8,192 samples following a button
  change until AppKit dispatches it, so a move cannot overtake a release.
  When AppKit wins the race, it forwards the original Quartz sample and
  the tap skips that copy. Both sides count events with equal timestamps
  in order. Losing focus clears pending samples. A serial writer forwards
  reports independently of display ticks. It can queue 65,536 reports before failing if the guest
  stops reading. Scroll uses point deltas, including momentum,
  scaled by the window's pixels per point. Positive is away from the hand.
  Bedrock [translates the timestamp](time.md) to the guest monotonic clock,
  keeps the latest unread move and queues wheel events. At exit the runner
  reports total and peak per-second counts for pointer motion and buttons,
  for drags, and how often it hid the Mac's pointer.
- `keyDown`, `keyUp` and
  `flagsChanged` give the Mac's virtual key codes, mapped by a table of
  physical positions to `KEY_*`, including the keypad, F13–F20, ISO and JIS keys. A press
  reports the characters and shortcut key that AppKit resolved. A physical
  key keeps its last logical value at release. Command-V follows the
  active layout and keeps the physical key's code, including with Caps
  Lock on. A native paste from a position without an evdev mapping sends
  Linux `KEY_UNKNOWN` (240). Its physical Mac key still determines repeats
  and release. Two such keys each send a press and share their final release.
  A named instance connects
  the vault socket (`<name>.vault`) to port 9 and the raw peer socket
  (`<name>.peer.sock`) to port 2. Garden.app by itself writes its
  [device secret](vault.md#unlocking) to port 9, or an empty record in a
  start without the installation's key. Garden owns the public
  [AP profile](../ap/guest.md) and resolves its address.
  The window exposes its [clipboard](clipboard.md) on port 7. A native Paste carries
  a one-use ticket to the focused Garden client.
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
  WebGPU surface`. Without `display=` nothing of this exists. Bedrock's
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
  window. `garden boot offscreen=1` also uses `open -g`, and keeps the
  `.prohibited` policy: macOS shows what `open` launched in the Dock
  until it says otherwise.
- **A headless run started directly**, as `run.sh` and the tests do, makes
  no `NSApplication`. Each application that starts leaves about one Mach
  port behind in WindowServer. At about 305,000 macOS ends WindowServer
  and the login session with it, which stops a CI Mac's runners. A VM
  still leaves about one: Virtualization's own service is an application.
- The guest console reads stdin. A Unix socket pair connects its output
  to one thread that copies up to 16 KiB at a time to stdout. This lets
  the VM service return a small write to `hvc0` while stdout is busy.
  Linux waits for that return with interrupts disabled (section 8).
  Once the socket fills, further output waits for the reader. On normal
  power-off the runner closes the sending direction and allows up to ten
  seconds for accepted bytes to reach stdout. Failure to drain fails the run.
- A serial queue drives the VM and receives its start, pause, resume and
  stop callbacks. An ordinary boot starts the VM while the main thread
  initializes AppKit. The time-port reader starts before the VM so it can
  answer the guest's first clock request during AppKit startup. A fullscreen
  boot starts the VM from `windowDidEnterFullScreen`. Once the VM starts,
  the GPU control port can map or return a ring, even when a trial root
  fails during AppKit startup. The ring serves GPU streams once the host
  has configured the rendering backend. The VM start callback unlinks the
  incognito disk and arms the boot watchdog independently of AppKit.
  The main thread updates the window and shows alerts.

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
- Headless tests without an agent have 120 seconds from the VM start
  request. Runs with a window or an agent port have no default time limit.
  A foreground CLI system boot runs until the guest powers off or the CLI
  exits. `timeout=<seconds>` sets an explicit limit in positive whole
  seconds. If the guest is still running at the deadline, `vzrun` exits
  with status 3. With `fullscreen=1`, the limit includes the time to enter
  fullscreen. Without an explicit limit, the window still has 120 seconds
  to enter fullscreen. The Bedrock startup check applies to every run.
- `Garden.app` holds the Mac's programs: `vzrun`, whose file is
  named `GardenVM` so that a list of the Mac's processes says what it
  is: `top` shows that name however it was started, and `ps` shows the
  link's, `vzrun`, for one started through the link, as `run.sh` with
  explicit binaries starts it; beside it in
  `Contents/MacOS`, `garden` (docs/m6.md 7), which launches the bundle
  it is in, with `_build/garden` a link to it. The bundle's identifier
  is `playbit.garden`, and its icon is `host/macos/Garden.icon`. `make`
  signs `garden` ad hoc, then the bundle with the
  virtualization entitlement, which is
  enough on the Mac that built it. This bundle is a repository's: it
  holds the programs, `vzrun` in it runs when given a kernel, an
  initramfs and a line, and `garden` works on the repository's
  `_build`. The app a person is given, which runs by itself, is made
  from it (section 9).
- `disk=` waits up to 10 s for another VM to let go of the image. The
  framework runs each VM in a helper process that locks the image, and
  the helper of a killed `vzrun` ends a little after it. A start before
  that would be refused with "The storage device attachment is invalid".
  An image that is still locked after the wait is in use, and the start
  is refused by that name. The end of a `garden boot` that runs the VM
  ends the wait. Of two starts that wait for one image, one gets it and
  the framework refuses the other with the message above.
  `python3 tests/disk-restart.py` checks the wait, its end and the name.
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
- A run of a verified installation copies the kernel and the initramfs to a
  directory of its own, `vzrun-<pid>-<UUID>` in the Mac user's temporary
  directory, and boots the copies it verified. It removes them once the
  VM has started and holds them open, so a `vzrun` that is killed later
  leaves nothing. One killed before the start completes, which includes a
  wait for the disk or for fullscreen, leaves the directory behind, to
  remove by hand. `python3 tests/disk-restart.py` checks this too.
- The window's content is two `NSView` subclasses, each over all of
  the window whatever its size: `SurfaceView`, whose layer is the
  surface's `CAMetalLayer`, hidden while no stream has the surface,
  when the window is its own black, and over it `EventView`, first
  responder, with a tracking area over itself, which draws nothing. The
  window is titled "Garden" and placed at 40, 40.
- **The Garden menu** has Enter Full Screen, Hide Garden, Hide Others,
  and Quit Garden. With the default fullscreen shortcuts, Command-H,
  Option-Command-H, and Command-Q go to the guest while its display has
  keyboard focus, in a window or fullscreen. With that focus,
  `Application.sendEvent` sends Control-Escape directly to the guest
  through release so the same press cannot also leave Mac fullscreen.
- **Fullscreen.** The window can be made fullscreen
  (`.fullScreenPrimary`) by its green button, the Garden menu, or the
  system's shortcuts, Control-Command-F and Globe-F. The fullscreen
  window is the screen's size, less a MacBook's strip beside its camera.
  Leaving fullscreen gives the window its size and place back. Over a
  fullscreen window the Mac's menu bar and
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
  when the pointer enters the view, and when a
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
  size, and a drag that leaves the window stays at its edge. Bedrock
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

**The network.** A run with `network=1`, which `garden boot` passes unless
it is given `network=0` or `console=1`, and `run.sh` passes with `quic=`,
gives the guest one NAT interface. macOS runs one NAT network for every VM
on the Mac: it makes it with the first interface and stops it when the last
one goes. An interface asked for while macOS is about to stop the network
is dropped with it. The VM runs on and the guest's DHCP is never answered,
so it has no address for as long as it runs. It happens to a boot that
comes right after another VM's end.

```mermaid
sequenceDiagram
    participant A as the last VM, ending
    participant M as macOS (InternetSharing)
    participant B as vzrun, starting
    B->>M: an interface for the new VM
    A->>M: releases its interface
    M->>M: no interface left, stops the network
    M--xB: the new interface is dropped, not always reported
    Note over B: its vmenet stays down
    B->>M: down and silent for 4 s, attaches anew
    M->>B: the vmenet comes up, the guest gets its lease
```

For some drops the framework says why, and leaves the interface with no
attachment: `vzrun` prints what it said, and the looks below attach again.
For others it says nothing. The dropped interface's end on the Mac, a
`vmenet`, is down, has never carried a packet and stays so, after the VM
ends too. `vzrun` looks for that (`host/macos/network.swift`) once a second
for 20 s after the start. A `vmenet` that is so for 4 s, and was not before
the start, makes it attach the guest's interface again, saying `vzrun:
network: macOS left vmenet2 down: attaching the interface again`. Both
marks are needed: an ending VM's `vmenet` is down for some seconds with its
packets counted, and one that is coming up is silent, for up to 3 s seen on
a loaded Mac. macOS uses the names again, so which `vmenet` it was is its
name and the time it last changed. A replacement can be dropped as well,
when this is the only VM and letting go of the old interface stops the
network, so another 20 s of looks follow each replacement, three at most,
and they leave alone every `vmenet` that was silent when it was made.
Another VM's interface that is lost the same way during those looks costs
this guest one replacement it did not need.

## 3) Acceptance

1. Bedrock's boot lines name the input port; moving
   the mouse, clicking, scrolling and typing over the window do in
   `tests/clicker`, `tests/typer` and `tests/list` what their scripts do.
2. The kernel's image is smaller than M5 step 1's by what USB cost, and
   `Run /init` is earlier; the numbers in docs/measurements/.
3. Every headless run is as it was: the Display in memory, the
   scripts, the hashes.

## 5) Decisions

1. **`vzrun` is the device model**, not Bedrock: the Mac's side of the
   devices lives on the Mac. Bedrock keeps driving the Linux kernel's drivers and
   does not know whose device it is.
2. **A port for the input, and no framework view.** The window and its
   events are `vzrun`'s own; virtio-input would have been the natural
   device, but the custom device API cannot answer a
   configuration-space write, so the records ride a console port, which
   is smaller than USB and the same records to Bedrock.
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
  port, which only Bedrock holds: its records about the ring and `vzrun`'s
  answer (`struct gpu_control`). And a custom virtio device,
  device id 62, which no driver in Linux claims: the guest's virtio
  core lists it and nothing binds. It exists for one call,
  `guestMemoryMapping(atPhysicalAddress:length:)`.
- **The ring.** Bedrock writes `GPU_RING_SETUP` on the ring port: the
  guest-physical addresses of three 2 MiB pieces of its own memory.
  `vzrun` maps each through the device and keeps the mappings, writes
  its hello into the first, and knocks. The GPU port's bytes it never
  parses: the cell writes there too, and a setup record of the cell's
  would have `vzrun` map memory of the cell's choosing.
- **A release.** Before it executes itself Bedrock writes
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
- **A guest that never asks.** With `gpu=1`, a test run or packaged
  root without `gpu=` sends no setup record. The ring port's thread
  waits in its read until `vzrun` ends. A source root with this port
  always sets up the ring, even if G leaves it with init. Managed boots
  offer the port, as do foreground systems with an explicit display.
  With a window the surface stays hidden until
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
always, so the console device is there with or without a window: Bedrock
asks for the Mac's time and zone on it and `vzrun` answers, and says
unasked when the Mac woke or its clock or zone changed. The design, the
record and the test are docs/time.md; `vzrun`'s half is
host/macos/time.swift. `pause=<seconds>` pauses the VM three seconds
after the start for that long, which stops the guest's clocks as a
sleep of the Mac does. Without a window `vzrun` runs the main run loop
where it ran the main queue alone, since the notifications of a wake
and of a changed clock or zone are delivered there.

The first ask is also how `vzrun` knows that Bedrock is up. Bedrock asks
once it has the store and before any cell runs, and `vzrun` puts
`time=host` on every line: the ask came 89 to 385 ms after the VM had
started, over 24 boots on a busy Mac
(docs/measurements/vzrun-start-check.md). A guest that has not asked
ten seconds after the VM started has no Bedrock and is not going to have
one. It never ends by itself, so `vzrun` ends the run, with `agent=`
as well, where no other clock would: `vzrun: Bedrock has not asked for the
time 10 s after the VM started: the guest stalled before Bedrock was up,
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
Bedrock is not up, not why, so the Mac's log decides. A boot with that
line there at its time stalled before init: a change to what runs from
init on, Bedrock, the cell runtime or a cell, did not stall it, and it is
run again. A change to what runs before init, the kernel, its
configuration or its line, or `vzrun`'s devices, may move how often
the stall happens, which only a count of boots shows; the entry's
boots were all of one kernel and one line. One with `vzrun`'s line
alone and no such line in the log stalled another way, as a kernel
started with `console=ttyS0` does, which has no console to run Bedrock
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
    G->>F: the Linux kernel's two lines and Bedrock's on hvc0
    G->>V: Bedrock's first ask on the time port, 0.1 to 0.4 s in
    Note over V: Bedrock is up, and the run ends when the guest powers off
  else the console's first bytes refused
    G->>F: the kernel's first line on hvc0
    F--xG: port 0 is closed#59; the buffer is never given back
    Note over G: the console write waits, interrupts off: no init, no Bedrock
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
| `initramfs.cpio` | the loader, `_build/loader.cpio`, containing Bedrock as `/init`, the trusted `/cell` launcher, the G compiler as `/compiler` and the management binaries including Source |
| `bootstrap/` | the binaries of the root this app ships, and `root`, which names them in the words of `garden stage`. `source.tar.xz` is the source they were made of. `package.sh` makes the first disk from them and an update another version's. The CLI also pushes Bedrock and init into the profile disk's G4 cache |
| `disk.tar.xz` | the first disk: a tar of one sparse file, `disk.img`, a store of 1 TiB of which a few MiB are written |
| `disk.version` | that disk's version, one line: the hash of its root, the only [packaged root](system.md#approving-a-system-on-one-instance) this app boots |
| `licenses/` | the notices for the fonts and Unicode data in the Home binary and the disk’s source graph: Inter’s and Noto Color Emoji’s OFL and the Unicode licence |

- **The disk** is a store whose boot space holds a root, current and
  good (docs/store.md, "The boot space"): this build's Bedrock and init,
  and a line that names the gateway, source, GPU, QUIC provider, Garden
  access-point client, session clipboard, filesystem and Home. Home is
  `sys.home.drawings`, which keeps a person's drawings and projects. A
  change to this Home can be built in the 2 GiB that Garden.app gives.
  Home owns the display and hosts scene clients. Its source graph holds
  `src/`.
  `package.sh` makes it
  by running it: an instance named `package` booted without a window on
  a new store, the root staged and activated and `src/` imported with
  `garden`, as a person would, then halted. `src/` is imported from a
  copy, since an import writes `.base` into the directory. Two runs
  make two disks, since a store's ids are random, that hold the same
  root. The Mac's `tar` records the file's holes, so the 1 TiB is
  about 650 KB packed and unpack in a few hundredths of a second; `xz`
  over the whole device was five times the size and took seconds to
  unpack, and macOS has no `xz` of its own, where its `tar` reads one.
- **The guest compiler** builds G offline. The loader carries the native G
  compiler, and Source its link inputs. `garden run HASH client` can fetch the pinned source
  on demand before building it. The Mac provisions a cache key to verified boots.
  Before signing, packaging builds the gateway, replicator, Home and
  counter on two fresh guest disks. Each time it requires the bytes of the
  binaries that make built, the ones it ships. Both compilers come from one
  source, so this shows no fault that they share.
  [Build and cache protocol](source-build.md)
- **The loader.** With no binary on the line, Bedrock boots the selected disk
  root and executes its Bedrock when the digest differs. The loader
  also carries the signed management programs for preparing a missing
  source root on that disk. For a foreground system boot, the loader sends
  Bedrock diagnostics to virtio console port 11. A slot's Bedrock binary
  inherits that descriptor across exec. Cells write to the ordinary
  console, so their output can be displayed alongside Bedrock's
  report while the CLI reads init's exit status from port 11. Before
  power-off, Bedrock sends a final record and waits up to ten
  seconds for the CLI to acknowledge it on the same port.
- **A start with no arguments**, which is what a double click, `open`
  and `garden boot` give it, in a bundle that holds a disk
  (host/macos/standalone.swift). The disk and the run's files are the
  **profile**, a directory: the one `GARDEN_PROFILE` names in the
  environment, for a test, or the one the signed bundle names
  ([an app with its own profile](#an-app-with-its-own-profile)), or
  `~/.garden`. `vzrun` makes the directory, takes its lock (below),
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
  login shell's PATH. With no Claude Code, Home says that no agent is connected,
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
  Translocation), since that place is gone when the app quits. An app that
  `GARDEN_PROFILE` gave another profile than its own, as a test does, makes
  no link either. The text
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
  `garden boot` that waits for the start reads. For `garden boot HASH`, the
  CLI resolves the profile directory once and reserves `garden.boot.lock`
  across slot selection, preparation and retry. Each runner checks that its
  parent holds that reservation before it takes the VM lock.
- **The disk's version** is the hash of the root the app's disk holds,
  which `package.sh` writes beside the disk when it has staged that
  root. A root is named by its Bedrock, its init and the binaries of its
  roles (docs/store.md, "The boot space"), so the version is another
  when the system an app brings is, and when the compiler and the
  linker that built it are, whose versions its binaries name: one tree
  packaged twice with one toolchain has one version. What an app brings
  speaks
  to what a disk's root holds: the kernel, the loader and `vzrun` to
  the root's Bedrock; a program the guest builds to that Bedrock and to
  the root's cells and stores; the app's `garden` to the root's gateway
  and Source, which reads the graph on the disk.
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
  graph, which the newer Source and guest toolchain then
  read, where the store's contract (docs/store.md) is what holds a
  stored format. A profile's `disk.version` is the version of
  the app that unpacked its disk, not the root the disk boots now,
  which a person may have changed (`garden activate`). With no disk,
  the bundle's is unpacked. With a disk of the bundle's version, it is
  booted. With a disk of another version, or of none, a dialog offers to
  [continue with this version or to quit](#another-version-on-the-same-profile).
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
  made for, the console says so, and the status is 3. For a run that was
  given its arguments, Quit Garden ends the host process directly.
- **What cannot go on** is said in an alert, since a person who
  double-clicked has no terminal, and in the console when the start had
  come to have one: a profile that cannot be made or locked and a
  second start beside a running one, in the alert alone, the console
  being the first one's; then a bundle that is not whole, a disk that
  cannot be unpacked, whatever `vzrun` fails on after that, on whichever
  of its threads, and a run the guest ended that nobody asked to end,
  Bedrock refusing a disk with no root to boot or init gone. That one
  says that the system ended its run unasked, as it does when
  something in it fails, and quotes the console's last thirteen lines
  without what stands in the way of reading them: `vzrun`'s own lines,
  each from its `vzrun: ` to the end of its line wherever it begins,
  since `vzrun` and the guest both write to the file and a line of
  `vzrun`'s lands inside one of Bedrock's as a run ends; Bedrock's counts of
  the run, which are its lines of no cell that end with its count of
  objects; and the registers of a fault record. What is left ends in
  Bedrock's last word, with before it what the cells and Bedrock said as
  the run ended, in their order. A run that Bedrock ends without counts,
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
  the G source files at `main`'s head into a new directory, which takes
  the place of `<profile>/src` whole,
  so that no link a person put in the last one is written through, and
  asks Source for the binary at that same tree and writes it into
  `<profile>/_build/programs/rsms/pong.g.bin`. Builds at a ref, session
  or commit read only G source. A blob constant's bytes are not read by a
  build. Init gets them by Blob ID at launch. System cells and tests keep their
  paths under `_build/apps` and `_build/tests`. Two builds never
  share the directory: each takes its lock (`src.lock`) for the export
  and the build, since garden processes run side by side on one
  instance. `<profile>/src` is the build's,
  written again at every build: the source is changed through
  `garden_src`. Browse with `find main main` or list a namespace.
  Use `hash main <function>` to check one program. Broken programs
  remain visible and an unrelated one does not prevent a build.
  Explicit entries other than namespace defaults build under
  `_build/entries` using the SHA-256 of their full name as the filename
  stem. Use the path returned by the build.
- **Signed**, `host/macos/sign.sh <identity> <provisionprofile> [<profile>]`
  signs that app where it is with a Developer ID certificate and the
  hardened runtime. Supply the **Garden Developer ID** provisioning profile
  for `playbit.garden` on team `KBJTKLMMGM`. The script embeds it and
  signs the runner with its application identifier for the vault’s private
  Keychain group. The Mac that built the app runs it as it is.
- **For another Mac**, `host/macos/notarize.sh <identity> <notary-profile> <provisionprofile>`
  signs it the same way, sends the app to Apple’s notary service, staples the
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
  Q -- "Continue" --> T["try this version<br/>on a copy"]
  T -- "it works" --> W["the copy takes<br/>the disk's place"] --> B
  T -- "it fails: the disk is as it was" --> E{"dialog"}
  E -- "Quit" --> X
  E -- "Backup & Replace" --> N["rename disk.img and disk.version<br/>to disk-backup-(time)"] --> U
  U --> B["boot: Linux kernel, loader, disk#59;<br/>Bedrock boots the root in slot current"]
  B --> H["gateway, source, gpu, quic, gardenap, vault,<br/>clipboard, home as display owner"]
```

```mermaid
flowchart LR
  A["agent"] -- "garden_src: open, put, commit" --> G["the source cell's graph"]
  A -- "garden_build rsms.pong.main" --> E["export of main's head"]
  G --> E
  E --> T["(profile)/src"]
  E --> S["Source checks G and asks init for the cached binary"]
  S -- "miss" --> W["native G compiler cell"]
  W --> C["Source checks the result"]
  C --> I1["init verifies and stores the binary"]
  I1 --> B["(profile)/_build/programs/rsms/pong.g.bin"]
  S -- "cache hit" --> B
  B -- "garden_load, client" --> I["init starts the verified binary"]
```

The programs are built for macOS 27.0 and later (`MACOS_MIN` in the
`Makefile`, `LSMinimumSystemVersion`), the first with the custom virtio
device. The Dawn package they link was built for the Mac that made it,
27.2: until the package is made again for 27.0 (deps/dawn/build.sh),
nothing here says the app runs on 27.0 or 27.1.

Garden.app builds pinned programs through Source and the native G compiler.
The [update plan](source_plan.md#keeping-personal-work-across-updates)
separates installing a runner, merging source and choosing a boot root.
[Compiler qualification](measurements/bundled-compiler.md)

### An app with its own profile

A start from the Dock gives an app nothing of the person's environment. An app
that is to live beside another Garden therefore carries its profile's name,
as `GardenProfile` in `Info.plist`, which `sign.sh` writes and the signature
seals. It is a path, whole or from the home folder.

```mermaid
flowchart LR
  I["Info.plist, signed<br/>GardenProfile = .garden-personal"] --> V["GardenVM<br/>Dock, open"]
  I --> C["the bundled garden<br/>a shell, the skill's link"]
  V -->|starts| A["garden agent"] -->|starts| M["garden mcp"]
  V --> P["~/.garden-personal"]
  C --> P
  A --> P
  M --> P
```

To make such an app, after `host/macos/package.sh`:

```sh
host/macos/sign.sh "$IDENTITY" Garden_Developer_ID.provisionprofile .garden-personal
ditto _build/release/Garden.app ~/Applications/Garden.app
```

Keep the same name in every later build of that app: another name is
another profile, with another disk and another vault.

### Another version on the same profile

Install a newer app, or open the older one again, and press **Continue**. Each
app brings the disk to the root it ships, so an update and the return from it
are one step, and work made in between comes along. The profile directory stays,
and with it the build key and the vault's Keychain item.

```mermaid
sequenceDiagram
  participant A as Garden.app
  participant C as the copy, update.(pid)
  participant D as disk.img
  A->>C: clone disk.img and build-cache.key
  A->>C: management boot#59; import this app's source on upstream,<br/>stage its root, make it current
  A->>C: ordinary start, no window, network or device secret
  Note over C: Home draws and every project answers.<br/>Source reads main. Then GOOD.
  A->>D: remove disk.version, rename the copy over disk.img,<br/>write disk.version
```

- **The disk is not written before the trial passed.** A root that only answers
  its gateway is not enough: a Home that ends, hangs or cannot open a project is
  refused. The dialog gives the reason. The trial's console is `update.console`.
- **Cut short,** an update leaves the old disk, or the new one without a
  version, which the next start brings to its own root again. The leftover copy
  is removed then.
- **Data that only one version can read.** The trial opens Home's own data, every
  project on the File Systems page and the source on `main`. If one of them
  cannot be read, going back is refused and the newer app still opens the disk.
  This is common: Home converts a stored list at its first start when a field or
  variant was [appended to its type](lang.md#a-type-that-changed), and an older
  Home refuses the new form. A new root of its own leaves the way back open.
  The vault's sealed items, the account and other programs' data are not tried.
  A program that stored a later form may not open after a return until the newer
  app is used again. Its data is kept.
- **Keep the older app.** No app carries another's kernel, Bedrock or compiler,
  so only the older app can take the disk back. It needs this step itself: an
  app from before it offers only to replace the disk.
- **A source root that the person chose** is not carried over. The update makes
  the packaged root current and the dialog says so. The source stays. Stage and
  approve its root again.
- **The app's source comes along** on the ref `upstream`, and `main` and drafts
  stay as they are. Home names the programs it starts, such as a review, by the
  hash of their code, and [Source](source.md#updating-garden) builds them from that
  revision. The open session `garden-update` lets Source find it ahead of a long
  history, and takes one of the 16 there may be. `upstream` is always the source of
  the app in use, so returning commits the older one again. Merge `upstream` into `main` to build on the new version.
- **A locked vault** neither stops an update nor is changed by it. The trial
  never has the device secret.

Programs cached by the other version may be built again. The trial needs room
for what both roots write, and the clone shares the rest.

`GardenVM --update` does the same without a dialog, for tests. With two packaged
apps of different checkouts:

```sh
tests/garden-update.py old/Garden.app new/Garden.app
```
