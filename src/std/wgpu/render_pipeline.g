-- std.wgpu.render_pipeline: GPURenderPipeline's methods.

-- RenderPipelineGetBindGroupLayoutTransfer: the layout of the pipeline's
-- group index, of a pipeline made with the layout "auto".
fn getbindgrouplayout g ref Gpu, pipeline RenderPipeline, index u32 -> BindGroupLayout = {
  room 32
  let h = newid g ObjBindGroupLayout
  put GetBindGroupLayout { size = 32, cmd = CmdRenderPipelineGetBindGroupLayout, self = pipeline.id, index = index, result = h } 32
  BindGroupLayout { h.id }
}

fn release g ref Gpu, pipeline RenderPipeline = unregister g ObjRenderPipeline pipeline.id
