-- tests.wgpu_limits: a device with the adapter's limits and subgroups
-- (docs/llm_plan.md 4, step 8), a client of the gpu cell. The device is
-- asked for with the adapter's limits as they are and the subgroups
-- feature, as the llm cell's engine asks for it, and the limits it has
-- are printed and checked to be the adapter's. A storage buffer of 1 GiB,
-- eight times what WebGPU's default limits bind, is written with
-- writebuffer 16 MiB at a time, timed from the first write to its work
-- done, each MiB of it numbered in its first two u32s. A compute shader
-- that enables subgroups sums each MiB with subgroupAdd into a u32 of a
-- second buffer, the whole GiB bound at once; the sums are copied to a
-- buffer mapped for reading, read back, and each checked against the sum
-- of what was written there, worked out here. Exits 0 when every sum is
-- right and nothing came on the device's events.
--
-- With vzrun's wgpu=null the Null backend's limits are WebGPU's
-- defaults, so the buffer is the 128 MiB they bind, and nothing runs:
-- the sums are not checked, and what the run shows is that the server
-- took the device's request with its limits and its feature, and every
-- command after it.
-- ./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/wgpu_limits.g.bin
-- ./run.sh gpu=0 wgpu=null _build/apps/gpu.g.bin _build/tests/wgpu_limits.g.bin
-- run: wgpu_limits: the device has the adapter's limits and subgroups: maxBufferSize <n>, maxStorageBufferBindingSize <n>, maxComputeWorkgroupStorageSize <n>, maxComputeInvocationsPerWorkgroup <n>, maxStorageBuffersPerShaderStage <n>
-- run: wgpu_limits: 1024 MiB written with writebuffer in <ms> ms, <GiB/s> GiB/s
-- run: wgpu_limits: 1024 MiB summed a MiB at a time by subgroupAdd over one binding, submitted and done in <us> us: every sum right
-- run: wgpu_limits: ok

const MIB int = 1048576
const GIB int = 1073741824

-- What the buffer is written from, 16 MiB of it at a time.
const SOURCE int = 16777216

-- A workgroup sums a MiB, the one its id says: each of its 256
-- invocations adds 1,024 of the MiB's u32s, 256 apart, and the first of
-- each subgroup adds the subgroup's sum into the MiB's u32 of sums. u32
-- arithmetic, which wraps. The WGSL is src/tests/wgpu_limits.wgsl.
const SUM str = blob "5ZCe35kFcbvHV15wJHBVWh7VVRBqeovWpoPrGoTj1JHr"

fn main startup cap Mailbox = std.wgpu.run startup { g => test g }

fn test g ref std.wgpu.Gpu = {
  use std.wgpu std.wgpu.device std.wgpu.compute_pass std.wgpu.buffer
  let freq = cpuHz ()
  if freq == 0 then fail "CNTFRQ_EL0 is zero"
  let adapter = try wgpu.requestadapter g
  if adapter.features & wgpu.FEATURE_SUBGROUPS == 0 then fail "the adapter has no subgroups"
  let dev = try wgpu.adapter.requestdevicewith g adapter { requiredfeatures = wgpu.FEATURE_SUBGROUPS, requiredlimits = Some adapter.limits }
  if device.features g dev & wgpu.FEATURE_SUBGROUPS == 0 then fail "the device has no subgroups"
  let l = device.limits g dev
  let mine = encode l
  let adapters = encode adapter.limits
  for i in 0..mine.len {
    if mine[i] != adapters[i] then fail "the device's limits are not the adapter's"
  }
  print "wgpu_limits: the device has the adapter's limits and subgroups: maxBufferSize " l.maxbuffersize ", maxStorageBufferBindingSize " l.maxstoragebufferbindingsize ", maxComputeWorkgroupStorageSize " l.maxcomputeworkgroupstoragesize ", maxComputeInvocationsPerWorkgroup " l.maxcomputeinvocationsperworkgroup ", maxStorageBuffersPerShaderStage " l.maxstoragebufferspershaderstage "\n"
  let nothing = adapter.backend == wgpu.BACKEND_NULL
  if nothing then print "wgpu_limits: on Dawn's Null backend, which runs nothing and keeps no contents: what comes back is not checked\n"
  let most = if l.maxstoragebufferbindingsize < l.maxbuffersize then l.maxstoragebufferbindingsize else l.maxbuffersize
  if most < u64 GIB && !nothing then fail "the device's limits bind less than 1 GiB"
  let size = if most < u64 GIB then int most / SOURCE * SOURCE else GIB
  let queue = device.getqueue g dev
  let module = device.createshadermodule g dev SUM
  let pipeline = device.createcomputepipeline g dev module "main"
  let data = device.createbuffer g dev wgpu.BufferDescriptor { u64 size, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
  let sums = device.createbuffer g dev wgpu.BufferDescriptor { 4096, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC }
  let readback = device.createbuffer g dev wgpu.BufferDescriptor { 4096, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  let layout = wgpu.compute_pipeline.getbindgrouplayout g pipeline 0
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = data, size = u64 size }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = sums, size = 4096 }
  let group = device.createbindgroup g dev layout entries[0..2]
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the objects were made"
  quiet g
  let mem = try memcreate SOURCE
  let source = try map mem
  for i in 0..SOURCE / 4 { store source (i * 4) (u32 ((i * 2654435761 + 1) % 4294967296)) }
  var base = arr 16 int
  for j in 0..SOURCE / MIB {
    var sum = 0
    for k in 2..MIB / 4 { sum = sum + int (load u32 source (j * MIB + 4 * k)) }
    base[j] = sum
  }
  let t = cpuTicks ()
  for b in 0..size / SOURCE {
    for j in 0..SOURCE / MIB {
      let m = b * (SOURCE / MIB) + j
      store source (j * MIB) (u32 m)
      store source (j * MIB + 4) (mark m)
    }
    wgpu.queue.writebuffer g queue data (u64 (b * SOURCE)) source
  }
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the writes' work done"
  let wrote = cpuTicks () - t
  let seconds = float wrote / float freq
  print "wgpu_limits: " (size / MIB) " MiB written with writebuffer in " (ms wrote freq) " ms, " (float (int (float size / float GIB / seconds * 100.0)) / 100.0) " GiB/s\n"
  let encoder = device.createcommandencoder g dev
  let pass = wgpu.command_encoder.begincomputepass g encoder
  compute_pass.setpipeline g pass pipeline
  compute_pass.setbindgroup g pass 0 group
  compute_pass.dispatchworkgroups g pass (u32 (size / MIB)) 1 1
  compute_pass.end g pass
  wgpu.command_encoder.copybuffertobuffer g encoder sums 0 readback 0 4096
  let commands = wgpu.command_encoder.finish g encoder
  let s = cpuTicks ()
  wgpu.queue.submit g queue commands
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the sums' work done"
  let summed = cpuTicks () - s
  var out = arr 4096 byte
  if !buffer.mapasync g readback wgpu.MAP_READ 0 4096 out[0..4096] then fail "the sums' readback buffer was not mapped"
  buffer.unmap g readback
  var wrong = 0
  for m in 0..size / MIB {
    let want = (base[m % (SOURCE / MIB)] + m + int (mark m)) % 4294967296
    let got = int (load u32 out[0..4096] (4 * m))
    if got != want then {
      if wrong < 4 && !nothing then print "wgpu_limits: the sum of MiB " m " is " got ", and " want " was written\n"
      wrong = wrong + 1
    }
  }
  print "wgpu_limits: " (size / MIB) " MiB summed a MiB at a time by subgroupAdd over one binding, submitted and done in " (summed * 1000000 / freq) " us: "
  if nothing then print "not checked\n" else if wrong == 0 then print "every sum right\n" else print wrong " sums WRONG\n"
  wgpu.command_buffer.release g commands
  compute_pass.release g pass
  wgpu.command_encoder.release g encoder
  wgpu.bind_group.release g group
  wgpu.bind_group_layout.release g layout
  buffer.release g readback
  buffer.release g sums
  buffer.release g data
  wgpu.compute_pipeline.release g pipeline
  wgpu.shader_module.release g module
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the releases"
  quiet g
  wgpu.queue.release g queue
  device.release g dev
  wgpu.adapter.release g adapter
  if !nothing && wrong != 0 then exit 1
  print "wgpu_limits: ok\n"
}

-- The second u32 of MiB m, beside its number m in the first.
fn mark m int -> u32 = u32 (m * 2246822519 % 4294967296)

-- Nothing on the device's events.
fn quiet g ref std.wgpu.Gpu = select {
  recv g.events message => {
    let e = try message
    print "wgpu_limits: FAILED: the device said "
    std.wgpu.say e
    exit 1
  }
  default => { }
}

fn ms t int, freq int -> int = t * 1000 / freq

fn fail what str = {
  print "wgpu_limits: FAILED: " what "\n"
  exit 1
}
