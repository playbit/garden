-- wgpu.computepass: GPUComputePassEncoder's methods.

-- ComputePassEncoderSetPipelineTransfer.
fn setpipeline g ref Gpu, pass ComputePassEncoder, pipeline ComputePipeline = {
  room g 24;
  put SetPipeline { 24, CMD_COMPUTE_PASS_ENCODER_SET_PIPELINE, pass.id, pipeline.id, 0 } 24;
};

-- ComputePassEncoderSetBindGroupTransfer, with no dynamic offsets.
fn setbindgroup g ref Gpu, pass ComputePassEncoder, index u32, group BindGroup = {
  room g 32;
  put SetBindGroup { 32, CMD_COMPUTE_PASS_ENCODER_SET_BIND_GROUP, pass.id, index, group.id, 0 } 32;
};

-- ComputePassEncoderDispatchWorkgroupsTransfer.
fn dispatchworkgroups g ref Gpu, pass ComputePassEncoder, x u32, y u32, z u32 = {
  room g 32;
  put Dispatch { 32, CMD_COMPUTE_PASS_ENCODER_DISPATCH_WORKGROUPS, pass.id, x, y, z, 0 } 32;
};

-- ComputePassEncoderEndTransfer.
fn end g ref Gpu, pass ComputePassEncoder = {
  room g 16;
  put Head { 16, CMD_COMPUTE_PASS_ENCODER_END, pass.id } 16;
};

fn release g ref Gpu, pass ComputePassEncoder = unregister g OBJ_COMPUTE_PASS_ENCODER pass.id;
