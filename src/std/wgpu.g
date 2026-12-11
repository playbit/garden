-- std.wgpu: WebGPU for a cell (docs/m7.md 5), a client of Dawn's wire
-- protocol, dawn_wire, spoken to the gpu cell (src/sys/gpu.g), which relays
-- it to Dawn in vzrun. The names and meanings are WebGPU's, lowercased,
-- since a name of the language is one: an interface's methods are the
-- namespace under this one that is the interface's name, so that
-- device.createBuffer is std.wgpu.device.createbuffer and
-- passEncoder.dispatchWorkgroups is std.wgpu.computepass.dispatchworkgroups;
-- navigator.gpu.requestAdapter is requestadapter here.
--
-- A program runs inside run, which connects to the gpu cell over the boot
-- channel and gives the program's block the connection, a ref Gpu, which
-- every call takes first. A call that makes an object appends its wire
-- command to a batch and returns at once: the object is named by an id
-- this side chooses (Dawn's ObjectHandle). The batch goes to the gpu cell
-- when a call needs an answer, when one writes data or presents, and at
-- flush; it holds a frame of commands (room). The calls that wait,
-- requestadapter, std.wgpu.adapter.requestdevice,
-- std.wgpu.queue.onsubmittedworkdone and std.wgpu.buffer.mapasync, park the
-- program's coroutine until their answer has come, and say whether it
-- was a success. What the device says unasked, the error of a call that
-- returned at once, Dawn's uncaptured error, and its loss, the program
-- reads on a channel of the connection, g.events (Event).
--
-- A program that draws in the window runs inside runsurface instead,
-- which asks for the window's surface as it opens the stream and gives
-- the block the surface beside the connection: std.wgpu.surface configures
-- it, gives the frame's texture and presents it. When to draw is not
-- WebGPU's, and is the window's here (docs/m7.md 6): tick waits for the
-- screen's next tick, which says whether a drawable is there for the
-- frame, wake for the display to wake from its sleep, and g.window says
-- what the surface is as vzrun last said it, its size and whether the
-- display sleeps. A program that has more to wait for than the tick, as
-- the compositor has its clients, asks with asktick, takes the gpu
-- cell's notes from g.rx in a select of its own, hands each to heard and
-- reads the tick with ticked.
--
-- A texture that one program draws and another shows is no object of
-- WebGPU's either, since a page has one device: std.wgpu.shared.
--
-- The layouts are those of Dawn at chromium/7895, GPU_DAWN in cell/gpu.h,
-- from the package's generated WireCmd_autogen.cpp: a command is its
-- Transfer struct, then what the struct points at, each piece padded to
-- 8 bytes, in the order its Serialize function writes them. The first 8
-- bytes of a command are its whole size and the next 4 its number,
-- WireCmd. A rec here is a Transfer struct, field for field, with C's
-- padding written as fields and left 0. The gpu cell says which Dawn it
-- serves, and run refuses another. The bytes were checked against Dawn's
-- own client doing the same job (docs/m7.md 5 says how).
--
-- Ids: a type of object's ids start at 1 and grow by one, which is what
-- Dawn's server takes, and the id of an object that was released is the
-- next object's of its type, at a higher generation (newid), as Dawn's
-- own client has it. A future's id, which the answer brings back, starts
-- at 1 and grows by one, and none is used twice.

-- The connection to the gpu cell, which run makes: the boot channel's
-- two handles, the two queues and where each stands (cell/gpu.h, "A
-- client and the gpu cell"), the device's events, and the state of the
-- wire. Counts of a queue's bytes are ints that never wrap, cut to 32
-- bits in a note.
--
-- events is the program's: the device's errors and its loss, each an
-- Event, in the order they came. The library sends one as it reads it
-- from the gpu cell's frames, which it does inside the calls that wait
-- and while it waits for room, and never waits for the program to take
-- one: an Event that finds the channel full, EVENTS of them unread, is
-- printed and not sent. So a program reads the channel with a select
-- that has a default, after a call that waits, and waits for the loss
-- itself with std.wgpu.device.lost: a recv when nothing is there waits for
-- what nothing will send, which the runtime reports as a deadlock. What
-- the library has read and the program has not when the block run was
-- given returns is printed then. The library reads the gpu cell's frames
-- only while it waits, for an answer or for room in its queue, so what
-- the server says after the last such wait is never read.
--
-- window is the program's too, and changes as the calls that wait read
-- what vzrun says of the surface (Window). surfacedevice is the device
-- the surface was last configured with, which the frame's texture names;
-- lasttick the tick that came last, ticked once it has, asked while a
-- tick asked for has not, and stale when the surface was configured
-- since that tick was asked for. presents counts every present the
-- program sent for the surface, whatever became of the frame, as vzrun
-- counts those it served, modulo 2^32, and tickpresents is vzrun's
-- count as it said lasttick: while the
-- two differ, a frame of the program's was on its way when the tick was
-- said, and the tick says nothing of a drawable for the frame after it
-- (cell/gpu.h, struct gpu_vsync). askedafter is presents as the tick was
-- asked for (early).
--
-- backend, adapterfeatures and adapterlimits are what the last adapter's
-- answer said, which requestadapter gives in its Adapter; devicefeatures
-- and devicelimits what the device's did (std.wgpu.device.limits).
--
-- devicegen is the generation of the connection's device's handle, which
-- a shared texture names its device by, and fresh whether a texture the
-- program shows has had a new picture (std.wgpu.shared).
type Gpu = rec
  tx wchan Note,
  rx rchan Note,
  ours view byte,
  theirs view byte,
  events rchan Event,
  post wchan Event,
  ourhead int,
  ourtail int,
  theirhead int,
  theirtail int,
  toldhead int,
  toldtail int,
  stream u32,
  opened bool,
  gone u32,
  ids arr 32 u32,
  future u64,
  answered u64,
  status u32,
  backend u32,
  adapterfeatures u64,
  adapterlimits Limits,
  devicefeatures u64,
  devicelimits Limits,
  lostfuture u64,
  lostdevice u32,
  lostcame bool,
  chunkat int,
  chunktotal int,
  chunkfuture u64,
  chunkstatus u32,
  chunkdata int,
  chunkdatalen int,
  window Window,
  surfacedevice u32,
  lasttick Tick,
  ticked bool,
  asked bool,
  stale bool,
  presents u32,
  tickpresents u32,
  askedafter u32,
  devicegen u32,
  fresh bool

-- Connects to the gpu cell, whose Channel is this cell's boot capability,
-- opens the stream and runs body with the connection, then sends what the
-- batch still holds: a body that ends the cell with exit sends none of
-- it. The program's own boot endpoint is this one: a program that runs
-- this has no other.
fn run body (fn ref Gpu) = {
  let tx, rx = endpoint Note
  connect tx rx false { g => body g }
}

-- run, with the window's surface: the stream is opened asking for it, and
-- body is given it beside the connection, or None when there is no
-- window or another stream has the surface, which one stream has at a
-- time (docs/m7.md 6). g.window says what it is.
fn runsurface body (fn ref Gpu, opt Surface) = {
  let tx, rx = endpoint Note
  connect tx rx true { g =>
    body g (if g.window.width == 0 then None else Some Surface { SURFACE })
  }
}

-- run, for a program whose Channel to the gpu cell is not its boot
-- channel: one it was given in a message, as the llm cell is by init
-- (cell/llm.h, LLM_GRANT_GPU), its two handles tx and rx. The stream
-- does not ask for the window's surface, which stays the display
-- owner's.
fn runon tx wchan Note, rx rchan Note, body (fn ref Gpu) = connect tx rx false { g => body g }

-- runsurface, for a program whose Channel to the gpu cell is not its
-- boot channel: one it was given in a message, as the compositor is by
-- init (cell/sys.h, SYS_BOOT_GPU_CELL), its two handles tx and rx.
fn runsurfaceon tx wchan Note, rx rchan Note, body (fn ref Gpu, opt Surface) = connect tx rx true { g =>
  body g (if g.window.width == 0 then None else Some Surface { SURFACE })
}

-- What run, runsurface and runsurfaceon do, on the Channel to the gpu cell whose
-- handles are tx and rx, the stream opened with the surface's id when
-- surface is true.
fn connect tx wchan Note, rx rchan Note, surface bool, body (fn ref Gpu) = {
  if !send tx Note { kind = u32 NoteQueue } then fail "the GPU's cell closed this cell's Channel: it refused the client, or there is none (run beside apps/gpu, with gpu=<its cell>)"
  let q = try recv rx
  if q.kind == u32 NoteRefused then {
    print "wgpu: FAILED: the GPU's cell refused this cell a stream: GPU_GONE reason " q.head "\n"
    exit 1
  }
  if q.kind != u32 NoteQueue then fail "the GPU's cell answered with what is not its queues"
  if q.head != DAWN then {
    print "wgpu: FAILED: the GPU's cell serves Dawn " q.head ", and this library is written against " DAWN "\n"
    exit 1
  }
  assert q.mine
  assert q.theirs
  let ours = try map q.mine
  let theirs = try map q.theirs
  if ours.len != QUEUE || theirs.len != QUEUE then fail "queues of another size than GPU_QUEUE"
  let post, events = channel Event EVENTS
  var g = Gpu { tx = tx, rx = rx, ours = ours, theirs = theirs, events = events, post = post, stream = q.stream }
  frame g GPU_OPEN (encode Open { instance = INSTANCE, surface = (if surface then SURFACE else 0) }) "" ""
  while !g.opened {
    if g.gone != 0 then gone g
    if !take g (nowhere ()) then idle g
  }
  body g
  flush g
  var more = true
  while more {
    select {
      recv g.events e => {
        print "wgpu: unread: "
        say e
      }
      default => { more = false }
    }
  }
}

-- The window's surface as vzrun last said it, g.window (cell/gpu.h,
-- struct gpu_surface): its size in the screen's pixels, at which a frame
-- is shown a pixel of it on a pixel of the screen; how many of those the
-- screen has to a point, the Mac's unit of length; the screen's time from
-- tick to tick; and whether the display sleeps, which it does while
-- nothing of the window is shown. Zeros for a stream that has no
-- surface. It changes inside the calls that wait, when the window was
-- resized or moved to a screen of another scale and when it is hidden or
-- shown: a program configures the surface anew at a size that is not the
-- one it has, and draws nothing while the display sleeps.
type Window = rec
  width u32,
  height u32,
  scale u32,
  periodns u32,
  asleep bool,
  modes u32,
  headroom f32

-- Each bit in Window.modes is a complete presentation mode. Headroom is
-- the current screen maximum relative to SDR white. Both are zero without
-- a surface. A headroom change updates g.window even with no tick requested.
type PresentationMode = enum#u32 SdrSrgb#1 | EdrLinearP3#2

-- A tick of the screen, as tick gives it (cell/gpu.h, struct gpu_vsync):
-- count, the screen's refreshes so far, so that two ticks say how many
-- went by between them, and whether a drawable is there for the frame
-- the program draws on the surface next.
type Tick = rec count u64, drawable bool

-- Asks for the screen's next tick and waits for it, sending the batch
-- first, as every call that waits does. A program draws a frame on the
-- surface at a tick that says a drawable, and at one that says none
-- draws nothing and asks again: a frame drawn then is one Dawn refuses.
-- After a configure it asks for a tick before it draws, since one asked
-- for before may have been said before vzrun had the configure. Without
-- a window there is no tick, and the stream ends.
--
-- None when the display sleeps, or goes to sleep before the tick has
-- come: wake waits for it to wake. A tick asked for before the sleep
-- stays asked for and comes after the wake (cell/gpu.h, struct
-- gpu_surface), so it is not asked for again, which could bring a second
-- answer, said before the frame drawn at the first had taken its
-- drawable. One that came while the display slept is not drawn at, and
-- nor is one asked for before a configure, as after a wake with a new
-- size: it is waited for and let go, and the next asked for. So is one
-- that vzrun said before it had every frame the program presented, as
-- one asked for before the program drew a frame can be: its drawable
-- was that frame's (cell/gpu.h, struct gpu_vsync), and the one asked
-- for next is said after the frame. A tick whose count cannot be that
-- of a frame on its way ends the program with a message (early).
fn tick g ref Gpu -> opt Tick = {
  flush g
  if g.window.asleep then return None
  if g.asked && g.stale then {
    while !g.ticked && !g.window.asleep {
      if g.gone != 0 then gone g
      if !take g (nowhere ()) then idle g
    }
    if !g.ticked then return None
  }
  var again = true
  while again {
    if !g.asked then {
      g.ticked = false
      g.stale = false
      g.asked = true
      g.askedafter = g.presents
      frame g GPU_VSYNC "" "" ""
    }
    while !g.ticked && !g.window.asleep {
      if g.gone != 0 then gone g
      if !take g (nowhere ()) then idle g
    }
    again = g.ticked && early g
  }
  if g.ticked then Some g.lasttick else None
}

-- Whether the tick that came was said before vzrun had every frame the
-- program has presented, and so says nothing of a drawable for the frame
-- after them. That can be so only of a tick asked for before the last of
-- those frames. One asked for after it goes to vzrun after it and is said
-- with the program's count (cell/gpu.h, struct gpu_vsync): another count
-- then is vzrun's and this library's apart, as with a vzrun whose ticks
-- say none, of a ring before version 8, and a program that asked again
-- at each such tick would wait for ever with nothing said. It ends here.
fn early g ref Gpu -> bool = {
  if g.tickpresents == g.presents then return false
  if g.askedafter == g.presents then {
    print "wgpu: FAILED: a tick asked for after " g.presents " presents says " g.tickpresents ": vzrun counts the stream's presents otherwise than this library, as one of another version of the ring does\n"
    exit 1
  }
  true
}

-- tick, for a program that waits for more than the gpu cell, in a select
-- of its own, and so cannot wait inside a call of this library: three
-- calls that wait for nothing. asktick asks for the screen's next tick,
-- unless one is asked for and has not come, or the display sleeps, when
-- none would come; the batch goes first, as in tick. The program then
-- waits with g.rx among the cases of its select and gives heard the note
-- that came, and ticked says whether that brought the tick.
fn asktick g ref Gpu = {
  if g.asked || g.window.asleep then return
  flush g
  g.ticked = false
  g.stale = false
  g.asked = true
  g.askedafter = g.presents
  frame g GPU_VSYNC "" "" ""
}

-- A note of the gpu cell's that the program took from g.rx itself: what
-- it says is applied and every frame the gpu cell has sent is taken, so
-- that g.window, what ticked gives and g.events are as the gpu cell last
-- said them.
fn heard g ref Gpu, n Note = {
  note g n
  while take g (nowhere ()) { }
  if g.gone != 0 then gone g
}

-- The tick that came since asktick, given once: None when none has come;
-- for one that was asked for before the surface was last configured,
-- which says nothing of the surface as it is now; for one that came
-- while the display sleeps, said before the sleep was, at which nothing
-- is drawn (tick); and for one that vzrun said before it had every frame
-- the program has presented, which a program that draws a frame while a
-- tick is asked for can be given: the drawable it says was that frame's,
-- and the frame is not yet on the screen. The program asks again in each
-- case, and while the display sleeps asktick asks nothing, so the next
-- ask is at the wake. A tick whose count cannot be that of a frame on
-- its way ends the program with a message (early).
fn ticked g ref Gpu -> opt Tick = {
  if !g.ticked then return None
  g.ticked = false
  if early g || g.stale || g.window.asleep then {
    g.stale = false
    return None
  }
  Some g.lasttick
}

-- Returns once the display is awake, at once when it is: what a program
-- waits for after tick said that it sleeps. g.window is then the
-- surface's size for the wake.
fn wake g ref Gpu = {
  flush g
  while g.window.asleep {
    if g.gone != 0 then gone g
    if !take g (nowhere ()) then idle g
  }
}

-- What a device says unasked, as g.events gives it: an Error, Dawn's
-- uncaptured error, of a call that returned at once, of the kind of
-- GPUErrorType that is ERROR_; or its loss, Lost, for the reason of
-- GPUDeviceLostReason that is LOST_, which comes once. Each with Dawn's
-- message.
type Event = enum Error device Device, kind u32, message arr byte | Lost device Device, reason u32, message arr byte

-- How many Events g.events holds unread.
const EVENTS int = 16

-- An Event as a line, the way this library prints one.
fn say e Event = match e {
  Error d k m => print "device " d.id " error, kind " k ": " m "\n"
  Lost d r m => print "device " d.id " lost, reason " r ": " m "\n"
}

-- An Event to the program, if g.events has room for it, else printed.
fn deliver g ref Gpu, e Event = select {
  send g.post e => { }
  default => {
    print "wgpu: g.events is full, so this is not on it: "
    say e
  }
}

-- InstanceRequestAdapterTransfer and WGPURequestAdapterOptionsTransfer:
-- the adapter of the Metal backend, no other option; vzrun's wgpu=null
-- gives the Null backend's whatever is asked (docs/m7.md 6), which
-- Adapter.backend says. None when Dawn has none to give.
fn requestadapter g ref Gpu -> opt Adapter = {
  room 72
  let start = len
  let future = newfuture g
  let h = newid g ObjAdapter
  put RequestAdapter { cmd = CmdInstanceRequestAdapter, instance = INSTANCE, manager = Handle { INSTANCE, 0 }, future = future, adapter = h, hasoptions = 1 } 48
  put AdapterOptions { backend = BACKEND_METAL } 24
  done start
  if wait g future (nowhere ()) != STATUS_SUCCESS then return None
  Some Adapter { h.id, g.backend, g.adapterfeatures, g.adapterlimits }
}

-- The objects, each named by the id this side gave it.

-- An adapter: the backend it is of, Dawn's WGPUAdapterInfo.backendType,
-- which WebGPU's GPUAdapterInfo does not have: BACKEND_METAL, or
-- BACKEND_NULL, which runs nothing and keeps no contents; and
-- GPUAdapter.features and GPUAdapter.limits, what a device of it can be
-- asked for (std.wgpu.adapter.requestdevicewith): the features of FEATURE_
-- it has, added together, and its limits.
type Adapter = rec
  id u32,
  backend u32,
  features u64,
  limits Limits

type Device = rec id u32
type Queue = rec id u32
type Buffer = rec id u32
type Texture = rec id u32
type TextureView = rec id u32
type ShaderModule = rec id u32
type ComputePipeline = rec id u32
type RenderPipeline = rec id u32
type BindGroupLayout = rec id u32
type PipelineLayout = rec id u32
type BindGroup = rec id u32
type CommandEncoder = rec id u32
type ComputePassEncoder = rec id u32
type RenderPassEncoder = rec id u32
type CommandBuffer = rec id u32

-- The window's surface, which runsurface gives a program: GPUCanvasContext,
-- webgpu.h's WGPUSurface.
type Surface = rec id u32

-- What the calls take: WebGPU's descriptors, as far as this library goes.

-- GPUDeviceDescriptor: the features of FEATURE_ the device has to have,
-- added together, and the limits it has to have, None for WebGPU's
-- defaults, which bind at most 128 MiB of a storage buffer. A program
-- whose buffers are larger asks for the adapter's limits as they are,
-- and one whose shaders enable subgroups for FEATURE_SUBGROUPS.
type DeviceDescriptor = rec requiredfeatures u64, requiredlimits opt Limits

-- GPUFeatureName, the features this library knows: subgroups, which a
-- WGSL shader enables with "enable subgroups;" for subgroupAdd and the
-- other subgroup builtins.
const FEATURE_SUBGROUPS u64 = 1

-- GPUSupportedLimits, WebGPU's limits lowercased, laid out as the wire's
-- WGPULimitsTransfer: next, the transfer's hasNextInChain, and pad and
-- pad2, C's padding before a u64, are fields here and 0.
type Limits = rec
  next u32,
  maxtexturedimension1d u32,
  maxtexturedimension2d u32,
  maxtexturedimension3d u32,
  maxtexturearraylayers u32,
  maxbindgroups u32,
  maxbindgroupsplusvertexbuffers u32,
  maxbindingsperbindgroup u32,
  maxdynamicuniformbuffersperpipelinelayout u32,
  maxdynamicstoragebuffersperpipelinelayout u32,
  maxsampledtexturespershaderstage u32,
  maxsamplerspershaderstage u32,
  maxstoragebufferspershaderstage u32,
  maxstoragetexturespershaderstage u32,
  maxuniformbufferspershaderstage u32,
  pad u32,
  maxuniformbufferbindingsize u64,
  maxstoragebufferbindingsize u64,
  minuniformbufferoffsetalignment u32,
  minstoragebufferoffsetalignment u32,
  maxvertexbuffers u32,
  pad2 u32,
  maxbuffersize u64,
  maxvertexattributes u32,
  maxvertexbufferarraystride u32,
  maxinterstageshadervariables u32,
  maxcolorattachments u32,
  maxcolorattachmentbytespersample u32,
  maxcomputeworkgroupstoragesize u32,
  maxcomputeinvocationsperworkgroup u32,
  maxcomputeworkgroupsizex u32,
  maxcomputeworkgroupsizey u32,
  maxcomputeworkgroupsizez u32,
  maxcomputeworkgroupsperdimension u32,
  maximmediatesize u32

-- GPUBufferDescriptor: size bytes, for what usage says, the BUFFER_ flags
-- added together. Not mapped at creation.
type BufferDescriptor = rec size u64, usage u64

-- GPUBindGroupEntry, the resource at binding: a GPUBufferBinding, size
-- bytes of buffer from offset, or a texture's view, textureview, the
-- other left as its zero value.
type BindGroupEntry = rec
  binding u32,
  buffer Buffer,
  offset u64,
  size u64,
  textureview TextureView

-- GPUBufferUsage.
const BUFFER_MAP_READ u64 = 1

const BUFFER_MAP_WRITE u64 = 2
const BUFFER_COPY_SRC u64 = 4
const BUFFER_COPY_DST u64 = 8
const BUFFER_INDEX u64 = 16
const BUFFER_VERTEX u64 = 32
const BUFFER_UNIFORM u64 = 64
const BUFFER_STORAGE u64 = 128
const BUFFER_INDIRECT u64 = 256

-- GPUMapMode.
const MAP_READ u64 = 1

const MAP_WRITE u64 = 2

-- GPUExtent3D and GPUOrigin3D.
type Extent3D = rec width u32, height u32, depthorarraylayers u32

type Origin3D = rec x u32, y u32, z u32

-- GPUTextureDescriptor: a 2D texture of size and format, for what usage
-- says, the TEXTURE_ flags added together; one mip level, one sample.
type TextureDescriptor = rec size Extent3D, format u32, usage u64

-- GPUTextureUsage.
const TEXTURE_COPY_SRC u64 = 1

const TEXTURE_COPY_DST u64 = 2
const TEXTURE_TEXTURE_BINDING u64 = 4
const TEXTURE_STORAGE_BINDING u64 = 8
const TEXTURE_RENDER_ATTACHMENT u64 = 16

-- GPUTextureFormat: the two this library has drawn into so far, a
-- texture's and the surface's, and one a shader reads whole numbers
-- from, each texel four of 0 to 255.
const FORMAT_RGBA8UNORM u32 = 22

const FORMAT_RGBA8UNORM_SRGB u32 = 23
const FORMAT_RGBA16FLOAT u32 = 40
const FORMAT_RGBA8UINT u32 = 25
const FORMAT_BGRA8UNORM u32 = 27

-- GPUBindGroupLayoutEntry with a GPUBufferBindingLayout or a
-- GPUTextureBindingLayout: binding holds a buffer of the
-- GPUBufferBindingType buffer says, BINDING_, or, buffer 0, a 2D
-- texture of the GPUTextureSampleType texture says, SAMPLE_, seen by
-- the stages visibility says, the STAGE_ flags added together. A buffer
-- is at an offset each setbindgroupwith gives when dynamicoffset, and of
-- minbindingsize bytes at least, 0 for any.
type BindGroupLayoutEntry = rec
  binding u32,
  visibility u64,
  buffer u32,
  dynamicoffset bool,
  minbindingsize u64,
  texture u32

-- GPUBufferBindingType.
const BINDING_UNIFORM u32 = 2

const BINDING_STORAGE u32 = 3
const BINDING_READ_ONLY_STORAGE u32 = 4

-- GPUTextureSampleType: "float", what a texture_2d<f32> a shader loads
-- or filters is.
const SAMPLE_FLOAT u32 = 2

-- GPUShaderStage.
const STAGE_VERTEX u64 = 1

const STAGE_FRAGMENT u64 = 2
const STAGE_COMPUTE u64 = 4

-- GPURenderPipelineDescriptor, what is not of variable size, which
-- std.wgpu.device.createrenderpipeline takes beside it: the layout, the zero
-- value for "auto", the one Dawn derives from the shaders; the modules of
-- the vertex and the fragment stage; and the GPUPrimitiveTopology,
-- TOPOLOGY_, the zero value for triangle-list. An optional depth state selects depth testing.
type RenderPipelineDescriptor = rec
  layout PipelineLayout,
  vertex ShaderModule,
  fragment ShaderModule,
  topology u32,
  depth opt DepthState

type DepthState = rec format u32, write bool, compare u32

const FORMAT_DEPTH24PLUS u32 = 46
const COMPARE_LESS u32 = 2

-- GPUVertexBufferLayout without its attributes, which follow it in the
-- attributes std.wgpu.device.createrenderpipeline takes: attributecount of
-- them for each buffer in turn. The step mode is STEP_, the zero value
-- for vertex.
type VertexBufferLayout = rec arraystride u64, stepmode u32, attributecount u32

-- GPUVertexAttribute, of the GPUVertexFormat that is VERTEX_.
type VertexAttribute = rec format u32, offset u64, shaderlocation u32

-- GPUColorTargetState: a fragment stage's output at its location,
-- written into a target of format through writemask, the COLOR_WRITE_
-- flags added together, blended with what the target holds as blend
-- says, whose zero value is no blending.
type ColorTargetState = rec format u32, writemask u64, blend BlendState

-- GPUBlendState: how a fragment's color and its alpha are each put
-- together with the target's.
type BlendState = rec color BlendComponent, alpha BlendComponent

-- GPUBlendComponent: the fragment's value times srcfactor and the
-- target's times dstfactor, the GPUBlendFactors that are BLEND_, put
-- together by the GPUBlendOperation that is BLENDOP_.
type BlendComponent = rec operation u32, srcfactor u32, dstfactor u32

-- GPUBlendOperation and GPUBlendFactor: what blending a color whose
-- channels are already multiplied by its alpha takes.
const BLENDOP_ADD u32 = 1

const BLEND_ZERO u32 = 1
const BLEND_ONE u32 = 2
const BLEND_ONE_MINUS_SRC_ALPHA u32 = 6

-- GPUPrimitiveTopology.
const TOPOLOGY_TRIANGLE_LIST u32 = 4

-- GPUVertexStepMode.
const STEP_VERTEX u32 = 1

const STEP_INSTANCE u32 = 2

-- GPUVertexFormat: those this library has drawn with so far.
const VERTEX_FLOAT32X2 u32 = 29

const VERTEX_FLOAT32X4 u32 = 31
const VERTEX_UINT32X2 u32 = 33
const VERTEX_UINT32X4 u32 = 35
const VERTEX_SINT32X4 u32 = 39

-- GPUColorWrite.ALL.
const COLOR_WRITE_ALL u64 = 15

-- GPURenderPassColorAttachment: view, cleared to clearvalue first or
-- loaded as it is, by the GPULoadOp that is LOAD_, and what is drawn
-- kept or not, by the GPUStoreOp that is STORE_.
type RenderPassColorAttachment = rec
  view TextureView,
  clearvalue Color,
  loadop u32,
  storeop u32

-- GPUColor.
type Color = rec
  r float,
  g float,
  b float,
  a float

-- GPULoadOp and GPUStoreOp.
const LOAD_LOAD u32 = 1

const LOAD_CLEAR u32 = 2
const STORE_STORE u32 = 1
const STORE_DISCARD u32 = 2

-- GPUTexelCopyTextureInfo: texture's mip level miplevel from origin, all
-- of its aspects.
type TexelCopyTextureInfo = rec texture Texture, miplevel u32, origin Origin3D

-- GPUTexelCopyBufferInfo: buffer from offset, bytesperrow a row and
-- rowsperimage rows an image; 0 for either is WebGPU's undefined.
type TexelCopyBufferInfo = rec
  buffer Buffer,
  offset u64,
  bytesperrow u32,
  rowsperimage u32

-- GPUTexelCopyBufferLayout: texels in bytes the program holds, from
-- offset, bytesperrow a row; 0 is WebGPU's undefined, for one row.
type TexelCopyBufferLayout = rec offset u64, bytesperrow u32

-- GPUCanvasConfiguration, webgpu.h's WGPUSurfaceConfiguration: the
-- surface's textures made by device, of the chosen mode, width by height pixels,
-- for what usage says, the TEXTURE_ flags added together, the zero value
-- for TEXTURE_RENDER_ATTACHMENT; shown over what is behind the window by
-- the WGPUCompositeAlphaMode that is ALPHA_, and at the screen's refresh
-- by the WGPUPresentMode that is PRESENT_, the zero values for webgpu.h's
-- Auto and Undefined, which leave both to Dawn. No view formats.
type SurfaceConfiguration = rec
  device Device,
  mode PresentationMode,
  usage u64,
  width u32,
  height u32,
  alphamode u32,
  presentmode u32

-- WGPUCompositeAlphaMode: the picture opaque, or its colors already
-- multiplied by its alpha, WebGPU's two.
const ALPHA_OPAQUE u32 = 1

const ALPHA_PREMULTIPLIED u32 = 2

-- WGPUPresentMode: FIFO shows every frame presented, each at a refresh of
-- the screen; IMMEDIATE shows a frame at once, torn where the screen was
-- in the middle of a refresh.
const PRESENT_FIFO u32 = 1

const PRESENT_FIFO_RELAXED u32 = 2
const PRESENT_IMMEDIATE u32 = 3
const PRESENT_MAILBOX u32 = 4

-- GPUErrorType: an Error's kind.
const ERROR_VALIDATION u32 = 2

const ERROR_OUT_OF_MEMORY u32 = 3
const ERROR_INTERNAL u32 = 4
const ERROR_UNKNOWN u32 = 5

-- GPUDeviceLostReason, Dawn's: a Lost's reason.
const LOST_UNKNOWN u32 = 1

const LOST_DESTROYED u32 = 2
const LOST_CALLBACK_CANCELLED u32 = 3
const LOST_FAILED_CREATION u32 = 4

-- Dawn's WGPUBackendType, an Adapter's backend.
const BACKEND_NULL u32 = 1

const BACKEND_METAL u32 = 5

-- The rest of a buffer from an offset.
const WHOLE_SIZE u64 = 0xFFFFFFFFFFFFFFFF

-- The connection, below: what run and the calls use, and nothing a
-- program calls.

-- The Dawn this library is written against, GPU_DAWN of cell/gpu.h.
const DAWN u32 = 7895

-- cell/gpu.h: a queue's size, a frame's largest payload, and the bytes a
-- side reads before it says so in a note of its tail alone.
const QUEUE int = 2097152

const FRAME_MAX int = 1048576
const NOTE_TAIL int = 524288
const WRAP int = 4294967296

-- cell/gpu.h, struct gpu_note: kind, the counts, the client's stream and
-- a slot for each of the two capabilities of the answer to NoteQueue.
-- Receive the raw kind so connect and note can diagnose unknown replies.
type Note = rec
  kind u32,
  head u32,
  tail u32,
  stream u32,
  mine opt cap Memory,
  theirs opt cap Memory

type NoteKind = enum#u32 NoteQueue#1 | NoteMoved#2 | NoteRefused#3 | NoteMint#4

-- cell/gpu.h, struct gpu_grant, the answer to a NoteMint on the channel
-- the note brought: the two ends of a Channel to the gpu cell for the
-- cell that waits, the one that sends to it and the one its notes come
-- on; or reason, a GPU_GONE reason there is no stream, and neither.
type Grant = rec
  reason u32,
  pad u32,
  tx opt wchan Note,
  rx opt rchan Note

-- cell/gpu.h's GPU_GONE_NO_SERVICE: no stream to be had.
const GONE_NO_SERVICE u32 = 1

-- A note as a C peer writes it, with its slots' tags.
type NoteBytes = rec
  kind u32,
  head u32,
  tail u32,
  stream u32,
  minetag byte,
  minepad arr 7 byte,
  mine u64,
  theirstag byte,
  theirspad arr 7 byte,
  theirs u64

-- The bytes of a NoteMint (cell/gpu.h, GPU_NOTE_MINT), which a client
-- init named sends the gpu cell by sendraw with the sending handle of
-- the channel on which the cell it vouches for waits for its Grant.
-- name is what the client calls the new stream from then on, by which
-- it shows a texture that stream draws (std.wgpu.shared.show): a number
-- of its own choosing, or 0 for a stream it shows nothing of.
fn mintnote name u32 -> arr byte = encode NoteBytes { kind = u32 NoteMint, stream = name, minetag = 1 }

-- cell/gpu.h, struct gpu_frame, the header before every payload, and the
-- kinds a client sends and is sent.
type Frame = rec size u32, kind u16, stream u16

const GPU_WIRE u16 = 1
const GPU_OPEN u16 = 2
const GPU_VSYNC u16 = 4
const GPU_GONE u16 = 5
const GPU_SURFACE u16 = 6
const GPU_SHARE u16 = 7
const GPU_PRESENT u16 = 8

-- cell/gpu.h, struct gpu_open: the instance's handle, which vzrun
-- injects its own under, and the surface's, under which it injects the
-- window's, 0 for none.
type Open = rec
  instance u32,
  instancegen u32,
  surface u32,
  surfacegen u32

-- cell/gpu.h, struct gpu_share and struct gpu_present.
type Share = rec
  texture Handle,
  device Handle,
  width u32,
  height u32,
  whose u32,
  theirs Handle,
  pad u32

type Present = rec texture u32, pad u32

-- The instance's id, which every request with a future names as its
-- event manager.
const INSTANCE u32 = 1

-- The surface's id, which runsurface opens the stream with.
const SURFACE u32 = 1

-- A frame into this cell's queue, its payload a, then b, then c, the
-- bytes as they are, and zeros to a multiple of 8; when there is a c, a
-- piece of a command that follows its data, zeros to a multiple of 8
-- before it too, which is where the wire has the next piece: waits for
-- room, taking what the gpu cell sends meanwhile (cell/gpu.h asks it of a
-- writer), and says so in a note. A GPU_WIRE frame is whole commands,
-- each a multiple of 8 with its padding, so its size counts the zeros
-- that end the last one: a write command whose data is 4 bytes past a
-- multiple of 8 says it is that much longer than its data.
--
-- What waits is compiled into each place that calls it (docs/lang.md,
-- "Scheduler"), and a program has a call of this, through flush, at
-- every call that sends its batch: one that waits, writes data or
-- presents. So frame, tell and take are each as little as waits,
-- around functions that do the rest: framed, write, due and took.
fn frame g ref Gpu, kind u16, a str, b str, c str = {
  let size = framed a b c
  waitroom g size
  write g kind a b c size
  tell g
}

-- Waits for size bytes of room in the queue, taking what the gpu cell
-- sends meanwhile.
fn waitroom g ref Gpu, size int = {
  while QUEUE - (g.ourhead - g.ourtail) < size {
    if g.gone != 0 then gone g
    let had = took g (nowhere ())
    tell g
    if !had then note g (try recv g.rx)
  }
}

-- The bytes a frame of payload a, b, c takes of the queue, its header
-- and its zeros with it.
fn framed a str, b str, c str -> int = {
  let ab = if c.len == 0 then a.len + b.len else pad8 (a.len + b.len)
  if ab + c.len > FRAME_MAX then fail "a frame larger than GPU_FRAME_MAX"
  8 + pad8 (ab + c.len)
}

-- A frame of size bytes written at the queue's head, which has the
-- room, and the head past it.
fn write g ref Gpu, kind u16, a str, b str, c str, size int = {
  let ab = if c.len == 0 then a.len + b.len else pad8 (a.len + b.len)
  let n = ab + c.len
  let payload = if kind == GPU_WIRE then pad8 n else n
  store g.ours (g.ourhead % QUEUE) Frame { size = u32 payload, kind = kind }
  into g.ours (g.ourhead + 8) a 0 a.len
  into g.ours (g.ourhead + 8 + a.len) b 0 b.len
  for k in 8 + a.len + b.len..8 + ab { g.ours[(g.ourhead + k) % QUEUE] = 0 }
  into g.ours (g.ourhead + 8 + ab) c 0 c.len
  for k in 8 + n..size { g.ours[(g.ourhead + k) % QUEUE] = 0 }
  g.ourhead = g.ourhead + size
}

-- The note that says where the two queues stand, if one is due: the
-- head moved, or NOTE_TAIL bytes are read and not told (cell/gpu.h).
-- send parks the coroutine until the gpu cell has taken the note, so
-- there is never more than one on its way.
fn tell g ref Gpu = {
  if due g then {
    if !send g.tx Note { kind = u32 NoteMoved, head = u32 (g.ourhead % WRAP), tail = u32 (g.theirtail % WRAP) } then fail "a note to the GPU's cell, which is gone"
  }
}

-- Whether a note is due, which is then counted as told.
fn due g ref Gpu -> bool = {
  if g.ourhead == g.toldhead && g.theirtail - g.toldtail < NOTE_TAIL then return false
  g.toldhead = g.ourhead
  g.toldtail = g.theirtail
  true
}

-- Nothing to take: the note that is due, then a sleep until the gpu cell
-- says something.
fn idle g ref Gpu = {
  tell g
  note g (try recv g.rx)
}

-- A note of the gpu cell's: how far it has written its queue and read
-- this cell's.
fn note g ref Gpu, n Note = {
  if n.kind == u32 NoteRefused then {
    print "wgpu: FAILED: the GPU's cell ended this cell's stream: GPU_GONE reason " n.head "\n"
    exit 1
  }
  if n.kind != u32 NoteMoved then fail "a note of the GPU cell's that is not one"
  let head = g.theirhead + (int n.head - g.theirhead % WRAP + WRAP) % WRAP
  let tail = g.ourtail + (int n.tail - g.ourtail % WRAP + WRAP) % WRAP
  if head - g.theirtail > QUEUE || head % 8 != 0 || tail > g.ourhead || tail % 8 != 0 then fail "a note of the GPU cell's that says what no reader and writer do"
  g.theirhead = head
  g.ourtail = tail
}

-- The next frame of the gpu cell's queue taken (took), and the note
-- that is then due sent: false when there is none.
fn take g ref Gpu, into view byte -> bool = {
  if !took g into then return false
  tell g
  true
}

-- The next frame of the gpu cell's queue, read in place, or copied into
-- got when it wraps around the queue's end, and counted as read: false
-- when there is none. into is where a mapped range that arrives goes
-- (std.wgpu.buffer.mapasync).
fn took g ref Gpu, into view byte -> bool = {
  if g.theirhead == g.theirtail then return false
  let o = g.theirtail % QUEUE
  let f = try decode Frame g.theirs[o..o + 8]
  let n = int f.size
  let size = 8 + pad8 n
  if n > FRAME_MAX || size > g.theirhead - g.theirtail then fail "a frame of the GPU cell's that is not one"
  let p = (o + 8) % QUEUE
  if QUEUE - p >= n then {
    arrived g f.kind g.theirs[p..p + n] into
  } else {
    blit got[0..FRAME_MAX] 0 g.theirs p (QUEUE - p)
    blit got[0..FRAME_MAX] (QUEUE - p) g.theirs 0 (n - QUEUE + p)
    arrived g f.kind got[0..n] into
  }
  g.theirtail = g.theirtail + size
  true
}

-- A frame that wraps around the queue's end, put together.
global got arr FRAME_MAX byte

-- Where a frame takes a mapped range when no call waits for one: no
-- bytes, of which a literal is none, since a literal is read-only.
fn nowhere -> view byte = got[0..0]

-- A frame of the gpu cell's, by its kind: the answers of the wire, the
-- answer to the open, the stream's end, a tick, cell/gpu.h's struct
-- gpu_vsync, what the surface is now, which comes at any time once the
-- stream has it, and that a texture the program shows has a new picture.
fn arrived g ref Gpu, kind u16, p view byte, into view byte = {
  if kind == GPU_WIRE then {
    answers g p into
    return
  }
  if kind == GPU_OPEN && !g.opened then {
    g.window = window p
    g.opened = true
    return
  }
  if kind == GPU_GONE && p.len == 8 && load u32 p 0 != 0 then {
    g.gone = load u32 p 0
    return
  }
  if kind == GPU_VSYNC && p.len == 16 then {
    g.lasttick = Tick { load u64 p 0, load u32 p 8 % 2 == 1 }
    g.tickpresents = load u32 p 12
    g.ticked = true
    g.asked = false
    return
  }
  if kind == GPU_SURFACE then {
    let w = window p
    if w.width == 0 then fail "a GPU_SURFACE of no surface"
    g.window = w
    return
  }
  if kind == GPU_PRESENT && p.len == 0 then {
    g.fresh = true
    return
  }
  fail "a frame of the GPU cell's of a kind it does not send"
}

-- cell/gpu.h, struct gpu_surface, as a Window: a width, a height and a
-- scale that are all 0, for no surface, or none 0; the period; and the
-- flags, modes and current EDR headroom.
-- A surface's headroom is a finite binary32 value of at least 1.0.
fn window p str -> Window = {
  if p.len != 28 then fail "invalid surface description size"
  let w = Window { width = load u32 p 0, height = load u32 p 4, scale = load u32 p 16, periodns = load u32 p 8, asleep = load u32 p 12 % 2 == 1, modes = load u32 p 20, headroom = load f32 p 24 }
  if (w.width == 0 || w.height == 0 || w.scale == 0) && (w.width != 0 || w.height != 0 || w.scale != 0) then fail "a surface of no size or no scale"
  let headroombits = load u32 p 24
  if w.width == 0 then {
    if w.modes != 0 || headroombits != 0 then fail "modes or headroom without a surface"
  } else {
    if w.modes == 0 || headroombits < 0x3F800000 || headroombits >= 0x7F800000 then fail "invalid presentation modes or headroom"
  }
  w
}

-- The stream is over: vzrun or the gpu cell ended it, with the reason of
-- cell/gpu.h's GPU_GONE_.
fn gone g ref Gpu = {
  print "wgpu: FAILED: the stream is over: GPU_GONE reason " g.gone "\n"
  exit 1
}

-- What the batch holds goes to the gpu cell: what every call that
-- waits, writes data or presents does first, and a program's to call
-- before its batch is full (room). The commands go as one GPU_WIRE
-- frame, or, when the batch holds frames of other kinds (mark), as one
-- for the commands before each of those, then that frame, in the order
-- they were asked in. It waits once, for the room they all take, which
-- is at most a header for each mark and for the commands before and
-- after it: a program has this at every call that sends its batch, as
-- it has frame.
fn flush g ref Gpu = {
  if len == 0 then return
  waitroom g (len + 8 * (2 * nmarks + 1))
  writebatch g
  tell g
}

-- The batch's frames written at the queue's head, which has the room,
-- and the batch empty. Each piece is a multiple of 8 bytes (put, mark).
fn writebatch g ref Gpu = {
  var pos = 0
  var m = 0
  while pos < len {
    var kind = GPU_WIRE
    var end = len
    if m < nmarks then {
      if marks[m].pos == pos then {
        kind = marks[m].kind
        end = pos + marks[m].size
        m = m + 1
      } else end = marks[m].pos
    }
    write g kind batch[pos..end] "" "" (8 + end - pos)
    pos = end
  }
  len = 0
  nmarks = 0
}

-- The commands not yet sent, whole, back to back, and how many bytes
-- they take.
global batch arr FRAME_MAX byte

global len int

-- The frames in the batch that are no commands of the wire: a GPU_SHARE
-- or a GPU_PRESENT (cell/gpu.h), whose place among the stream's
-- commands is what it means. Its payload is in the batch where it was
-- asked for, a multiple of 8 bytes, and a Mark says where, of what kind
-- and how long, in the batch's order. So asking for one sends nothing
-- and waits for nothing, as appending a command does (room), and flush
-- sends each where it stands.
type Mark = rec pos int, kind u16, size int

const MARKS int = 32

global marks arr MARKS Mark
global nmarks int

-- A frame of kind whose payload is v, of n bytes, a multiple of 8, into
-- the batch at its end. More than MARKS between two calls that send the
-- batch end the program with a message, as more than a frame of
-- commands does.
fn mark kind u16, v, n int = {
  if nmarks == MARKS then fail "more shared textures made, shown and presented in the batch than it holds: a program that asks for that many between two calls that send them calls wgpu.flush between"
  room n
  marks[nmarks] = Mark { len, kind, n }
  nmarks = nmarks + 1
  put v n
}

-- GPU_SHARE: a texture of device, of width by height pixels, under a
-- handle of this side's choosing, which is returned: one the program
-- draws for another to show, with whose 0, or one that shows the
-- texture theirs of the stream this program named whose (mintnote). A
-- connection has one device at a time, and it is that one's.
fn share g ref Gpu, device Device, width u32, height u32, whose u32, theirs Handle -> Handle = {
  if device.id == 0 || device.id != g.lostdevice then fail "a shared texture of a device that is not the connection's"
  let h = newid g ObjTexture
  mark GPU_SHARE Share { texture = h, device = Handle { device.id, g.devicegen }, width = width, height = height, whose = whose, theirs = theirs } 40
  h
}

-- Room for a command of n bytes in the batch, or the program ends with
-- a message. A call that appends a command sends nothing and waits for
-- nothing, so that it is no suspension point: the batch goes where a
-- call waits, writes data or presents, and where a program calls flush,
-- which one that appends more than a frame of commands between two such
-- calls does. (A call that may suspend is a coroutine, which the
-- compiler inlines where it is called, docs/lang.md 4: when every call
-- that makes or encodes was one, each cost a program some 100 KB of C.)
fn room n int = {
  if FRAME_MAX - len < n then fail "more than a frame of commands in the batch: a program that appends that many between two calls that send them calls wgpu.flush between"
}

-- A Transfer struct of n bytes into the batch, and zeros to the next
-- multiple of 8, which is where the wire has the next piece.
fn put v, n int = {
  let m = pad8 n
  store batch[0..FRAME_MAX] len v
  for i in len + n..len + m { batch[i] = 0 }
  len = len + m
}

-- A string's or an array's bytes into the batch, and zeros to the next
-- multiple of 8.
fn text s str = {
  blit batch[0..FRAME_MAX] len s 0 s.len
  for i in len + s.len..len + pad8 s.len { batch[i] = 0 }
  len = len + pad8 s.len
}

-- The size of the command that began at start, into its first 8 bytes.
fn done start int = store batch[0..FRAME_MAX] start (u64 (len - start))

fn pad8 n int -> int = (n + 7) / 8 * 8

-- The handle of a new object of the object kind: an id released before,
-- the last released first, at a generation no object of the kind had
-- yet, which is what Dawn's server asks of an id used again; or the
-- kind's next id, at generation 0.
fn newid g ref Gpu, kind ObjectKind -> Handle = {
  let k = int (u32 kind)
  if spares[k] != 0 && generations[k] != UNDEFINED then {
    spares[k] = spares[k] - 1
    generations[k] = generations[k] + 1
    return Handle { spare[k * SPARES + spares[k]], generations[k] }
  }
  g.ids[k] = g.ids[k] + 1
  Handle { g.ids[k], 0 }
}

-- The ids released and not yet used again, SPARES a kind at most, kind
-- after kind, how many of each, and the last generation an id of each
-- kind was used again at. A program that makes and releases objects
-- every frame so uses the same few ids, and the server's tables, which
-- an id is an index into, stay as they are. An id released when its
-- kind has SPARES is not used again, nor any once a kind's generations
-- are used up, after 2^32 of them: the table then grows by each object
-- made, as it did for every object before ids were used again.
global spare arr 2048 u32

global spares arr 32 int
global generations arr 32 u32

const SPARES int = 64

fn newfuture g ref Gpu -> u64 = {
  g.future = g.future + 1
  g.future
}

-- The batch to the gpu cell, then what it sends until the answer to
-- future has come: its status. A mapped range goes into into.
fn wait g ref Gpu, future u64, into view byte -> u32 = {
  flush g
  while g.answered != future {
    if g.gone != 0 then gone g
    if !take g into then idle g
  }
  g.status
}

-- UnregisterObjectTransfer: this side's reference to the object of the
-- given kind is gone. The wire names the id alone, which the next object
-- of the kind is then made under (newid).
fn unregister g ref Gpu, kind ObjectKind, id u32 = {
  room 24
  put Unregister { 24, CmdUnregisterObject, kind, id, 0 } 24
  let k = int (u32 kind)
  if spares[k] < SPARES then {
    spare[k * SPARES + spares[k]] = id
    spares[k] = spares[k] + 1
  }
}

-- The return commands of a GPU_WIRE frame, whole, back to back.
fn answers g ref Gpu, p str, into view byte = {
  var k = 0
  while k < p.len {
    if p.len - k < 16 then fail "an answer of the server's that does not fit its frame"
    let size = load u64 p k
    if size < 16 || size % 8 != 0 || size > u64 (p.len - k) then fail "an answer of the server's that does not fit its frame"
    answer g p[k..k + int size] into
    k = k + int size
  }
}

-- One return command, by its number. The layouts, each after the size at
-- 0 and the number at 8:
--
-- - The answers to a future, Return*CallbackTransfer: the event manager
--   at 12, the future at 24, the status at 32, the message's
--   WGPUStringViewTransfer at 40, then what each has more, then the
--   message's bytes: at 56 for ReturnQueueWorkDoneCallback and
--   ReturnDeviceLostCallback, whose status is the reason; at 64 for
--   ReturnAdapterRequestDeviceCallback and ReturnBufferMapAsyncCallback,
--   which has the mapped range's length at 56 and its bytes after the
--   message's; at 72 for ReturnInstanceRequestAdapterCallback, whose
--   has_info at 56 says that a WGPUAdapterInfoTransfer follows the
--   message's bytes, with the backend type at its 72, then the info's
--   chain and its four strings' bytes.
-- - After a device's or an adapter's, when it is a success, its limits
--   and features (supported): has_limits at 56 for a device and at 60 for
--   an adapter, and the count of features after it.
-- - ReturnDeviceUncapturedErrorCallback and ReturnDeviceLoggingCallback:
--   the device at 12, the type at 20, the message at 24, its bytes at 40.
--
-- Any other is not read: no call here asks for it.
fn answer g ref Gpu, c str, into view byte = {
  if c.len < 12 then fail "an answer shorter than its command header"
  if let cmd = decode ReplyCommand c[8..12] then dispatch g cmd c into
}

fn dispatch g ref Gpu, cmd ReplyCommand, c str, into view byte = {
  if cmd == ReplyChunked then {
    chunk g c into
    return
  }
  if cmd == ReplyInstanceRequestAdapter then {
    answered g c 72 "requestadapter"
    g.backend = 0
    if g.status != STATUS_SUCCESS then return
    if load u32 c 56 == 0 || load u32 c 60 == 0 then fail "an adapter's answer without its info or its limits"
    let info = 72 + pad8 (message c 40 72).len
    if info + 96 > c.len then fail "an adapter's answer shorter than its info"
    g.backend = load u32 c (info + 72)
    var pos = chain c info (info + 96)
    for k in 0..4 { pos = pos + pad8 (message c (info + 8 + 16 * k) pos).len }
    let limits, features = supported c pos (int (load u32 c 64))
    g.adapterlimits = limits
    g.adapterfeatures = features
    return
  }
  if cmd == ReplyAdapterRequestDevice then {
    answered g c 64 "requestdevice"
    if g.status != STATUS_SUCCESS then return
    if load u32 c 56 == 0 then fail "a device's answer without its limits"
    let limits, features = supported c (64 + pad8 (message c 40 64).len) (int (load u32 c 60))
    g.devicelimits = limits
    g.devicefeatures = features
    return
  }
  if cmd == ReplyQueueWorkDone then {
    answered g c 56 "onsubmittedworkdone"
    return
  }
  if cmd == ReplyBufferMapAsync then {
    answered g c 64 "mapasync"
    let data = 64 + pad8 (message c 40 64).len
    let datalen = load u64 c 56
    if data > c.len || datalen > u64 (c.len - data) || datalen > u64 into.len then fail "a mapped range that does not fit its answer or where it goes"
    blit into 0 c data (int datalen)
    return
  }
  if cmd == ReplyDeviceUncapturedError then {
    if c.len < 40 then fail "an answer shorter than its kind"
    deliver g Error { Device { load u32 c 12 }, load u32 c 20, copy message c 24 40 }
    return
  }
  if cmd == ReplyDeviceLogging then {
    if c.len < 40 then fail "an answer shorter than its kind"
    print "wgpu: device: " (message c 24 40) "\n"
    return
  }
  if cmd == ReplyDeviceLost then {
    if c.len < 56 then fail "an answer shorter than its kind"
    if load u64 c 24 != g.lostfuture || g.lostcame then fail "a device's loss that no device here has to come"
    g.lostcame = true
    deliver g Lost { Device { g.lostdevice }, load u32 c 32, copy message c 40 56 }
    return
  }
}

-- The answer to a future, of a command at least fixed bytes long: its
-- future and status are what wait looks at. A status that is no success
-- is printed with its message.
fn answered g ref Gpu, c str, fixed int, what str = {
  if c.len < fixed then fail "an answer shorter than its kind"
  g.answered = load u64 c 24
  g.status = load u32 c 32
  if g.status != STATUS_SUCCESS then print "wgpu: " what ": status " g.status ": " (message c 40 fixed) "\n"
}

-- The limits at pos of a device's or an adapter's answer, a
-- WGPULimitsTransfer and its chain, then count WGPUFeatureNames, which
-- end the answer: the limits with next 0, as a device's request sends
-- them, and the features as the FEATURE_ bits of those this library
-- knows.
fn supported c str, pos int, count int -> Limits, u64 = {
  if pos + 152 > c.len then fail "an answer shorter than its limits"
  var limits = try decode Limits c[pos..pos + 152]
  let end = chain c pos (pos + 152)
  if c.len - end != pad8 (4 * count) then fail "an answer that its features do not end"
  var features = u64 0
  for i in 0..count {
    if load u32 c (end + 4 * i) == FEATURE_NAME_SUBGROUPS then features = features | FEATURE_SUBGROUPS
  }
  limits.next = 0
  limits.pad = 0
  limits.pad2 = 0
  return limits, features
}

-- Where the chained structs at pos end, which follow the extensible
-- struct at flag when its hasNextInChain, its first field, says so:
-- each a WGPUChainedStructTransfer, its sType and whether another
-- follows, then the rest of it (chained).
fn chain c str, flag int, pos int -> int = {
  var end = pos
  var more = load u32 c flag != 0
  while more {
    let n = chained c end
    more = c[end + 4] != 0
    end = end + n
  }
  end
}

-- The size of the chained struct at pos, by its sType, as Dawn's
-- serializer writes an adapter's info's and limits': 16 bytes, a
-- WGPUChainedStructTransfer and a u32, which all but three are, the
-- WGPUDawnInjectedInvalidSTypeTransfer of one it does not know among
-- them; 24, a WGPUCompatibilityModeLimitsTransfer; and the two with an
-- array, its count at 8: WGPUMemoryHeapInfoTransfers of 16 bytes or
-- WGPUSubgroupMatrixConfigTransfers of 20.
fn chained c str, pos int -> int = {
  if pos + 16 > c.len then fail "a chained struct that does not fit its answer"
  let stype = load u32 c pos
  if stype == STYPE_COMPATIBILITY_MODE_LIMITS then return 24
  if stype != STYPE_MEMORY_HEAPS && stype != STYPE_SUBGROUP_MATRIX_CONFIGS then return 16
  let count = load u64 c (pos + 8)
  if count > u64 c.len then fail "a chained struct that does not fit its answer"
  if stype == STYPE_MEMORY_HEAPS then 16 + 16 * int count else 16 + pad8 (20 * int count)
}

-- The message of a command whose WGPUStringViewTransfer is at view and
-- its bytes at bytes: none when it has no data.
fn message c str, view int, bytes int -> str = {
  if c[view] == 0 then return c[0..0]
  let n = load u64 c (view + 8)
  if bytes > c.len || n > u64 (c.len - bytes) then fail "a message that does not fit its answer"
  c[bytes..bytes + int n]
}

-- ChunkedCommandTransfer: a piece of a command larger than the server
-- writes at once, which for vzrun is GPU_FRAME_MAX (docs/m7.md decision
-- 20): its size and number, an id, the whole command's size at 24, the
-- piece's at 32 and the piece from 40. The pieces come in order. The one
-- command that long here is the answer to a map of more than a frame,
-- and its mapped range goes into into as the pieces come; the head of the
-- answer is in the first.
fn chunk g ref Gpu, c str, into view byte = {
  if c.len < 40 then fail "a chunked command shorter than its header"
  let total = int (load u64 c 24)
  let n = int (load u32 c 32)
  if n > c.len - 40 then fail "a chunked command larger than its frame"
  let piece = c[40..40 + n]
  if g.chunkat == 0 then {
    if n < 64 || int (load u64 piece 0) != total || load u32 piece 8 != u32 ReplyBufferMapAsync then fail "a chunked answer that is not a mapped range"
    g.chunktotal = total
    g.chunkfuture = load u64 piece 24
    g.chunkstatus = load u32 piece 32
    let m = message piece 40 64
    g.chunkdata = 64 + pad8 m.len
    g.chunkdatalen = int (load u64 piece 56)
    if g.chunkdata > n || g.chunkdatalen > total - g.chunkdata || g.chunkdatalen > into.len then fail "a mapped range that does not fit its answer or where it goes"
    if g.chunkstatus != STATUS_SUCCESS then print "wgpu: mapasync: status " g.chunkstatus ": " m "\n"
  } else if total != g.chunktotal then fail "a piece of another chunked command"
  let lo = if g.chunkat > g.chunkdata then g.chunkat else g.chunkdata
  let end = g.chunkat + n
  let hi = if end < g.chunkdata + g.chunkdatalen then end else g.chunkdata + g.chunkdatalen
  if hi > lo then blit into (lo - g.chunkdata) piece (lo - g.chunkat) (hi - lo)
  g.chunkat = end
  if g.chunkat > total then fail "a chunked command longer than it said"
  if g.chunkat == total then {
    g.answered = g.chunkfuture
    g.status = g.chunkstatus
    g.chunkat = 0
  }
}

-- n bytes from src at s into the queue q at the count pos, around its end.
fn into q view byte, pos int, src str, s int, n int = {
  let o = pos % QUEUE
  let first = if QUEUE - o < n then QUEUE - o else n
  blit q o src s first
  blit q 0 src (s + first) (n - first)
}

-- n bytes from src at s to dst at d, a page at a time where there is one.
fn blit dst view byte, d int, src str, s int, n int = {
  var k = 0
  while n - k >= 4096 {
    store dst (d + k) (try decode Page src[s + k..s + k + 4096])
    k = k + 4096
  }
  while k < n {
    dst[d + k] = src[s + k]
    k = k + 1
  }
}

type Page = rec b arr 4096 byte

fn fail what str = {
  print "wgpu: FAILED: " what "\n"
  exit 1
}

-- The wire's records and numbers.

-- Dawn's ObjectHandle.
type Handle = rec id u32, gen u32

-- WGPUStringViewTransfer: whether there is a string, a bool and its
-- padding here, and its length.
type Str = rec has u64, len u64

fn nolabel -> Str = Str { 0, WHOLE_SIZE }

-- A method's command with no more than the object: BufferUnmapTransfer,
-- ComputePassEncoderEndTransfer.
type Head = rec size u64, cmd Command, self u32

-- A command that makes an object from a descriptor that follows it:
-- DeviceCreateShaderModuleTransfer, DeviceCreateComputePipelineTransfer,
-- DeviceCreateBindGroupTransfer, and DeviceGetQueueTransfer with none.
type Make = rec
  size u64,
  cmd Command,
  self u32,
  result Handle

-- A command that makes an object from a descriptor it may leave out, and
-- here does: DeviceCreateCommandEncoderTransfer,
-- CommandEncoderBeginComputePassTransfer, CommandEncoderFinishTransfer.
type MakeDefault = rec
  size u64,
  cmd Command,
  self u32,
  hasdescriptor u32,
  result Handle,
  pad u32

-- A request whose answer brings its future back:
-- QueueOnSubmittedWorkDoneTransfer.
type Ask = rec
  size u64,
  cmd Command,
  self u32,
  manager Handle,
  future u64

-- InstanceRequestAdapterTransfer.
type RequestAdapter = rec
  size u64,
  cmd Command,
  instance u32,
  manager Handle,
  future u64,
  adapter Handle,
  hasoptions u32,
  pad u32

-- WGPURequestAdapterOptionsTransfer.
type AdapterOptions = rec
  next u32,
  featurelevel u32,
  power u32,
  fallback u32,
  backend u32,
  surface u32

-- AdapterRequestDeviceTransfer: the device's future, and the future its
-- loss answers.
type RequestDevice = rec
  size u64,
  cmd Command,
  adapter u32,
  manager Handle,
  future u64,
  device Handle,
  lost u64

-- WGPUDeviceDescriptorTransfer: features is the count of the required
-- features' WGPUFeatureNames that follow it, and haslimits says whether
-- a WGPULimitsTransfer, a Limits, follows them.
type DeviceDesc = rec
  next u32,
  pad u32,
  label Str,
  features u64,
  haslimits u32,
  pad2 u32,
  queue Labelled

-- A descriptor that is a label and nothing else:
-- WGPUQueueDescriptorTransfer, WGPUShaderModuleDescriptorTransfer.
type Labelled = rec next u32, pad u32, label Str

-- DeviceCreateBufferTransfer. The two lengths are of what a memory
-- transfer service says of a mappable buffer's handles; Dawn's default
-- service, which copies a mapping's bytes into the answer, says nothing.
type CreateBuffer = rec
  size u64,
  cmd Command,
  device u32,
  result Handle,
  readhandle u64,
  writehandle u64

-- WGPUBufferDescriptorTransfer.
type BufferDesc = rec
  next u32,
  pad u32,
  label Str,
  usage u64,
  size u64,
  mapped u32,
  pad2 u32

-- WGPUShaderSourceWGSLTransfer, chained to the module's descriptor: the
-- chain's sType and hasNext, then the source's string.
type Wgsl = rec stype u32, hasnext u32, code Str

-- WGPUComputePipelineDescriptorTransfer with its WGPUComputeStateTransfer:
-- the layout 0 is "auto", the one Dawn derives from the shader.
type ComputePipelineDesc = rec
  next u32,
  pad u32,
  label Str,
  layout u32,
  pad2 u32,
  stage Stage

-- WGPUComputeStateTransfer: the module, its entry point's name, which
-- follows the descriptor, and no constants.
type Stage = rec
  next u32,
  module u32,
  entry Str,
  constants u64

-- ComputePipelineGetBindGroupLayoutTransfer and
-- RenderPipelineGetBindGroupLayoutTransfer.
type GetBindGroupLayout = rec
  size u64,
  cmd Command,
  self u32,
  index u32,
  result Handle,
  pad u32

-- WGPUBindGroupDescriptorTransfer, the entries after it.
type BindGroupDesc = rec
  next u32,
  pad u32,
  label Str,
  layout u32,
  pad2 u32,
  entries u64

-- WGPUBindGroupEntryTransfer: a buffer's, with no sampler and no view.
type BindGroupEntryDesc = rec
  next u32,
  binding u32,
  buffer u32,
  pad u32,
  offset u64,
  size u64,
  sampler u32,
  textureview u32

-- ComputePassEncoderSetPipelineTransfer.
type SetPipeline = rec
  size u64,
  cmd Command,
  self u32,
  pipeline u32,
  pad u32

-- ComputePassEncoderSetBindGroupTransfer, with no dynamic offsets.
type SetBindGroup = rec
  size u64,
  cmd Command,
  self u32,
  index u32,
  group u32,
  offsets u64

-- ComputePassEncoderDispatchWorkgroupsTransfer.
type Dispatch = rec
  size u64,
  cmd Command,
  self u32,
  x u32,
  y u32,
  z u32,
  pad u32

-- CommandEncoderClearBufferTransfer.
type ClearBuffer = rec
  size u64,
  cmd Command,
  self u32,
  buffer u32,
  pad u32,
  offset u64,
  clearsize u64

-- CommandEncoderCopyBufferToBufferTransfer.
type CopyBufferToBuffer = rec
  size u64,
  cmd Command,
  self u32,
  source u32,
  pad u32,
  sourceoffset u64,
  destination u32,
  pad2 u32,
  destinationoffset u64,
  copysize u64

-- QueueSubmitTransfer: the command buffers' ids follow it.
type Submit = rec
  size u64,
  cmd Command,
  self u32,
  count u64

-- QueueWriteBufferTransfer: the data follows it.
type WriteBuffer = rec
  size u64,
  cmd Command,
  queue u32,
  buffer u32,
  pad u32,
  offset u64,
  datasize u64

-- BufferMapAsyncTransfer.
type MapAsync = rec
  size u64,
  cmd Command,
  buffer u32,
  manager Handle,
  future u64,
  mode u64,
  offset u64,
  mapsize u64

-- UnregisterObjectTransfer.
type Unregister = rec
  size u64,
  cmd Command,
  kind ObjectKind,
  id u32,
  pad u32

-- WGPUTextureDescriptorTransfer, with no view formats after it.
type TextureDesc = rec
  next u32,
  pad u32,
  label Str,
  usage u64,
  dimension u32,
  size Extent3D,
  format u32,
  miplevels u32,
  samples u32,
  pad2 u32,
  viewformats u64

-- WGPUBindGroupLayoutDescriptorTransfer, the entries after it.
type BindGroupLayoutDesc = rec
  next u32,
  pad u32,
  label Str,
  entries u64

-- WGPUBindGroupLayoutEntryTransfer: a buffer's binding, its
-- WGPUBufferBindingLayoutTransfer from buffernext, then the sampler's,
-- the texture's and the storage texture's, which a type of 0 says are
-- not used, Dawn's BindingNotUsed; their view dimension is WebGPU's
-- default all the same, as Dawn's own client writes it.
type BindGroupLayoutEntryDesc = rec
  next u32,
  binding u32,
  visibility u64,
  arraysize u32,
  pad u32,
  buffernext u32,
  buffertype u32,
  dynamicoffset u32,
  pad2 u32,
  minbindingsize u64,
  samplernext u32,
  samplertype u32,
  texturenext u32,
  sampletype u32,
  textureview u32,
  multisampled u32,
  storagenext u32,
  access u32,
  storageformat u32,
  storageview u32

-- WGPUPipelineLayoutDescriptorTransfer, the bind group layouts' ids after
-- it.
type PipelineLayoutDesc = rec
  next u32,
  pad u32,
  label Str,
  layouts u64,
  immediatesize u32,
  pad2 u32

-- WGPURenderPipelineDescriptorTransfer. What follows it, in the order
-- Dawn's serializer writes it: the vertex stage's entry point's name,
-- its buffers' WGPUVertexBufferLayoutTransfers, each buffer's
-- WGPUVertexAttributeTransfers, buffer after buffer, the fragment
-- stage's RenderStage, its entry point's name and its targets'
-- WGPUColorTargetStateTransfers.
type RenderPipelineDesc = rec
  next u32,
  pad u32,
  label Str,
  layout u32,
  pad2 u32,
  vertex RenderStage,
  primitive PrimitiveDesc,
  hasdepthstencil u32,
  multisample MultisampleDesc,
  hasfragment u32

-- WGPUVertexStateTransfer and WGPUFragmentStateTransfer, which are the
-- same: the module, its entry point's name, no constants, and how many
-- buffers or targets.
type RenderStage = rec
  next u32,
  module u32,
  entry Str,
  constants u64,
  count u64

-- WGPUPrimitiveStateTransfer: the topology, the rest Dawn's defaults.
type PrimitiveDesc = rec
  next u32,
  topology u32,
  stripindexformat u32,
  frontface u32,
  cullmode u32,
  unclippeddepth u32

-- WGPUMultisampleStateTransfer: one sample, every bit of the mask.
type MultisampleDesc = rec
  next u32,
  count u32,
  mask u32,
  alphatocoverage u32

-- WGPUVertexBufferLayoutTransfer.
type VertexBufferDesc = rec
  next u32,
  stepmode u32,
  arraystride u64,
  attributes u64

-- WGPUVertexAttributeTransfer.
type VertexAttributeDesc = rec
  next u32,
  format u32,
  offset u64,
  shaderlocation u32,
  pad u32

-- WGPUColorTargetStateTransfer. The targets' WGPUBlendStateTransfers,
-- which a BlendState is, follow the last target's, one for each that
-- has a blend.
type ColorTargetDesc = rec
  next u32,
  format u32,
  hasblend u32,
  pad u32,
  writemask u64

-- WGPURenderPassDescriptorTransfer, the color attachments after it: no
-- depth or stencil, no occlusion query, no timestamps.
type RenderPassDesc = rec
  next u32,
  pad u32,
  label Str,
  colors u64,
  hasdepthstencil u32,
  occlusionqueryset u32,
  hastimestampwrites u32,
  pad2 u32

-- WGPURenderPassColorAttachmentTransfer, with no resolve target.
type ColorAttachmentDesc = rec
  next u32,
  view u32,
  depthslice u32,
  resolvetarget u32,
  loadop u32,
  storeop u32,
  clearvalue Color

-- RenderPassEncoderSetVertexBufferTransfer.
type SetVertexBuffer = rec
  size u64,
  cmd Command,
  self u32,
  slot u32,
  buffer u32,
  offset u64,
  buffersize u64

-- RenderPassEncoderDrawTransfer.
type Draw = rec
  size u64,
  cmd Command,
  self u32,
  vertexcount u32,
  instancecount u32,
  firstvertex u32,
  firstinstance u32

-- WGPUTexelCopyTextureInfoTransfer.
type CopyTextureDesc = rec
  texture u32,
  miplevel u32,
  origin Origin3D,
  aspect u32

-- WGPUTexelCopyBufferInfoTransfer: its WGPUTexelCopyBufferLayoutTransfer,
-- then the buffer.
type CopyBufferDesc = rec
  offset u64,
  bytesperrow u32,
  rowsperimage u32,
  buffer u32,
  pad u32

-- QueueWriteTextureTransfer and the WGPUTexelCopyTextureInfoTransfer
-- that follows it; the data comes next.
type WriteTexture = rec
  size u64,
  cmd Command,
  queue u32,
  datasize u64,
  destination CopyTextureDesc

-- What follows a writetexture's data: the
-- WGPUTexelCopyBufferLayoutTransfer and the WGPUExtent3DTransfer.
type WriteTextureEnd = rec
  offset u64,
  bytesperrow u32,
  rowsperimage u32,
  writesize Extent3D,
  pad u32

-- WGPUSurfaceConfigurationTransfer, with no view formats after it.
type SurfaceConfigDesc = rec
  next u32,
  device u32,
  format u32,
  pad u32,
  usage u64,
  width u32,
  height u32,
  viewformats u64,
  alphamode u32,
  presentmode u32

-- SurfaceGetCurrentTextureTransfer: the surface, the device it was
-- configured with and the texture's handle.
type GetCurrentTexture = rec
  size u64,
  cmd Command,
  surface u32,
  device u32,
  texture Handle

-- The commands' numbers, WireCmd, counted from ChunkedCommand at 0.
type Command = enum#u32 CmdChunked#0 | CmdAdapterRequestDevice#1 | CmdBufferMapAsync#6 | CmdBufferUnmap#8 | CmdCommandEncoderBeginComputePass#11 | CmdCommandEncoderBeginRenderPass#12 | CmdCommandEncoderClearBuffer#13 | CmdCommandEncoderCopyBufferToBuffer#14 | CmdCommandEncoderCopyTextureToBuffer#16 | CmdCommandEncoderFinish#18 | CmdComputePassEncoderDispatchWorkgroups#27 | CmdComputePassEncoderEnd#29 | CmdComputePassEncoderSetBindGroup#33 | CmdComputePassEncoderSetPipeline#36 | CmdComputePipelineGetBindGroupLayout#39 | CmdDeviceCreateBindGroup#41 | CmdDeviceCreateBindGroupLayout#42 | CmdDeviceCreateBuffer#43 | CmdDeviceCreateCommandEncoder#44 | CmdDeviceCreateComputePipeline#45 | CmdDeviceCreatePipelineLayout#52 | CmdDeviceCreateRenderPipeline#55 | CmdDeviceCreateShaderModule#59 | CmdDeviceCreateTexture#60 | CmdDeviceDestroy#61 | CmdDeviceGetQueue#63 | CmdInstanceRequestAdapter#75 | CmdQueueOnSubmittedWorkDone#81 | CmdQueueSubmit#83 | CmdQueueWriteBuffer#84 | CmdQueueWriteTexture#86 | CmdRenderPassEncoderDraw#105 | CmdRenderPassEncoderEnd#109 | CmdRenderPassEncoderSetBindGroup#118 | CmdRenderPassEncoderSetPipeline#123 | CmdRenderPassEncoderSetVertexBuffer#127 | CmdRenderPipelineGetBindGroupLayout#130 | CmdSurfaceConfigure#139 | CmdSurfaceGetCurrentTexture#140 | CmdSurfacePresent#141 | CmdTextureCreateView#146 | CmdUnregisterObject#152

-- The return commands' numbers, the same count.
type ReplyCommand = enum#u32 ReplyChunked#0 | ReplyAdapterRequestDevice#153 | ReplyBufferMapAsync#154 | ReplyDeviceLogging#157 | ReplyDeviceLost#158 | ReplyDeviceUncapturedError#160 | ReplyInstanceRequestAdapter#161 | ReplyQueueWorkDone#162

-- The wire's ObjectType, for an id's kind and for release.
type ObjectKind = enum#u32 ObjAdapter#0 | ObjBindGroup#1 | ObjBindGroupLayout#2 | ObjBuffer#3 | ObjCommandBuffer#4 | ObjCommandEncoder#5 | ObjComputePipeline#6 | ObjDevice#7 | ObjPipelineLayout#10 | ObjQueue#12 | ObjRenderPipeline#14 | ObjShaderModule#17 | ObjTexture#20 | ObjTextureView#21 | ObjComputePassEncoder#22 | ObjRenderPassEncoder#24

-- webgpu.h's values: the WGSL source's sType, and the success every
-- status has as 1.
const STYPE_SHADER_SOURCE_WGSL u32 = 2

const DIMENSION_2D u32 = 2
const VIEW_2D u32 = 2
const ASPECT_ALL u32 = 1
const UNDEFINED u32 = 0xFFFFFFFF
const STATUS_SUCCESS u32 = 1

-- webgpu.h's WGPUFeatureName of FEATURE_SUBGROUPS, and the sTypes of the
-- chained structs that are not 16 bytes (chained).
const FEATURE_NAME_SUBGROUPS u32 = 0x12

const STYPE_COMPATIBILITY_MODE_LIMITS u32 = 0xF
const STYPE_MEMORY_HEAPS u32 = 0x50013
const STYPE_SUBGROUP_MATRIX_CONFIGS u32 = 0x5003B

-- The depth fields used by a render pass. Undefined stencil operations
-- select the defaults for a depth-only format.
type DepthAttachment = rec
  view TextureView,
  loadop u32,
  storeop u32,
  clearvalue f32

-- chromium/7895 WireCmd_autogen.cpp, WGPUDepthStencilStateTransfer and
-- WGPURenderPassDepthStencilAttachmentTransfer. The two stencil faces each
-- contain four enum words. The wire rounds the first transfer to 72 bytes.
type DepthDesc = rec
  next u32,
  format u32,
  write u32,
  compare u32,
  faces arr 8 u32,
  readmask u32,
  writemask u32,
  bias i32,
  slope f32,
  clamp f32

type DepthAttachmentDesc = rec
  next u32,
  view u32,
  loadop u32,
  storeop u32,
  clearvalue f32,
  readonly u32,
  stencilload u32,
  stencilstore u32,
  stencilclear u32,
  stencilreadonly u32
