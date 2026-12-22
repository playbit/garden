# The web host

Garden runs in a browser tab. The host is [unkernel](https://github.com/pithings/unkernel):
Linux compiled to WebAssembly, with a CPU emulator that runs aarch64
user space. Bedrock, the launcher and the cells are the same sources as
under vzrun, built for the `web` target. The page is the host's other
half, as vzrun is on the Mac: it serves the GPU ring with the browser's
WebGPU, gives the canvas as the surface, and sends the keyboard and the
pointer.

```mermaid
flowchart LR
  subgraph tab["a browser tab"]
    subgraph wasm["unkernel: Linux as WebAssembly"]
      bedrock["Bedrock (PID 1)"] --- cells["cells, emulated aarch64 EL0"]
      cells -- "Source sends emitted C" --> cc["optional guest Clang and LLD"]
      cc -- "flat cell binary" --> cells
    end
    page["the page: host/web"]
    cells -- "GPU ring, shared pages (kwshm)" --- page
    bedrock -- "ports, vsock streams" --- page
    page --> gpu["WebGPU, the canvas"]
    page -- "anonymous GET" --> origin["public blob origin"]
  end
```

## Building and running

The kernel and the emulator are built once, in a Linux VM, by the
scripts under `host/web` ([vm.sh](../host/web/vm.sh) has the steps and
what each needs). Garden's side is the Makefile's:

```sh
gmake                # once: the kernel build's cpio writer
gmake TARGET=web     # Bedrock, the launcher, the cells, _build/web/garden.cpio
node host/web/serve.mjs 8099 host/web _build/web/site _build/web
```

Then, in a browser with WebGPU and JSPI:

```
http://localhost:8099/?run=hello
http://localhost:8099/?run=text.g
http://localhost:8099/?run=apps/gpu.g,gpu_gradient.g&words=gpu=0&display=640x400
http://localhost:8099/?run=apps/home.g,apps/gateway.g,apps/source,apps/gpu.g,apps/clipboard.g,apps/fs.g&words=home=0 gateway=1 source=2 gpu=3 clipboard=4 fs=5&display=1280x800
```

`run` names the binaries of the line, `words` are Bedrock's, and `display`
makes the canvas. [cdp-run.mjs](../host/web/cdp-run.mjs) drives a
headless Chromium through the same URLs and prints the console.

One app for the web target is `GARDEN_BUILD=_build/web tools/build-app.sh <app>`,
then `host/web/mkcpio.sh`. It packs the built cells and fixtures from
the current build list, plus binaries placed in `_build/web/programs/`.
A program of a namespace of one's own is
then `run=programs/<namespace>/<name>.g`. The packer also writes
`resource-programs` beside the image. The page uses these executable
manifest entries to start init when a cell or catalog program has blob slots.
Run `node tests/web-boot.mjs` to check init selection and blob read-base validation.

## Compiling in the browser

Build the optional compiler image with `gmake TARGET=web web-compiler`.
It uses the [guest compiler build dependencies](running.md#build-dependencies)
and packs Clang, LLD and the web SDK into `_build/web/garden-compiler.cpio`.
The archive carries the compiler and runtime notices under `/cc/licenses`.
With `compiler=1` the page selects this image and its resource manifest,
then enables the compiler.
The compiler service generates a fresh cache key inside the guest for the
tab's in-memory store. Compiled binaries can be reused until the tab reloads.

With the local server above running, verify Hello from source in Chromium:

```sh
node tests/web-compiler.mjs /path/to/chromium
```

The test imports `tests.hello.main` and its prelude, times a cold Source build,
and starts Hello by program hash. It checks that Clang and LLD each ran
once and that the cell printed its greeting and exited successfully.

To run the same import and start against the experimental G compiler,
use the web build and local server above together with the guest musl
sysroot. The test serves a separate image from `_build/web/native/guest`.
It requires one application build from frozen source and zero jobs sent to the Linux worker.

```sh
python3 -B tests/compiler/source.py browser
node tests/web-compiler.mjs --native /path/to/chromium
```

## The target

`TARGET=web` builds in `_build/web`, beside the default target's
`_build`, so one checkout holds both. Its cells are compiled for
ARMv8.0 with crypto, CRC32 and LSE, which is what unkernel's CPU runs;
the Mac's are compiled for more (docs/m1.md 2.6), and Bedrock here refuses
to start one of those: a binary says what it needs of the CPU
(cell/sys.h, `SYS_BINARY_ISA`). A binary is named by
the hash of its bytes, so the two targets' binaries of one program are
two binaries. The [compiler cache identity](source-build.md#from-clicker-to-an-executable)
includes the SDK and the compiler's flags as well as the Source cell's identity.

## What Bedrock does on this host

Bedrock is one program for every host and finds what a host offers when it
runs.

- **Ports.** Where no console port of a number exists, the port is a
  vsock stream to the host's port 7000 plus that number (bedrock/port.c).
- **The GPU ring.** Where the Linux kernel has `/dev/kwshm`, Bedrock exports the
  ring's pages through it and names the export on the ring port
  (`GPU_RING_EXPORT`, cell/gpu.h); the kernel pins them. Under vzrun the
  ring is three huge pages named by address (docs/m7.md 3).
- **The store.** `store=<path>` on Bedrock's line names the disk; the page
  gives an empty one in memory.

unkernel's kernel is built with Garden's shmem hook as it is
(linux/task-map.inc) and one patch, [esr.patch](../host/web/esr.patch):
the fault's syndrome in the signal frame, which the launcher reads.

## What the page does

- [gpu.js](../host/web/gpu.js) holds the ring's other end: frames in and
  out, streams, the canvas as a surface, a tick per animation frame. A
  knock on the GPU port reaches the page inside the kernel's own call
  out (the SDK's `vsock.raw`, in [index.html](../host/web/index.html)),
  and the page looks at the ring before that call returns, so a cell
  that spins for its answer finds it. The surface's size is the canvas's in the
  screen's pixels; its period is measured from the page's first frames,
  and no ring is served before it is known. Those frames are late while
  the page's thread starts the machine, so the period is measured again
  when a program takes the surface, and from the gap between each
  tick's frame and the page's next one, which is asked for only to time
  it: ticks come as often as a compositor has something to draw, and
  their own gaps say nothing of the screen. A stream is told a period
  that was off by a fifth: a compositor counts a motion's time by it,
  and a motion under way keeps the time it has run. The browser's pointer is
  hidden over the canvas while a stream has the surface. A canvas shows
  its frames at the screen's refresh, so the present mode is Fifo and any
  other is refused.
- [wire.js](../host/web/wire.js) is a dawn_wire server for the commands
  `std.wgpu` sends, on the browser's WebGPU.
- **A texture one stream draws and another shows** (docs/m7.md 6,
  "Shared textures") is two textures here as on the Mac, since each
  stream has a `GPUDevice` of its own. The picture goes from the one
  to the other through a canvas that is on no page: at the drawing
  stream's `GPU_PRESENT` its device copies its texture into the
  canvas's, and the showing stream's queue takes the canvas as an
  external image, in the same turn of the page, which the browser
  orders. The canvas is RGBA16Float in extended Display P3 with
  premultiplied alpha and the image is taken as that, so the texels
  arrive as drawn. A `GPU_SHARE` or `GPU_PRESENT` runs in its stream's
  order, after commands the stream holds back for an adapter or a
  device.
  **Debt:** a texture that comes to show one after its picture was
  presented is given the drawn texture as it is then, where the Mac
  gives it the picture as presented: what the stream drew since its
  present is in it until the next one. The canvas keeps no picture
  past the turn it was copied in, so the picture as presented would
  be a third texture a shared one.
- [input.js](../host/web/input.js) sends the canvas's keyboard and
  pointer on the input port. `KeyboardEvent.code` supplies the physical
  key and `KeyboardEvent.key` supplies its logical value and UTF-8 text.
  The host keeps the last logical value for releases, including keys
  released on loss of focus. A Mac browser can omit a chord key’s release
  while Meta is held. The final logical Meta release releases those keys.
  Run `node tests/web-input.mjs` to check remapped and overlapping Meta keys.
- [blob.js](../host/web/blob.js) serves the filesystem's public reads on vsock
  port 7010. The page sets `webblob=1` and serves one HTTPS base, by default
  `https://blob.garden`. Set the page's `blobReadBase` parameter to use a
  self-hosted DNS hostname with an optional path prefix that needs no
  percent-encoding. Bedrock grants
  the port when the source and filesystem cells use the browser for reads.
  The browser negotiates the transport and enforces CORS. Each request is an
  anonymous GET for a Base58 key. The page streams the decoded response under
  guest backpressure. The filesystem verifies the descriptor, length and
  payload digest before sealing. If the
  page closes the blob socket, pending and subsequent reads return an error.

Run the web reader fixture with `python3 tests/web/blob-objects.py OBJECTS`.
Serve that new directory from a separate HTTPS origin supporting HTTP/3 and
cross-origin GET. Open the web host with `run=web_blob.g,apps/source,apps/gateway.g`,
`words=fs=0 source=1 gateway=2` and `blobReadBase` set to the fixture
directory's HTTPS URL. Enable gzip at the origin to exercise verification
of decoded bytes. Look for `web_blob: verified` on the guest console and
`h3` on the browser's object requests.

## Not there

No agent, peer, clipboard or time port, so no `garden` CLI, no sharing
and no Mac clipboard. The store is not kept between loads. One CPU. The
guest's counter counts instructions, not time, so a cell's own timings
are wrong there. Chromium only: Safari and Firefox have not been tried.
A released GPU object waits for the browser's collector.
