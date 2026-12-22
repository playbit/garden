# A native Garden GPU cell on Linux DRM

Proposal after [M7](project.md#6-milestones-after-m0), starting with
[M7 acceptance 2 and 4](m7.md#8-acceptance). First compute a million
squares on the Pi 5, draw a triangle and reject a bad client while a
second keeps drawing. Finish when the same Home binary draws a usable
desktop on the touch panel from an image without Node, Dawn or Mesa,
and a person can edit the driver in Garden, test it and recover.

**Keep the Garden client interface. Implement its server in G.** Link
the server and one hardware backend into a single GPU cell per physical
device. Give that cell a private connection to a small Linux process
which owns the DRM render node. Leave power, interrupts, memory mapping,
job scheduling and reset with the Linux kernel's `v3d` driver. We are
replacing the userspace graphics stack on this path. We still need that
kernel driver.

Today [decision 6](project.md#3-decisions-with-the-one-reason-that-matters)
delegates validation and shader compilation to Dawn. This proposal takes
responsibility for both. Approve that change and the device authority
separately before enabling native execution.

The comparison image comes from the separate Pi bring-up effort. In
that trial a Node process runs Dawn over OpenGL ES, and the compositor
reads pixels back to Display for rotation onto the touch panel. Record
the exact trial revision and its shader configuration at N0.
The [experimental Mesa Vulkan switch](https://chromium.googlesource.com/external/gitlab.freedesktop.org/mesa/mesa/+/519f631e6b95450af0a69ee78b4243f50019708d)
advertises features the driver lacks. Its result can inform the comparison.
No step here needs it.

## 1. Follow a glyph to the panel

```mermaid
flowchart TB
  H["Home or another compositor"] -->|"std.wgpu · upload outlines, draw, copy, map"| Q
  A["Another app"] -->|"its own queues and Channel"| Q
  subgraph G["One GPU cell · single threaded"]
    Q["Client queues and grants"] -->|"private copy per batch"| W["Wire decoder and replies"]
    W -->|"objects and commands"| V["WebGPU validation and recording"]
    V -->|"WGSL and pipeline layout"| C["Shader compiler"]
    C -->|"checked shader and binding layout"| D["V3D code generation and tiling"]
    V -->|"finished passes, ranges, dependencies"| D
    D -->|"completed bytes or errors"| W
  end
  D <-->|"buffer IDs, uploads, jobs, completions"| B["DRM broker · Linux process"]
  B <-->|"render node · V3D ioctls and fences"| K["Linux v3d and GPU"]
  W -->|"map reply through the client queue"| H
  H -->|"XRGB8888 frame and present"| P["Display · rotated DSI panel"]
```

1. After a tap, Home lays out a line. Its renderer uploads outline data,
   binds the paint pipeline, records a draw into a texture and asks to
   read a copy. Only the renderer knows which glyph it is.
2. The server resolves the stream's names, checks the bindings, draw
   ranges, attachment format and copy stride. It retains references to
   the resources the draw will use. It can explain the draw on a Mac
   with no V3D present.
3. V3D compiles the selected vertex and fragment entry points, including
   the coordinate program for binning. It builds the binning and render
   command lists. The broker submits them with their storage and signals
   completion back to the cell. The copy sees completed tile stores.
4. The map reply returns rows to the compositor. The compositor presents
   through [Display](m4.md). A rendering fence, a completed map and a
   frame reaching the glass are three different observations.

## 2. Where to draw the boundaries

| Boundary | What survives a hardware change | What stays local |
|---|---|---|
| App to GPU cell | [`std.wgpu`](../src/std/wgpu.g), queues, grants, events and wire bytes | Choice of GPU binary and the limits it reports |
| Inside the cell | Typed G values for validated resources, passes, shaders and access ranges | Layout, machine code, barriers, scheduling and job format |
| Cell to Linux | Scoped device lifetime, bounded requests, storage references and completions | Device query, allocation constraints and submission records for that kernel driver |
| Compositor to Display | Mode, captured pixels, presentation and input coordinates | Panel orientation, scanout formats, display controller and page flips |

**Two byte protocols suffice.** The existing client protocol is public
to cells. The new device protocol is private to one driver and its
broker built together. Keep the middle as function calls over owned G
records. No protocol between the shader compiler and command builder,
no universal hardware command stream and no extra cell per stage.
A new protection domain earns its cost when it can actually remove
authority or measured contention warrants a worker.

### The same client on every machine

Factor the queue and stream handling in [sys.gpu](../src/sys/gpu.g)
when the native path first uses it. Preserve init's boot grants, stream
minting, the two 2 MiB queues per client, credit notes, close handshake
and the compositor's authority to name a shared texture. Do not let a
stream supply another stream's identity. Keep the Mac and browser relay
implementations and compare their behavior with the native server.

The native server consumes Garden's **subset** of the Dawn wire, pinned
by [GPU_DAWN](../cell/gpu.h) (currently chromium/7895). Use
[the web decoder](../host/web/wire.js), the G serializers and the
matching Dawn server as independent checks. Inventory every request,
reply, callback and error the G library emits or accepts. Save fixtures
for each. Check the pin at startup and require the fixture suite on each
pin change. Keep version-dependent layouts at the decoder. Never pass
wire handles, offsets or padding into a backend as validated state.

- Copy each bounded frame once before inspecting its mutable contents.
  Validate framing, counts, products, alignment, tags, chains, lengths,
  handle type, generation and stream. Put limits on total reassembly
  and incomplete requests. End malformed streams with `GPU_GONE`.
- Preserve WebGPU validation errors, async operation failures, completion
  serials and device loss. Resolve each pending request once. Test callback
  ordering against the client contract. A legal request for an unavailable
  feature must get an explicit refusal. Advertise only tested combinations.
- Preserve `GPU_SHARE` and `GPU_PRESENT` through an owned snapshot of the
  last completed picture, authorized by the existing mint relationship.
  Check revocation, producer death, resized textures and reused names.
  A device without a window surface continues to use offscreen Display.

### The portable implementation

Use [WebGPU](https://www.w3.org/TR/webgpu/) for the meaning of the
supported operations. Keep a per-stream table of typed resources and
generation numbers. A resource describes size, format, usage and
initialization. Its driver allocation is private. The recorder checks
pass state, pipeline layouts and binding compatibility, then finishes
an immutable list of draw, dispatch and copy operations with referenced
ranges and usage. Recheck destruction, mapping and submission state at
queue submission. Consume each command buffer once. Preserve the order
of queue writes relative to submissions. Releasing a name cannot free
storage still used by an encoded operation or a submitted job.

Start with one ordered submission chain per device. Track reads and
writes at whole-resource granularity until finer ranges buy something.
The backend decides how to realize each dependency, including cache
maintenance, tiling and copies. For example, a render followed by a
compute read requires visible tile stores and an explicit dependency
across engines. The common layer never mentions tiles. Keep a slow,
fully serialized mode as a debugging reference while adding overlap.

### The compiler and the hardware backend

Implement the [WGSL](https://www.w3.org/TR/WGSL/) in the fixture corpus
in increasing steps. Parse and type check, resolve constants, calculate
host-shareable layouts, validate stage interfaces and uniformity, then
lower to typed blocks with explicit control flow, address spaces,
resource bindings, memory effects and source spans. Preserve bounds
information through lowering. Give the compiler a pipeline layout and
entry point, and return diagnostics with line and column, a binding
description and code. Compare reflected bindings against the recorder.
Use the same compiler functions for offline tests and runtime compilation.

The first target owns V3D 7.1 instruction selection, register allocation,
scheduling, branch delays, uniforms, texture requests, varying
interpolation, tile memory and packet encoding. Build an assembler and
an independent decoder for the instructions and packets we emit. Keep
field definitions beside their source references. Verify the installed
revision before submitting. Use [Mesa's V3D implementation](https://docs.mesa3d.org/drivers/v3d.html)
as a behavioral reference and keep third-party code out of the cell.
Start with reviewed fixed programs for driver tests. They cannot satisfy
the runtime compilation milestone.

Compile in bounded steps between queue turns. Initially cache only
within the device lifetime, keyed by source, entry point, constants,
layout, relevant pipeline state, compiler revision and target revision.
Bound cache memory. A cold run must exercise the compiler. Add a worker
only after measuring compile stalls. Any worker without device authority
must return data the trusted driver can independently check.

## 3. Device authority and Linux

**The safety decision comes first.** Linux V3D maps buffer objects into
[one shared 4 GiB GPU address space](https://docs.kernel.org/gpu/v3d.html).
Verify that in the pinned kernel's `drivers/gpu/drm/v3d/v3d_mmu.c`.
A separate render file per client, a list of buffers on a submit or
EL0 process isolation cannot constrain arbitrary shader addresses.
Treat the device cell's validator, compiler, command builder and broker
as trusted system code. A bug in them can cross streams.

Start on an isolated test image with only fixed test inputs and no
personal store. Keep arbitrary clients disabled until the review in
N6. Even the compositor can consume untrusted scene and image data.
A successful Home demonstration alone cannot qualify this driver.

### Boot and privilege

Have Bedrock start a small freestanding Linux broker with one verified
[render node](https://docs.kernel.org/gpu/drm-uapi.html), a private
memory export and a wake socket. Verify driver
name, device identity, revision and required kernel features. Close
unrelated descriptors, drop privileges and restrict operations to that
device and transport. No primary DRM node, modesetting, network or store
access. The broker owns every Linux handle and pointer. Bedrock never
waits synchronously for an ordinary GPU operation.

For the prototype, reuse the Pi trial's transport. Export just the
pinned pages of the [6 MiB ring](m7.md#3-the-gpu-ring) to the broker
through Linux `udmabuf` and use a socket pair for wakeups. Give this
link a distinct private header, version and message types.
The public GPU ring remains the
relay's interface to a host. On the native path the cell terminates the
wire itself. Stream uploads and downloads larger than a queue in chunks.
Benchmark this copy before designing new shared mappings.

The current root can choose a relay. It must **not** thereby gain raw GPU
authority. Bind the native endpoint and its memory to an image-approved
driver binary and its live incarnation. Bedrock verifies the bytes it
launches, delivers the grant directly, prevents forwarding or aliasing
and revokes it at teardown. Test delegation, writable code replacement,
restart and root substitution. If the existing boot and mapping contracts
cannot enforce this, stop at the standalone test harness until a reviewed
authority change can. An editable driver gets its own explicit test boot.

### A small device protocol

These are proposed operations to add with their first caller. The
broker copies each request and payload into bounded private storage and
checks its size, epoch, sequence, object ownership, ranges and flags.
A stale reply cannot complete work in a new epoch. No cell pointer,
Linux descriptor, arbitrary ioctl number or user-supplied extension
chain crosses the boundary.

| Request | Broker action and reply |
|---|---|
| Open session | Return device revision, limits, supported job kinds, epoch and budgets. Reject a mismatched build or target. |
| Allocate and retire | Create a zeroed buffer object of a checked byte size and use class. Return a generation-tagged ID. Defer release until its last fence. |
| Upload and read | Copy a bounded slice by ID, offset and length. Enforce state, completion and CPU visibility before access. Never expose uninitialized bytes. |
| Submit compute or render | Accept typed target records, referenced IDs, offsets, relocations and predecessor serial. Return an accepted serial or a specific refusal. |
| Complete or lose | Deliver asynchronous success or failure, including the epoch and serial. Stop intake on revocation. Report the first fault and fail outstanding work. |

For V3D, map those onto the pinned Linux
[`v3d_drm.h`](https://github.com/torvalds/linux/blob/master/include/uapi/drm/v3d_drm.h).
Use `GET_PARAM`, `CREATE_BO`, `MMAP_BO` and the returned GPU offsets.
Keep raw addresses in the broker. Patch only known address fields
from checked buffer references. Reconstruct the Linux buffer list
and sync handles locally. Use `SUBMIT_CSD` for compute and `SUBMIT_CL`
for binning and rendering. Chain input and output DRM sync objects,
including cross-engine transitions. Honor the UAPI's cache flush rules.
Poll completion without blocking the cell. Confirm that errors and
reset are observable on the pinned kernel before treating a signaled
fence as success.

Freeze all reachable code, lists, state, uniforms and indirect control
data before submission. Keep those allocations distinct from writable
shader data. Pin them and their transitive references through completion.
Validate patch sites, alignment, spans, descriptor dimensions and
instruction targets. Reject any unrecognized packet. Relocation checks
alone cannot make a program that computes arbitrary addresses safe.

### Isolation, scheduling and recovery

- Prove that every generated load, store, texture access and vertex fetch
  stays in its authorized range, including integer overflow, empty
  bindings and speculative lanes. Implement robust access, initialization
  of partial writes, padding and workgroup memory, and bounded execution.
  Reject unsupported pointer forms, barriers, indirect work and loops
  until safe lowering and termination are demonstrated. Include compiler
  spills and backend-generated accesses in the review.
- Set finite budgets at device open for clients, objects, bytes, compiler
  work, pending replies, submissions and execution time. Charge allocations
  through retirement. Reserve reply space before accepting work. Visit
  ready streams round-robin with bounded work per turn. A stalled reader
  loses its stream after a tested deadline. Limit each job's size because
  fair admission cannot preempt a long running shader.
- A protocol fault closes one stream. An allocation failure has an owner
  and a defined error. A broker crash, reset or missed completion deadline
  loses every device that could have been affected. Stop new submissions,
  revoke the epoch, retain busy storage and report loss. Closing a file
  does not prove DMA has stopped. Reopen only after the kernel establishes
  quiescence. Otherwise quarantine the device until reboot. Do not
  retry a partially executed submission.
- On a [move](concurrency.md#2-what-a-cell-is-so-that-it-can-move),
  deliver device loss. The destination allocates fresh queues and the app
  rebuilds from its source state. Local IDs, fences, compiled code and
  mappings never migrate. Test moves with a map pending and a shared
  frame in flight. The Pi trial's ring export lives to reboot. Until its
  lifetime can be shortened safely, recover with a new boot.

## 4. Development and debugging

Make the smallest failing operation reproducible without booting Home.
Keep one set of G functions and use the Makefile to build test programs
that call them. Host tools can collect and compare results. A Mac should
be sufficient for every step up to physical submission.

| Question | What to capture | How to reproduce |
|---|---|---|
| Did the client and server agree? | Wire pin, initial limits, ordered requests, stream grants and normalized replies | Feed an isolated stream to the native decoder and reference server. Simulate the same close and wake order. |
| Did we record the right work? | Object lifetimes, WGSL with spans, validated passes, binding ranges and dependency edges | Run a checking backend which records operations and lets the test control completion and loss. Compare the first differing pass. |
| Did the compiler change the result? | Typed blocks, target code, disassembly, layouts and fixture inputs | Compare known results with Dawn. Compile twice from cold state. Reduce to a single entry point and binding. |
| Did the device execute it? | Target revision, symbolic buffer references, packets before relocation, waits, errors and pixel or buffer digests | Rebuild fresh objects on the same device revision from reviewed inputs. Stop after each submission and compare readbacks. |

Use a bounded event log correlating boot epoch, stream generation,
request, pass, job, fence and display frame. Log the last accepted
request, last completion and first error. Capture contents only for
explicit test workloads. Keep private pixels, app data and raw machine
addresses out of routine traces. Never submit an imported packet dump.
Revalidate fixtures through the normal entry point. Keep large dumps
under `_build`, with small deterministic regressions in the suite.

**Example.** A glyph vanishes on the Pi. Compare the captured draw and
bound outline range to the reference. If they agree, read back just
the coverage pass. A correct mask narrows the fault to blending, copying
or presentation. An incorrect mask leads to the coverage shader's
disassembly and its input bytes. Repeat with one job in flight. A
failure that disappears points to ordering or visibility. Compare the
final offscreen image before investigating panel rotation.

Run three loops at different costs.

1. **Each edit.** Run parser, layout, compiler, packet and negative
   fixtures with no GPU. Inject partial uploads, backpressure, stale
   completions and reset using a controlled broker. Exercise existing
   [wire tests](../src/tests/wgpu_test.g) against Dawn Null for protocol
   coverage and Metal for output. Null cannot establish rendering.
2. **Each hardware change.** Exercise the same broker with fixed jobs
   on Pi OS in a private session, then run the cell on a disposable
   Garden boot on the real Pi. Keep the normal boot intact. Capture
   serial output from before GPU initialization when available. Before
   unattended runs, demonstrate recovery from a wedged device. A Pi OS
   run cannot qualify Garden's boot, isolation or Display path.
3. **Before promotion.** Run the complete suite on the pinned Garden
   kernel, then on each supported revision. Record board, kernel, page
   size, display mode, cooling, clock state, revisions, cache state and
   exact commands. Exercise cold boot, sustained interaction, service
   failure and return to the known-good image. Repeat from Garden with
   a local driver edit and no developer machine.

## 5. Delivery order

**First change.** Take the square, triangle and blended quads from
[`tests.wgpu_test`](../src/tests/wgpu_test.g). Record their inputs and
expected results through the existing wire. Replay the same requests
twice, assigning fresh stream numbers the second time. Compare replies
by logical object and request, ignoring machine-specific adapter names
and elapsed time. Add one fixture with a bad length between two good
streams. This gives the next server an executable contract before any
change to Bedrock.

The two early unknowns are whether we can reliably program the hardware
and whether we can safely grant that power. Resolve them before building
a general shader compiler. Each row ends in a runnable change or a
decision to stop. The names below refer to this plan only.

| Step | Deliverable | Evidence required to continue |
|---|---|---|
| N0 · Baseline | Freeze the current wire and shader inventory for compute, triangle, two quads, shared canvas and Home. Record the actual adapter limits, required formats, entry points, builtins and readbacks. | Replay current fixtures on the reference backend. Confirm that the capture includes current shaders. Separate compact and full coverage. Identify every unsupported operation before claiming a workload. |
| N1 · Hardware | Standalone broker test, assembler, packet dump and fixed compute job writing a known sequence. Then clear a target and render one triangle with fixed shaders. | Physical Pi results match every expected word and the triangle fixture. Test odd dimensions, row padding, buffer reuse and completion ordering. Stop if job programming, visibility or recovery is unexplained. |
| N2 · Authority | Approve the architecture decision, bind the test driver to one broker and run N1 from the G cell. | A different root, binary or incarnation cannot use or forward the connection. Revocation with work pending survives a clean reboot. Record the human review before adding app inputs. |
| N3 · Client | Integrate the native stream server and checking backend. Replay N0, including async errors, device destruction, share and close. | Run two streams. Malformed frames and a reader that stops cannot stall the other. Exercise every current serializer and reply. No hardware required. |
| N4 · Compute | Compile the square shader at runtime, create bindings, dispatch, copy and map through the real client. | [`tests.wgpu_test`](../src/tests/wgpu_test.g) verifies all 1,048,576 values. Test sizes around group and chunk boundaries, rejected WGSL and loss while mapping. No fixed shader substitution. |
| N5 · Graphics | Implement vertex fetch, coordinate and fragment programs, attachments, texture reads, blending and copy for the test corpus. Extend through the compact paint, outline, backdrop and blend shaders. | Pass triangle, quads and error cases. Compare the captured Home frame to the same renderer configuration. Then boot a sealed, disposable Home workload, exercise touch and keyboard and read back Display. |
| N6 · Isolation | Review code generation, command integrity, grants, resource initialization, quotas, execution bounds and reset. Exercise independent app streams and shared textures in test images. | Meet all isolation gates below. If containment is unproven, keep the native path confined to trusted lab fixtures. Do not distribute it as the app GPU. |
| N7 · Desktop | Exercise Home, the standalone compositor, canvas and compute together. Remove Node, Dawn and Mesa from the candidate image. Measure the remaining copies. | Meet the desktop and performance gates below, reproduce from a clean build, test an update made in Garden and recover from a deliberately failed test boot. |
| N8 · Portability | Add another real hardware target only when one is available. Start with N1 and the same N4 client. | A second driver runs the unchanged square and triangle clients. Document any common interface that actually had to change. A mock proves testability only. |

N1 and N3 can proceed independently after N0. N2 needs N1. N4 joins
N2 and N3. N5 through N7 depend on their predecessor. Begin the safety
work in N1. N6 is the decision point for broadening the workload.
N8 is independent of promoting a single supported device. Review the
remaining cost after N1 and again after N4 using the uncovered shader
and format inventory. The compiler and isolation review carry the
largest uncertainty.

### Qualification gates

**Isolation.** Test malformed lengths, stale IDs, released objects,
cross-stream share attempts, forged grants, overlapping writes, uninitialized
reads, a changed upload after validation, resource exhaustion and loss
during every asynchronous operation. Use a checking backend for unsafe
cases. Only reviewed bounded jobs reach real hardware. Require a written
argument connecting accepted shader constructs and packet encodings to
permitted memory ranges, plus independent review of that argument.
Check that one stream cannot influence another's data or keep it from
making progress under the stated budgets. If V3D cannot meet this bar,
investigate kernel-enforced isolation or a different target before
opening it to apps.

**Correctness.** Follow [M7 section 8](m7.md#8-acceptance). Keep
[`wgpu_limits`](../src/tests/wgpu_limits.g), [`gpu_share`](../src/tests/gpu_share.g)
and [`canvas`](../src/tests/canvas.g) in the matrix. The limits test
asks for subgroups and a 1 GiB binding. Record an unsupported configuration
separately from a pass and keep that workload off the device. Require exact
integer and defined byte results, repeatable triangle output on the
same target, and documented per-test tolerances for floating point and
coverage. Compare like color spaces and shader modes. Check orientation,
all four touch corners, text entry, scrolling, transparent edges, desktop
restart and frame capture. Record unsupported HDR or other features
explicitly. Test their refusals. Keep Mac window and browser checks on
the existing implementations.

**Performance.** Compare native and GLES images on the same board and
workload. Separate compilation, client encode, queue wait, driver work,
GPU completion, readback, rotation and display time. Record cold first
present and warm median, p95, p99 and worst frame times, missed ticks,
busy memory, bytes copied and queue stalls. Include empty submit,
16 MiB upload and map, [`wgpu_bench`](../src/tests/wgpu_bench.g),
scene and input benchmarks. Keep M7's targets of at most one missed tick
in 300 after warm-up, a 4 ms turn for 1,000 rectangles and input latency
no worse than the software control. Report tick to present separately.
Measure actual display cadence independently of GPU completion. Missing
evidence leaves a gate open. Any budget change needs an explicit decision.

**Integration.** Use `gmake` and run `./run.sh _build/tests/hello.bin`
for each platform change. Run window checks with `background=1`.
Measure hello before and after ring, doorbell, scheduling, fault or
mapping changes following the [measurement procedure](measurements/README.md).
Review ABI, authority, launcher and mapping changes separately. Keep
logs out of commits. For a visible change attach before and after
captures. Remove temporary test substitutions as the real paths land.

## 6. Other machines and direct scanout

Select the device at boot and route a client by the endpoint init grants.
One machine may grant its compositor the integrated GPU and a compute
program a discrete GPU. Keep independent budgets, failure domains and
device epochs. Explicitly copy a completed image through an authorized
producer and consumer when devices differ. Never reinterpret another
device's texture handle. Leave cross-device imports unavailable until
a real client needs them.

For example, a Linux AMD target could reuse the stream server, validation,
WGSL front end, recorded passes and test corpus. It would supply its own
instruction selection, register constraints, memory placement, address
space management, queues, packets and DRM submissions. Prove that split
by running the same tests before extracting common driver helpers.
Metal through Dawn and browser WebGPU already demonstrate that the app
contract can survive a different host. Neither needs to implement the
private DRM protocol.

**Scanout is a separate project.** Start only if readback and rotation
measurements justify it. The display owner negotiates a compatible
buffer format, modifier, stride and orientation with the renderer.
Export only a completed frame with explicit acquire synchronization.
Hold the allocation until Display releases it after the flip. Test
capture, failed imports, panel rotation, resize and loss during a flip.
Keep modesetting authority with Display. A compute-only machine needs
no Display and a working GPU never depends on a particular panel.
See the [earlier scanout work](historical/pi-scanout.md).

Promote the native image for an identified board revision only after
N7 and an explicit revision of [decision 6](project.md#3-decisions-with-the-one-reason-that-matters).
Keep a known-good boot choice outside the trial image. Do not silently
switch implementations halfway through a device lifetime. Move accepted
contracts into the permanent graphics, boot and syscall documents as
they land, retain measurement entries and retire this plan on completion.
