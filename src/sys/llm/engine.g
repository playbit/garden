-- sys.llm.engine: the model on the GPU (docs/llm_plan.md 4, step 11),
-- as tools/qwen4/q4.c runs it on Dawn, through std.wgpu and the gpu cell.
-- loadmodel asks for a device with the adapter's limits and subgroups, makes a
-- buffer for each weight selection of sys.llm.ops and uploads its tensors
-- from the model's mapped bytes (sys.llm.MODEL), Q6_K repacked as
-- qwen4.wgsl reads it, and the n-gram table in four groups of heads; then the activation, token, state, KV and parameter buffers, the
-- pipelines of qwen4.wgsl's entry points on one layout of 8 bindings, and
-- a bind group per selection. prefill runs a chunk of the token history
-- (seq) and step a decode step, each on one command buffer whose last
-- command copies the head of I, the token chosen, to a buffer read back:
-- the token never leaves the GPU between steps but to be read. A step
-- started (start) is read back with finish, and the next can be started
-- before, two read buffers apart. The states, KV and pools are of the
-- history's first positions (held), and a prefill or a step goes on from
-- there, whatever chunks made them. A cell has one engine: its objects are
-- globals.

-- The shaders, src/sys/llm/qwen4.wgsl.
const QWEN4 str = blob "954LZE3rXnobopspvAqD9N8rYtGC9pDpbXmUU3UqXRuc"

global dev std.wgpu.Device
global queue std.wgpu.Queue
global weights arr 41 std.wgpu.Buffer
global table arr 4 std.wgpu.Buffer
global act std.wgpu.Buffer
global ints std.wgpu.Buffer
global states std.wgpu.Buffer
global unusedkv std.wgpu.Buffer
global kv arr 10 std.wgpu.Buffer
global pools arr 10 std.wgpu.Buffer
global layout std.wgpu.BindGroupLayout
global capacity int
global bindinglimit u64
global deltas std.wgpu.Buffer
global params std.wgpu.Buffer
global reads arr 2 std.wgpu.Buffer
global groups arr 45 std.wgpu.BindGroup
global pipelines arr 42 std.wgpu.ComputePipeline

-- The token history: the id at each position, little-endian u32s, which
-- prefill reads; the caller writes it (settoken).
const SEQ_BYTES int = ops.MAX_CTX * 4

global seq arr SEQ_BYTES byte

-- The positions of the history that the GPU's states, KV and pools are of.
global held int

-- Where a run of Q6_K blocks is repacked before its write, and the run's
-- d values.
const STAGE int = 2097152

global stage arr STAGE byte
global dstage arr 20480 byte

-- What the load took: the weights' and the table's upload; the pipelines
-- and the rest. In ns, and the bytes uploaded.
global uploadns int

global buildns int
global uploaded int

-- The bytes of I read back after a prefill or a step: its first 64
-- words, the token chosen at I_ARGMAX.
const READ_I int = 256

global readback arr 256 byte

-- A Q6_K block's ql, qh and scales, which the shaders read as 208-byte
-- blocks, its f16 d apart.
type Body = rec b arr 208 byte

-- The device, its buffers and pipelines, and the model uploaded from the
-- blob, whose header sys.llm.gguf has parsed: false, said, when Dawn has
-- no device or something it was given failed.
fn loadmodel g ref std.wgpu.Gpu -> bool = {
  use std.wgpu
  let adapter = if let a = wgpu.requestadapter g then a else return no "no adapter"
  if adapter.features & wgpu.FEATURE_SUBGROUPS == 0 then return no "the adapter has no subgroups"
  dev = if let d = wgpu.adapter.requestdevicewith g adapter { requiredfeatures = wgpu.FEATURE_SUBGROUPS, requiredlimits = Some adapter.limits } then d else return no "no device with the adapter's limits and subgroups"
  wgpu.adapter.release g adapter
  queue = wgpu.device.getqueue g dev
  ops.place ()
  let limits = wgpu.device.limits g dev
  bindinglimit = limits.maxstoragebufferbindingsize
  if limits.maxbuffersize < bindinglimit then bindinglimit = limits.maxbuffersize
  for l in 0..ops.N_LAYER + 1 {
    if u64 ops.sizes[l] > limits.maxstoragebufferbindingsize then return no "a selection larger than a binding"
  }
  for k in 0..ops.PLE_GROUPS {
    if u64 ops.plebytes[k] > limits.maxstoragebufferbindingsize then return no "a group of the n-gram table larger than a binding"
  }
  let t0 = monotime ()
  upload g
  if !wgpu.queue.onsubmittedworkdone g queue then return no "the upload's work"
  let t1 = monotime ()
  uploadns = (t1 - t0) / 1ns
  build g
  if !wgpu.queue.onsubmittedworkdone g queue then return no "the pipelines' work"
  buildns = (monotime () - t1) / 1ns
  quiet g
}

-- The weights: a buffer for each selection, its tensors written from the
-- blob at the offsets sys.llm.ops.place gave them; then the n-gram table's
-- four groups. The work is waited for after each buffer, so that Dawn's
-- staging of the writes stays a buffer's.
fn upload g ref std.wgpu.Gpu = {
  use std.wgpu
  uploaded = 0
  for l in 0..ops.N_LAYER + 1 {
    weights[l] = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { u64 ops.sizes[l], wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
    for j in 0..ops.npacked[l] {
      let p = ref ops.packed[l * ops.PACKED_MAX + j]
      let t = ref gguf.tensors[p.tensor]
      if t.kind == gguf.Q6_K then repack g weights[l] p.off p.doff t.offset (ops.elements t / 256) else stream g weights[l] p.off t.offset t.size
    }
    let _ = wgpu.queue.onsubmittedworkdone g queue
  }
  let t = ref gguf.tensors[ops.pletensor]
  for k in 0..ops.PLE_GROUPS {
    table[k] = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { u64 ops.plebytes[k], wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
    let first = ops.plefirst[k]
    let end = int (ops.pleoff[4 * k + 3] + ops.plevocab[4 * k + 3])
    stream g table[k] 0 (t.offset + first * ops.PLE_ROW) ((end - first) * ops.PLE_ROW)
    let _ = wgpu.queue.onsubmittedworkdone g queue
  }
}

-- n bytes of the model from src into buffer at dst, written from where
-- they are mapped; a last word that is not whole is written padded with
-- zeros, which the buffer's rounding leaves room for.
fn stream g ref std.wgpu.Gpu, buffer std.wgpu.Buffer, dst int, src int, n int = {
  let whole = n / 4 * 4
  std.wgpu.queue.writebuffer g queue buffer (u64 dst) MODEL[src..src + whole]
  if whole < n then {
    for i in 0..4 { stage[i] = if whole + i < n then MODEL[src + whole + i] else 0 }
    std.wgpu.queue.writebuffer g queue buffer (u64 (dst + whole)) stage[0..4]
  }
  uploaded = uploaded + n
}

-- A Q6_K tensor of nb blocks at src into buffer: each 210-byte block's
-- first 208 bytes at dst, block after block, and its f16 d at ddst, in
-- block order (q4.c, pack_tensor). Runs of an even number of blocks, so
-- that each run's d values start at a multiple of 4.
fn repack g ref std.wgpu.Gpu, buffer std.wgpu.Buffer, dst int, ddst int, src int, nb int = {
  var b = 0
  while b < nb {
    let n = if nb - b < 9984 then nb - b else 9984
    let data = MODEL[src + b * 210..src + (b + n) * 210]
    for j in 0..n {
      let q = j * 210
      store stage[0..STAGE] (j * 208) (try decode Body data[q..q + 208])
      dstage[2 * j] = data[q + 208]
      dstage[2 * j + 1] = data[q + 209]
    }
    let d4 = (2 * n + 3) / 4 * 4
    for i in 2 * n..d4 { dstage[i] = 0 }
    std.wgpu.queue.writebuffer g queue buffer (u64 (dst + b * 208)) stage[0..n * 208]
    std.wgpu.queue.writebuffer g queue buffer (u64 (ddst + b * 2)) dstage[0..d4]
    b = b + n
    uploaded = uploaded + n * 210
  }
}

-- The op lists and their records, the buffers the shaders share, the
-- shader module, the pipelines of its entry points on one layout, and a
-- bind group per weight selection (q4.c, gpu_build and upload_params).
-- Dawn clears a new buffer, so the states start at zero.
fn build g ref std.wgpu.Gpu = {
  use std.wgpu std.wgpu.device
  ops.build ()
  let n = ops.count * 256
  params = device.createbuffer g dev wgpu.BufferDescriptor { u64 n, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  for k in 0..ops.count { store stage[0..STAGE] (k * 256) ops.list[k].p }
  wgpu.queue.writebuffer g queue params 0 stage[0..n]
  let shared = wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST
  act = device.createbuffer g dev wgpu.BufferDescriptor { u64 (ops.A_SIZE * 4), shared + wgpu.BUFFER_COPY_SRC }
  ints = device.createbuffer g dev wgpu.BufferDescriptor { u64 (ops.I_SIZE * 4), shared + wgpu.BUFFER_COPY_SRC }
  states = device.createbuffer g dev wgpu.BufferDescriptor { u64 (ops.S_SIZE * 4), shared }
  unusedkv = device.createbuffer g dev wgpu.BufferDescriptor { 4, shared }
  deltas = device.createbuffer g dev wgpu.BufferDescriptor { u64 ops.D_BYTES, shared }
  for i in 0..2 {
    reads[i] = device.createbuffer g dev wgpu.BufferDescriptor { u64 READ_I, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  }
  let module = device.createshadermodule g dev QWEN4
  var entries = arr 8 wgpu.BindGroupLayoutEntry
  for i in 0..8 {
    entries[i] = wgpu.BindGroupLayoutEntry { binding = u32 i, visibility = wgpu.STAGE_COMPUTE, buffer = wgpu.BINDING_STORAGE }
  }
  entries[0] = wgpu.BindGroupLayoutEntry { binding = 0, visibility = wgpu.STAGE_COMPUTE, buffer = wgpu.BINDING_UNIFORM, dynamicoffset = true, minbindingsize = 256 }
  entries[1].buffer = wgpu.BINDING_READ_ONLY_STORAGE
  entries[6].buffer = wgpu.BINDING_READ_ONLY_STORAGE
  layout = device.createbindgrouplayout g dev entries[0..8]
  var layouts = arr 1 wgpu.BindGroupLayout
  layouts[0] = layout
  let pl = device.createpipelinelayout g dev layouts[0..1]
  for i in 0..ops.PL_N {
    let name = ops.plname i
    if name.len > 0 then pipelines[i] = device.createcomputepipelinewith g dev pl module name
  }
  for l in 0..ops.N_LAYER + 1 {
    if l == ops.N_LAYER || ops.recurrent[l] then groups[l] = group g weights[l] (u64 ops.sizes[l]) states (u64 (ops.S_SIZE * 4)) unusedkv 4
  }
  for k in 0..ops.PLE_GROUPS {
    groups[ops.WSEL_PLE + k] = group g table[k] (u64 ops.plebytes[k]) states (u64 (ops.S_SIZE * 4)) unusedkv 4
  }
  wgpu.pipeline_layout.release g pl
  wgpu.shader_module.release g module
}

-- A bind group of the layout with w bound as W and W4.
fn group g ref std.wgpu.Gpu, w std.wgpu.Buffer, size u64, state std.wgpu.Buffer, statebytes u64, cache std.wgpu.Buffer, cachebytes u64 -> std.wgpu.BindGroup = {
  use std.wgpu
  var e = arr 8 wgpu.BindGroupEntry
  e[0] = wgpu.BindGroupEntry { binding = 0, buffer = params, size = 256 }
  e[1] = wgpu.BindGroupEntry { binding = 1, buffer = w, size = size }
  e[2] = wgpu.BindGroupEntry { binding = 2, buffer = act, size = u64 (ops.A_SIZE * 4) }
  e[3] = wgpu.BindGroupEntry { binding = 3, buffer = ints, size = u64 (ops.I_SIZE * 4) }
  e[4] = wgpu.BindGroupEntry { binding = 4, buffer = state, size = statebytes }
  e[5] = wgpu.BindGroupEntry { binding = 5, buffer = cache, size = cachebytes }
  e[6] = wgpu.BindGroupEntry { binding = 6, buffer = w, size = size }
  e[7] = wgpu.BindGroupEntry { binding = 7, buffer = deltas, size = u64 ops.D_BYTES }
  wgpu.device.createbindgroup g dev layout e[0..8]
}

-- A new history of at most so many positions, of which nothing is held.
fn reset g ref std.wgpu.Gpu, positions int -> bool = {
  held = 0
  room g positions
}

-- Bind histories for this request in chunks of TC positions. A million positions
-- require 2 GiB of KV per attention layer, beyond a single binding for all ten.
-- A new sequence overwrites its KV, four-key ring and completed pools before use.
-- What is held goes on into larger buffers, a layer submitted at a time so that
-- no more than one is there twice. After false, reset starts over.
fn room g ref std.wgpu.Gpu, positions int -> bool = {
  use std.wgpu std.wgpu.device
  if positions < 1 || positions > ops.MAX_CTX then return false
  let asked = (positions + ops.TC - 1) / ops.TC * ops.TC
  let n = if held > 0 && asked < capacity then capacity else asked
  let cachebytes = u64 n * u64 ops.KV_TOKEN_BYTES
  let statebytes = u64 ((ops.S_POOL + n / 4 * 128) * 4)
  if cachebytes > bindinglimit || statebytes > bindinglimit then return false
  if n != capacity then {
    if held == 0 then releasehistory g
    let usage = wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC + wgpu.BUFFER_COPY_DST
    var k = 0
    for l in 0..ops.N_LAYER {
      if ops.recurrent[l] then continue
      let cache = device.createbuffer g dev wgpu.BufferDescriptor { cachebytes, usage }
      let pool = device.createbuffer g dev wgpu.BufferDescriptor { statebytes, usage }
      if held > 0 then {
        let copies = device.createcommandencoder g dev
        wgpu.command_encoder.copybuffertobuffer g copies kv[k] 0 cache 0 (u64 held * u64 ops.KV_TOKEN_BYTES)
        wgpu.command_encoder.copybuffertobuffer g copies pools[k] 0 pool 0 (u64 ((ops.S_POOL + held / 4 * 128) * 4))
        commit g copies
        wgpu.bind_group.release g groups[l]
        wgpu.buffer.release g kv[k]
        wgpu.buffer.release g pools[k]
      }
      kv[k] = cache
      pools[k] = pool
      groups[l] = group g weights[l] (u64 ops.sizes[l]) pools[k] statebytes kv[k] cachebytes
      k = k + 1
    }
    capacity = n
  }
  if held == 0 then {
    let encoder = device.createcommandencoder g dev
    wgpu.command_encoder.clearbuffer g encoder deltas 0 (u64 ops.D_BYTES)
    wgpu.command_encoder.clearbuffer g encoder states 0 (u64 (ops.S_SIZE * 4))
    commit g encoder
  }
  let ok = wgpu.queue.onsubmittedworkdone g queue
  if quiet g && ok then return true
  releasehistory g
  false
}

fn releasehistory g ref std.wgpu.Gpu = {
  use std.wgpu
  held = 0
  if capacity == 0 then return
  var k = 0
  for l in 0..ops.N_LAYER {
    if ops.recurrent[l] then continue
    wgpu.bind_group.release g groups[l]
    wgpu.buffer.release g kv[k]
    wgpu.buffer.release g pools[k]
    k = k + 1
  }
  capacity = 0
  wgpu.flush g
}

-- The token at position i of the history.
fn settoken i int, t u32 = store seq[0..SEQ_BYTES] (4 * i) t

fn token i int -> u32 = load u32 seq[0..SEQ_BYTES] (4 * i)

-- Positions i0 to i0 + nt of the history in one chunk, nt at most TC and
-- i0 what is held; the token after them, the greedy choice of the last's
-- logits (q4.c, step_chunk).
fn prefill g ref std.wgpu.Gpu, i0 int, nt int -> u32 = {
  use std.wgpu.queue std.wgpu
  if nt < 1 || nt > ops.TC || i0 != held || i0 + nt > capacity then fail "a chunk outside the context" i0
  held = i0 + nt
  var head = arr 12 byte
  store head[0..12] 4 (u32 i0)
  store head[0..12] 8 (u32 nt)
  queue.writebuffer g queue ints 0 head[0..12]
  queue.writebuffer g queue ints (u64 (ops.I_TOKS * 4)) seq[4 * i0..4 * (i0 + nt)]
  queue.writebuffer g queue ints (u64 ((ops.I_HIST + i0) * 4)) seq[4 * i0..4 * (i0 + nt)]
  var cp = ops.list[ops.copylast].p
  cp.x = u32 (ops.T_RES + (nt - 1) * ops.HC_DIM)
  queue.writebuffer g queue params (u64 (ops.copylast * 256)) (encode cp)
  let encoder = wgpu.device.createcommandencoder g dev
  let pass = wgpu.command_encoder.begincomputepass g encoder
  run g pass ops.ndec ops.count nt (-1)
  wgpu.compute_pass.end g pass
  submit g encoder 0
  wgpu.compute_pass.release g pass
  finish g 0
}

-- Starts the decode step at position pos, of the token there, which the
-- step before chose and left in I (I_ARGMAX), as the prefill before
-- did: the step's token is read back into read buffer pos % 2, which
-- finish waits for. The position is written before the step's commands,
-- so the step after may be started before this one is finished (q4.c,
-- enc_dec and submit_a, on one command buffer).
fn start g ref std.wgpu.Gpu, pos int = {
  use std.wgpu
  if pos != held || pos >= capacity then fail "a step outside the context" pos
  held = pos + 1
  var w = arr 4 byte
  store w[0..4] 0 (u32 pos)
  wgpu.queue.writebuffer g queue ints (u64 (ops.I_POS * 4)) w[0..4]
  if dense pos then {
    store w[0..4] 0 (u32 0)
    wgpu.queue.writebuffer g queue ints (u64 (ops.I_SELN * 4)) w[0..4]
  }
  let encoder = wgpu.device.createcommandencoder g dev
  let pass = wgpu.command_encoder.begincomputepass g encoder
  run g pass ops.embargmax (ops.embargmax + 1) 1 pos
  run g pass 1 ops.ndec 1 pos
  wgpu.compute_pass.end g pass
  submit g encoder (pos % 2)
  wgpu.compute_pass.release g pass
}

-- The token the step at pos chose, once it is done.
fn finish g ref std.wgpu.Gpu, slot int -> u32 = {
  if !std.wgpu.buffer.mapasync g reads[slot] std.wgpu.MAP_READ 0 (u64 READ_I) readback[0..READ_I] then fail "the readback was not mapped" slot
  std.wgpu.buffer.unmap g reads[slot]
  load u32 readback[0..READ_I] (4 * ops.I_ARGMAX)
}

-- The head of I copied into read buffer slot, then the commands
-- submitted.
fn submit g ref std.wgpu.Gpu, encoder std.wgpu.CommandEncoder, slot int = {
  std.wgpu.command_encoder.copybuffertobuffer g encoder ints 0 reads[slot] 0 (u64 READ_I)
  commit g encoder
}

-- The commands of an encoder submitted.
fn commit g ref std.wgpu.Gpu, encoder std.wgpu.CommandEncoder = {
  use std.wgpu
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g queue commands
  wgpu.command_buffer.release g commands
  wgpu.command_encoder.release g encoder
}

-- Whether attention is dense at a position: fewer than 513 pools of 4,
-- where QSA picks none and its selection is left out (q4.c, qsa_dense).
fn dense pos int -> bool = (pos + 1) / 4 <= 512

-- The ops first to last, last not one of them, into pass, the grids of a
-- chunk's for nt tokens; at a decode step's position pos, -1 for a chunk
-- (q4.c, encode). A chunk of at most 8 tokens runs gemm's records as
-- matrix-vector products.
fn run g ref std.wgpu.Gpu, pass std.wgpu.ComputePassEncoder, first int, last int, nt int, pos int = {
  var cur = -1
  var offset = arr 1 u32
  for k in first..last {
    let o = ref ops.list[k]
    if pos >= 0 && o.pl == ops.PL_MAIN && o.p.op == ops.OP_IDX_SEL && dense pos then continue
    let gemv = o.pl == ops.PL_GEMM && nt <= 8
    let pl = if gemv then ops.PL_GEMV_T else o.pl
    if pl != cur then {
      cur = pl
      std.wgpu.compute_pass.setpipeline g pass pipelines[pl]
    }
    if o.big && nt <= int o.p.t then continue
    offset[0] = u32 (k * 256)
    std.wgpu.compute_pass.setbindgroupwith g pass 0 groups[o.wsel] offset[0..1]
    std.wgpu.compute_pass.dispatchworkgroups g pass (grid o.gxm o.gx nt) (if gemv then 1 else grid o.gym o.gy nt) (if o.gz == 0 then 1 else o.gz)
  }
}

-- A chunk op's grid dimension for nt tokens (q4.c, grid).
fn grid m int, g u32, nt int -> u32 = {
  if m == ops.G_T then return u32 nt
  if m == ops.G_T64 then return u32 ((nt + 63) / 64)
  g
}

-- Whether the device has said nothing since it was asked for: its
-- errors are printed.
fn quiet g ref std.wgpu.Gpu -> bool = {
  var still = true
  var more = true
  while more {
    select {
      recv g.events message => {
        let e = try message
        print "sys.llm.engine: the device said: "
        std.wgpu.say e
        still = false
      }
      default => { more = false }
    }
  }
  still
}

fn no why str -> bool = {
  print "sys.llm.engine: " why "\n"
  false
}

fn fail why str, n int = {
  print "sys.llm.engine: " why " (" n ")\n"
  panic why
}
