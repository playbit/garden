-- wgpu.renderpass: GPURenderPassEncoder's methods.

-- RenderPassEncoderSetPipelineTransfer.
fn setpipeline g ref Gpu, pass RenderPassEncoder, pipeline RenderPipeline = {
  room g 24;
  put SetPipeline { 24, CMD_RENDER_PASS_ENCODER_SET_PIPELINE, pass.id, pipeline.id, 0 } 24;
};

-- RenderPassEncoderSetBindGroupTransfer, with no dynamic offsets.
fn setbindgroup g ref Gpu, pass RenderPassEncoder, index u32, group BindGroup = {
  room g 32;
  put SetBindGroup { 32, CMD_RENDER_PASS_ENCODER_SET_BIND_GROUP, pass.id, index, group.id, 0 } 32;
};

-- RenderPassEncoderSetVertexBufferTransfer: size bytes of buffer from
-- offset, WHOLE_SIZE for the rest of it, as the vertex buffer at slot.
fn setvertexbuffer g ref Gpu, pass RenderPassEncoder, slot u32, buffer Buffer, offset u64, size u64 = {
  room g 40;
  put SetVertexBuffer { 40, CMD_RENDER_PASS_ENCODER_SET_VERTEX_BUFFER, pass.id, slot, buffer.id, offset, size } 40;
};

-- RenderPassEncoderDrawTransfer.
fn draw g ref Gpu, pass RenderPassEncoder, vertexcount u32, instancecount u32, firstvertex u32, firstinstance u32 = {
  room g 32;
  put Draw { 32, CMD_RENDER_PASS_ENCODER_DRAW, pass.id, vertexcount, instancecount, firstvertex, firstinstance } 32;
};

-- RenderPassEncoderEndTransfer.
fn end g ref Gpu, pass RenderPassEncoder = {
  room g 16;
  put Head { 16, CMD_RENDER_PASS_ENCODER_END, pass.id } 16;
};

fn release g ref Gpu, pass RenderPassEncoder = unregister g OBJ_RENDER_PASS_ENCODER pass.id;
