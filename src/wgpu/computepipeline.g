-- wgpu.computepipeline: GPUComputePipeline's methods.

-- ComputePipelineGetBindGroupLayoutTransfer: the layout of the pipeline's
-- group index, of a pipeline made with the layout "auto".
fn getbindgrouplayout g ref Gpu, pipeline ComputePipeline, index u32 -> BindGroupLayout = {
  room g 32;
  let id = newid g OBJ_BIND_GROUP_LAYOUT;
  put GetBindGroupLayout { size = 32, cmd = CMD_COMPUTE_PIPELINE_GET_BIND_GROUP_LAYOUT, self = pipeline.id, index = index, result = Handle { id, 0 } } 32;
  BindGroupLayout { id };
};

fn release g ref Gpu, pipeline ComputePipeline = unregister g OBJ_COMPUTE_PIPELINE pipeline.id;
