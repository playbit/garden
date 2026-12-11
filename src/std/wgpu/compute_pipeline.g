-- std.wgpu.compute_pipeline: GPUComputePipeline's methods.

-- ComputePipelineGetBindGroupLayoutTransfer: the layout of the pipeline's
-- group index, of a pipeline made with the layout "auto".
fn getbindgrouplayout g ref Gpu, pipeline ComputePipeline, index u32 -> BindGroupLayout = {
  room 32
  let h = newid g ObjBindGroupLayout
  put GetBindGroupLayout { size = 32, cmd = CmdComputePipelineGetBindGroupLayout, self = pipeline.id, index = index, result = h } 32
  BindGroupLayout { h.id }
}

fn release g ref Gpu, pipeline ComputePipeline = unregister g ObjComputePipeline pipeline.id
