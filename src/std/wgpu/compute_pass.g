-- std.wgpu.compute_pass: GPUComputePassEncoder's methods.

-- ComputePassEncoderSetPipelineTransfer.
fn setpipeline g ref Gpu, pass ComputePassEncoder, pipeline ComputePipeline = {
  room 24
  put SetPipeline { 24, CmdComputePassEncoderSetPipeline, pass.id, pipeline.id, 0 } 24
}

-- ComputePassEncoderSetBindGroupTransfer, with no dynamic offsets.
fn setbindgroup g ref Gpu, pass ComputePassEncoder, index u32, group BindGroup = {
  room 32
  put SetBindGroup { 32, CmdComputePassEncoderSetBindGroup, pass.id, index, group.id, 0 } 32
}

-- ComputePassEncoderSetBindGroupTransfer and its dynamic offsets, one for
-- each binding of the group's layout whose dynamicoffset is true, in
-- binding order.
fn setbindgroupwith g ref Gpu, pass ComputePassEncoder, index u32, group BindGroup, offsets slice u32 = {
  let n = 32 + pad8 (4 * offsets.len)
  room n
  put SetBindGroup { u64 n, CmdComputePassEncoderSetBindGroup, pass.id, index, group.id, u64 offsets.len } 32
  for i in 0..offsets.len { store batch[0..FRAME_MAX] (len + 4 * i) offsets[i] }
  for i in len + 4 * offsets.len..len + pad8 (4 * offsets.len) { batch[i] = 0 }
  len = len + pad8 (4 * offsets.len)
}

-- ComputePassEncoderDispatchWorkgroupsTransfer.
fn dispatchworkgroups g ref Gpu, pass ComputePassEncoder, x u32, y u32, z u32 = {
  room 32
  put Dispatch { 32, CmdComputePassEncoderDispatchWorkgroups, pass.id, x, y, z, 0 } 32
}

-- ComputePassEncoderEndTransfer.
fn end g ref Gpu, pass ComputePassEncoder = {
  room 16
  put Head { 16, CmdComputePassEncoderEnd, pass.id } 16
}

fn release g ref Gpu, pass ComputePassEncoder = unregister g ObjComputePassEncoder pass.id
