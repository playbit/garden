-- wgpu.commandencoder: GPUCommandEncoder's methods.

-- CommandEncoderBeginComputePassTransfer, with no descriptor.
fn begincomputepass g ref Gpu, encoder CommandEncoder -> ComputePassEncoder = {
  room g 32;
  let id = newid g OBJ_COMPUTE_PASS_ENCODER;
  put MakeDefault { size = 32, cmd = CMD_COMMAND_ENCODER_BEGIN_COMPUTE_PASS, self = encoder.id, result = Handle { id, 0 } } 32;
  ComputePassEncoder { id };
};

-- CommandEncoderBeginRenderPassTransfer, WGPURenderPassDescriptorTransfer
-- and a WGPURenderPassColorAttachmentTransfer per attachment, color
-- attachment 0 first.
fn beginrenderpass g ref Gpu, encoder CommandEncoder, attachments view RenderPassColorAttachment -> RenderPassEncoder = {
  room g (72 + 56 * attachments.len);
  let start = len;
  let id = newid g OBJ_RENDER_PASS_ENCODER;
  put Make { cmd = CMD_COMMAND_ENCODER_BEGIN_RENDER_PASS, self = encoder.id, result = Handle { id, 0 } } 24;
  put RenderPassDesc { label = nolabel (), colors = u64 attachments.len } 48;
  for a in attachments {
    put ColorAttachmentDesc { view = a.view.id, depthslice = UNDEFINED, loadop = a.loadop, storeop = a.storeop, clearvalue = a.clearvalue } 56;
  };
  done start;
  RenderPassEncoder { id };
};

-- CommandEncoderCopyBufferToBufferTransfer.
fn copybuffertobuffer g ref Gpu, encoder CommandEncoder, source Buffer, sourceoffset u64, destination Buffer, destinationoffset u64, size u64 = {
  room g 56;
  put CopyBufferToBuffer { 56, CMD_COMMAND_ENCODER_COPY_BUFFER_TO_BUFFER, encoder.id, source.id, 0, sourceoffset, destination.id, 0, destinationoffset, size } 56;
};

-- CommandEncoderCopyTextureToBufferTransfer, its
-- WGPUTexelCopyTextureInfoTransfer, WGPUTexelCopyBufferInfoTransfer and
-- WGPUExtent3DTransfer: size texels of source into destination.
fn copytexturetobuffer g ref Gpu, encoder CommandEncoder, source TexelCopyTextureInfo, destination TexelCopyBufferInfo, size Extent3D = {
  room g 80;
  put Head { 80, CMD_COMMAND_ENCODER_COPY_TEXTURE_TO_BUFFER, encoder.id } 16;
  put CopyTextureDesc { texture = source.texture.id, miplevel = source.miplevel, origin = source.origin, aspect = ASPECT_ALL } 24;
  put CopyBufferDesc { offset = destination.offset, bytesperrow = stride destination.bytesperrow, rowsperimage = stride destination.rowsperimage, buffer = destination.buffer.id } 24;
  put size 12;
};

-- A copy's bytes a row or rows an image, 0 for WebGPU's undefined.
fn stride n u32 -> u32 = if n == 0 then UNDEFINED else n;

-- CommandEncoderFinishTransfer, with no descriptor: the encoder's
-- commands as a command buffer.
fn finish g ref Gpu, encoder CommandEncoder -> CommandBuffer = {
  room g 32;
  let id = newid g OBJ_COMMAND_BUFFER;
  put MakeDefault { size = 32, cmd = CMD_COMMAND_ENCODER_FINISH, self = encoder.id, result = Handle { id, 0 } } 32;
  CommandBuffer { id };
};

fn release g ref Gpu, encoder CommandEncoder = unregister g OBJ_COMMAND_ENCODER encoder.id;
