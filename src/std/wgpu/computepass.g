-- std.wgpu.computepass: GPUComputePassEncoder's methods.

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
