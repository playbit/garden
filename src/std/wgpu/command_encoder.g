-- std.wgpu.command_encoder: GPUCommandEncoder's methods.

-- CommandEncoderBeginComputePassTransfer, with no descriptor.
fn begincomputepass g ref Gpu, encoder CommandEncoder -> ComputePassEncoder = {
  room 32
  let h = newid g ObjComputePassEncoder
  put MakeDefault { size = 32, cmd = CmdCommandEncoderBeginComputePass, self = encoder.id, result = h } 32
  ComputePassEncoder { h.id }
}

-- CommandEncoderBeginRenderPassTransfer, WGPURenderPassDescriptorTransfer
-- and a WGPURenderPassColorAttachmentTransfer per attachment, color
-- attachment 0 first.
fn beginrenderpass g ref Gpu, encoder CommandEncoder, attachments view RenderPassColorAttachment -> RenderPassEncoder = renderpass g encoder attachments None

fn renderpass g ref Gpu, encoder CommandEncoder, attachments view RenderPassColorAttachment, depth opt DepthAttachment -> RenderPassEncoder = {
  let hasdepth = if let _ = depth then u32 1 else 0
  room (72 + 56 * attachments.len + 40 * int hasdepth)
  let start = len
  let h = newid g ObjRenderPassEncoder
  put Make { cmd = CmdCommandEncoderBeginRenderPass, self = encoder.id, result = h } 24
  put RenderPassDesc { label = nolabel (), colors = u64 attachments.len, hasdepthstencil = hasdepth } 48
  for a in attachments {
    put ColorAttachmentDesc { view = a.view.id, depthslice = UNDEFINED, loadop = a.loadop, storeop = a.storeop, clearvalue = a.clearvalue } 56
  }
  if let d = depth then put DepthAttachmentDesc { view = d.view.id, loadop = d.loadop, storeop = d.storeop, clearvalue = d.clearvalue } 40
  done start
  RenderPassEncoder { h.id }
}

-- CommandEncoderClearBufferTransfer: size bytes of buffer from offset
-- zeroed, both multiples of 4.
fn clearbuffer g ref Gpu, encoder CommandEncoder, buffer Buffer, offset u64, size u64 = {
  room 40
  put ClearBuffer { 40, CmdCommandEncoderClearBuffer, encoder.id, buffer.id, 0, offset, size } 40
}

-- CommandEncoderCopyBufferToBufferTransfer.
fn copybuffertobuffer g ref Gpu, encoder CommandEncoder, source Buffer, sourceoffset u64, destination Buffer, destinationoffset u64, size u64 = {
  room 56
  put CopyBufferToBuffer { 56, CmdCommandEncoderCopyBufferToBuffer, encoder.id, source.id, 0, sourceoffset, destination.id, 0, destinationoffset, size } 56
}

-- CommandEncoderCopyTextureToBufferTransfer, its
-- WGPUTexelCopyTextureInfoTransfer, WGPUTexelCopyBufferInfoTransfer and
-- WGPUExtent3DTransfer: size texels of source into destination.
fn copytexturetobuffer g ref Gpu, encoder CommandEncoder, source TexelCopyTextureInfo, destination TexelCopyBufferInfo, size Extent3D = {
  room 80
  put Head { 80, CmdCommandEncoderCopyTextureToBuffer, encoder.id } 16
  put CopyTextureDesc { texture = source.texture.id, miplevel = source.miplevel, origin = source.origin, aspect = ASPECT_ALL } 24
  put CopyBufferDesc { offset = destination.offset, bytesperrow = stride destination.bytesperrow, rowsperimage = stride destination.rowsperimage, buffer = destination.buffer.id } 24
  put size 12
}

-- A copy's bytes a row or rows an image, 0 for WebGPU's undefined.
fn stride n u32 -> u32 = if n == 0 then UNDEFINED else n

-- CommandEncoderFinishTransfer, with no descriptor: the encoder's
-- commands as a command buffer.
fn finish g ref Gpu, encoder CommandEncoder -> CommandBuffer = {
  room 32
  let h = newid g ObjCommandBuffer
  put MakeDefault { size = 32, cmd = CmdCommandEncoderFinish, self = encoder.id, result = h } 32
  CommandBuffer { h.id }
}

fn release g ref Gpu, encoder CommandEncoder = unregister g ObjCommandEncoder encoder.id
