# 2026-12-06, the UI system's baselines: `tests/scenebench` and Home's first frame, on the Mac and in a browser tab

What the scene protocol, the compositor and the kit cost before
[the UI system](../scene.md) changes them: step 0 of the plan it was
built by. Every later step that touches the compositor's turn is
measured against these.

Garden `c9f17577`. Nothing in this change is built into Garden. Two
probes, each a few lines, were built aside and are given below.

## The machines

- **Mac.** [EL0 on the M5 Max](README.md#november-2026-mac-setups),
  macOS 27.2 (26B123), `incognito=1`, no window: the memory Display,
  1280 × 800 at 60 Hz. The built-in display was the only one attached.
- **Tab.** The [web host](../web.md) on the same Mac: unkernel a406e9d,
  headless Chromium 149.0.7827.55 (Playwright's headless shell, whose
  frames come from its own timer, 120 a second), two pixels to a CSS
  pixel, a canvas of 1280 × 800 CSS pixels, so a surface of
  2560 × 1600 at a scale of 2. One CPU.

The Mac was shared. Its one-minute load was 7.1 to 7.3 during the first
series and 4.8 to 5.5 during the paired one, with other sessions
compiling. The screen was locked through the sitting, so no window could
draw: [the window's numbers](linear-p3.md#pr-verification-on-the-shared-mac)
of November 25 stand, and a windowed series is owed (below).

## `tests/scenebench` on the Mac

`./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin
_build/tests/scenebench.bin _build/apps/gpu.bin`, eight boots a series.
Each scene is presented 20 times. The figures are of each boot's mean
composite time, as the frame messages say it: the median of the eight,
then the least and the most. The last column is the slowest single frame
of the 160.

Without a window a frame's composite time includes the pass that
converts it for the memory Display and the read of that Display's bytes
back from the GPU, which a window's frame has none of. The **draw
alone** series takes that out: a compositor built with the clock read
before `gpu.display` in place of after it (`sys.desktop.rungpu`), booted
turn and turn about with the stock one.

```diff
-          if !window then gpu.display g (if k == 0 then b0 else b1)
           let t1 = cpuTicks ()
+          if !window then gpu.display g (if k == 0 then b0 else b1)
```

| Scene | Stock, load 7 | Stock, load 5 | Draw alone, load 5 | Slowest draw |
|---|---:|---:|---:|---:|
| An empty frame | 3,242 µs (3,099–3,383) | 2,617 (2,467–2,695) | 18 (16–18) | 139 |
| 100 rects | 2,328 (2,211–2,521) | 1,684 (1,661–1,756) | 90 (88–121) | 261 |
| **1,000 rects** | 2,638 (2,580–2,809) | 1,870 (1,848–1,897) | **177 (166–197)** | 401 |
| A full-tile image | 2,816 (2,741–2,928) | 2,026 (2,011–2,054) | 118 (114–126) | 969 |
| 50 lines of 48 glyphs | 2,712 (2,532–2,790) | 1,922 (1,912–1,935) | 158 (153–165) | 307 |

The empty frame's stock mean holds the first frame of the boot, 18 to
24 ms, in which the pipeline is made. The slowest stock frame of 1,000
rects was 4,906 µs in the first series and 2,112 µs in the second.

The budget is a 4 ms turn for 1,000 rects (docs/m4.md 7). The draw is
0.18 ms of it. The rest of a stock offscreen frame is the Display's
read back, which moved by 0.8 ms with the Mac's load.

A put of a rect into the scene ring took 35 ns (24 to 63 over the 24
boots) and a delete 13 ns (10 to 17). A rect's put is 144 bytes of the ring: a 16-byte
record header and the 120-byte node, padded to 16. So the 1,000 rects
are 144,000 bytes of the client's ring, once, and each frame of them
64,640 bytes of the GPU ring: 1,000 instances of 64 bytes and 640 of
commands. That second number was read in the tab (below), where the same
compositor sends the same commands, and is what the window's run of
November 25 read.

## `tests/scenebench` in the tab

`?run=apps/compositor.g,tests/scenebench,apps/gpu&words=compositor=0
gpu=2&display=1280x800`, six loads of the page. A copy of
`host/web/gpu.js` kept, for each present of the stream that has the
surface, the page's clock, the ring bytes the stream had sent since its
last present, and the time since the tick that said its drawable.
`performance.now()` steps by 100 µs there.

A cell's counter counts instructions in the tab, a thousand million to
the second, so the "microseconds" a cell prints are thousands of
instructions. For the rects and the text they are the same on every load
to within 4%, and say what the compositor's turn is in work.

| Scene | GPU ring bytes a frame | Tick to present, median (medians of the six) | Instructions a composite, thousands |
|---|---:|---:|---:|
| An empty frame | 520 | 0.9 ms (0.8–1.1) | 184 (177–185) |
| 100 rects | 7,040 | 1.25 (1.2–1.5) | 435 (418–445) |
| **1,000 rects** | **64,640** | **2.8 (2.55–3.05)** | **1,817 (1,781–1,841)** |
| A full-tile image | 704, and 4,097,336 for the frame that brings the image | 0.95 (0.85–1.2) | 394 (372–455) |
| 50 lines of 48 glyphs | 154,240 | 2.3 (2.2–2.5) | 1,862 (1,840–1,872) |

The first frame of a load carried 14,024 bytes, the device's setup. The
first frame of the 1,000 rects came 18.5 to 20.0 ms after its tick in
every load: it waits for the client's 3,000 records and applies them.
The other 19 came 2.1 to 4.8 ms after theirs. A put was 286 instructions
and a delete 188.

## Home's first frame

Home as the display owner, with the gateway and the source cell on its
line, on a store that the run throws away. A probe in
`sys.desktop.localcommand` printed, for Home's first present, what the
kit made and took:

```diff
+    var probebytes = 0
     std.ui.changes { remove id n bytes =>
+      probebytes = probebytes + (if remove then 32 else (16 + scene.NODE_BYTES + bytes.len + 15) / 16 * 16)
       if remove then assert host.delete 0 id else assert host.put 0 n bytes 0 == scene.NoReason
     }
+    probepresents = probepresents + 1
+    if probepresents <= 3 then print "probe: local present " probepresents ": " std.ui.count " elements, " std.ui.puts " puts, " ...
```

The first description is 117 elements and 87 node puts on both hosts.
As records in a scene ring they would be 13,008 bytes. Home gives them
to the scene by a call.

**Mac**, `garden boot offscreen=1 incognito=1 home=0 gateway=1 source=2
gpu=3 clipboard=4` and the five binaries, eight boots, load 7.3 to 10.7.
An observer polled the console's file every 0.8 ms.

| | Median | Range |
|---|---:|---:|
| Launch to `home: on screen` | 740 ms | 718–760 |
| Launch to the line of the frame that holds it | 765 ms | 741–787 |
| Describing the window | 0.99 ms | 0.87–1.29 |
| Laying it out | 8 µs | 7–10 |
| Reconciling, the 87 puts | 45 µs | 42–50 |
| Compositing that frame, with the Display's read back | 4.9 ms | 4.4–5.2 |

The frame with Home was the second: the first is drawn empty when the
tree object arrives. The launch is `garden boot`'s, without a window, and
is not the [foreground launch](home-first-frame.md) measured before.

**Tab**, `?run=apps/home.g,apps/gateway,apps/source,apps/gpu,apps/clipboard.g,apps/fs.g&words=home=0
gateway=1 source=2 gpu=3 clipboard=4 fs=5&display=1280x800`, six loads.

| | Median | Range |
|---|---:|---:|
| Navigation start to the first present, which holds Home | 418 ms | 411–426 |
| The tick before it to that present | 30 ms | 27–37 |
| GPU ring bytes of that frame | 2,717,952 | the same six times |
| GPU ring bytes of the second frame | 36,288 | the same six times |
| Describing the window, thousands of instructions | 10,118 | 10,112–10,122 |
| Laying it out | 70 | the same six times |
| Reconciling | 504 | the same six times |
| Compositing the first frame | 6,480 | 6,420–6,770 |

The first frame's bytes are its textures: the icons' image of 1024 × 640
is 2.6 MiB of them.

## Not measured

- **A window on the Mac.** The compositor's turn on a surface, tick to
  present and the ring bytes of a frame as `vzrun` counts them. The
  screen was locked, and a window that is covered or behind a locked
  screen is told the display sleeps. It needs a minute with the screen
  unlocked and nobody at the keyboard. The draw-alone column is the
  nearest thing taken: the same code as a window's turn, less the
  surface's two calls. Taken on December 10:
  [in a window](ui-baseline-quiet.md#testsscenebench-in-a-window).
- **A quiet machine.** The plan asks for one. The load is beside each
  series. The draw-alone figures and the tab's instruction counts move
  little with it. The stock offscreen figures and every wall-clock
  figure of the tab do. Taken on December 10, with the tree after the
  plan beside this one: [the quiet sitting](ui-baseline-quiet.md).
- Glass time, input latency, the Raspberry Pi, a visible browser.

Seen in passing: with Home on its line the page measured the screen's
period as 23.5 to 25.5 ms, where `scenebench`'s loads measured 8.35 ms.
The page takes the period from its first frames, and those are late
while the kernel boots on the page's thread. Step 3 of the plan puts
motion on the display's tick and will meet this.
