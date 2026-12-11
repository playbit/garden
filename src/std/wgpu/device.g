-- std.wgpu.device: GPUDevice's methods. Each returns at once with the object
-- it makes; Dawn reports what it refuses as the device's error (wgpu).

-- DeviceGetQueueTransfer: the device's queue, GPUDevice.queue.
fn getqueue g ref Gpu, device Device -> Queue = {
  room 24
  let h = newid g ObjQueue
  put Make { 24, CmdDeviceGetQueue, device.id, h } 24
  Queue { h.id }
}

-- DeviceCreateBufferTransfer and WGPUBufferDescriptorTransfer.
fn createbuffer g ref Gpu, device Device, desc BufferDescriptor -> Buffer = {
  room 88
  let start = len
  let h = newid g ObjBuffer
  put CreateBuffer { cmd = CmdDeviceCreateBuffer, device = device.id, result = h } 40
  put BufferDesc { label = nolabel (), usage = desc.usage, size = desc.size } 48
  done start
  Buffer { h.id }
}

-- DeviceCreateShaderModuleTransfer, WGPUShaderModuleDescriptorTransfer,
-- the chained WGPUShaderSourceWGSLTransfer and the WGSL source, which
-- Dawn compiles: a module from text made at run time.
fn createshadermodule g ref Gpu, device Device, code str -> ShaderModule = {
  room (72 + pad8 code.len)
  let start = len
  let h = newid g ObjShaderModule
  put Make { cmd = CmdDeviceCreateShaderModule, self = device.id, result = h } 24
  put Labelled { next = 1, label = nolabel () } 24
  put Wgsl { stype = STYPE_SHADER_SOURCE_WGSL, code = Str { 1, u64 code.len } } 24
  text code
  done start
  ShaderModule { h.id }
}

-- DeviceCreateComputePipelineTransfer, WGPUComputePipelineDescriptorTransfer
-- and the entry point's name: the pipeline of module's entrypoint, with
-- the layout "auto", which Dawn derives from the shader and
-- std.wgpu.compute_pipeline.getbindgrouplayout gives.
fn createcomputepipeline g ref Gpu, device Device, module ShaderModule, entrypoint str -> ComputePipeline = createcomputepipelinewith g device PipelineLayout { 0 } module entrypoint

-- createcomputepipeline with layout, one createpipelinelayout made, which
-- the pipelines of a module's entry points that share bind groups share;
-- the zero value is "auto".
fn createcomputepipelinewith g ref Gpu, device Device, layout PipelineLayout, module ShaderModule, entrypoint str -> ComputePipeline = {
  room (88 + pad8 entrypoint.len)
  let start = len
  let h = newid g ObjComputePipeline
  put Make { cmd = CmdDeviceCreateComputePipeline, self = device.id, result = h } 24
  put ComputePipelineDesc { label = nolabel (), layout = layout.id, stage = Stage { module = module.id, entry = Str { 1, u64 entrypoint.len } } } 64
  text entrypoint
  done start
  ComputePipeline { h.id }
}

-- DeviceCreateBindGroupTransfer, WGPUBindGroupDescriptorTransfer and a
-- WGPUBindGroupEntryTransfer per entry. An entry with no buffer says the
-- whole of it for its size, which nothing reads: webgpu.h's default, as
-- Dawn's own client writes it.
fn createbindgroup g ref Gpu, device Device, layout BindGroupLayout, entries view BindGroupEntry -> BindGroup = {
  room (64 + 40 * entries.len)
  let start = len
  let h = newid g ObjBindGroup
  put Make { cmd = CmdDeviceCreateBindGroup, self = device.id, result = h } 24
  put BindGroupDesc { label = nolabel (), layout = layout.id, entries = u64 entries.len } 40
  for e in entries {
    put BindGroupEntryDesc { binding = e.binding, buffer = e.buffer.id, offset = e.offset, size = (if e.buffer.id == 0 then WHOLE_SIZE else e.size), textureview = e.textureview.id } 40
  }
  done start
  BindGroup { h.id }
}

-- DeviceCreateCommandEncoderTransfer, with no descriptor.
fn createcommandencoder g ref Gpu, device Device -> CommandEncoder = {
  room 32
  let h = newid g ObjCommandEncoder
  put MakeDefault { size = 32, cmd = CmdDeviceCreateCommandEncoder, self = device.id, result = h } 32
  CommandEncoder { h.id }
}

-- DeviceCreateTextureTransfer and WGPUTextureDescriptorTransfer.
fn createtexture g ref Gpu, device Device, desc TextureDescriptor -> Texture = {
  room 96
  let start = len
  let h = newid g ObjTexture
  put Make { cmd = CmdDeviceCreateTexture, self = device.id, result = h } 24
  put TextureDesc { label = nolabel (), usage = desc.usage, dimension = DIMENSION_2D, size = desc.size, format = desc.format, miplevels = 1, samples = 1 } 72
  done start
  Texture { h.id }
}

-- DeviceCreateBindGroupLayoutTransfer, WGPUBindGroupLayoutDescriptorTransfer
-- and a WGPUBindGroupLayoutEntryTransfer per entry.
fn createbindgrouplayout g ref Gpu, device Device, entries view BindGroupLayoutEntry -> BindGroupLayout = {
  room (56 + 88 * entries.len)
  let start = len
  let h = newid g ObjBindGroupLayout
  put Make { cmd = CmdDeviceCreateBindGroupLayout, self = device.id, result = h } 24
  put BindGroupLayoutDesc { label = nolabel (), entries = u64 entries.len } 32
  for e in entries {
    put BindGroupLayoutEntryDesc { binding = e.binding, visibility = e.visibility, buffertype = e.buffer, dynamicoffset = (if e.dynamicoffset then 1 else 0), minbindingsize = e.minbindingsize, sampletype = e.texture, textureview = VIEW_2D, storageview = VIEW_2D } 88
  }
  done start
  BindGroupLayout { h.id }
}

-- DeviceCreatePipelineLayoutTransfer, WGPUPipelineLayoutDescriptorTransfer
-- and the bind group layouts' ids, group 0 first.
fn createpipelinelayout g ref Gpu, device Device, layouts view BindGroupLayout -> PipelineLayout = {
  room (64 + pad8 (4 * layouts.len))
  let start = len
  let h = newid g ObjPipelineLayout
  put Make { cmd = CmdDeviceCreatePipelineLayout, self = device.id, result = h } 24
  put PipelineLayoutDesc { label = nolabel (), layouts = u64 layouts.len } 40
  for i in 0..layouts.len { store batch[0..FRAME_MAX] (len + 4 * i) layouts[i].id }
  for i in len + 4 * layouts.len..len + pad8 (4 * layouts.len) { batch[i] = 0 }
  len = len + pad8 (4 * layouts.len)
  done start
  PipelineLayout { h.id }
}

-- DeviceCreateRenderPipelineTransfer, WGPURenderPipelineDescriptorTransfer
-- and what follows it: the pipeline of desc that draws with desc.vertex's
-- entry point vertexentry, whose inputs are buffers, each with the next
-- attributecount of attributes, and desc.fragment's fragmententry, whose
-- outputs go to targets, one a location, each blended with what is there
-- as its blend says.
fn createrenderpipeline g ref Gpu, device Device, desc RenderPipelineDescriptor, vertexentry str, buffers view VertexBufferLayout, attributes view VertexAttribute, fragmententry str, targets view ColorTargetState -> RenderPipeline = {
  var n = 0
  for b in buffers { n = n + int b.attributecount }
  if n != attributes.len then fail "createrenderpipeline: buffers whose attributes are not the attributes given"
  let hasdepth = if let _ = desc.depth then u32 1 else 0
  room (184 + 72 * int hasdepth + pad8 vertexentry.len + 24 * buffers.len + 24 * attributes.len + pad8 fragmententry.len + 48 * targets.len)
  let start = len
  let h = newid g ObjRenderPipeline
  put Make { cmd = CmdDeviceCreateRenderPipeline, self = device.id, result = h } 24
  put RenderPipelineDesc { label = nolabel (), layout = desc.layout.id, vertex = RenderStage { module = desc.vertex.id, entry = Str { 1, u64 vertexentry.len }, count = u64 buffers.len }, primitive = PrimitiveDesc { topology = desc.topology }, hasdepthstencil = hasdepth, multisample = MultisampleDesc { count = 1, mask = UNDEFINED }, hasfragment = 1 } 120
  text vertexentry
  for b in buffers {
    put VertexBufferDesc { stepmode = b.stepmode, arraystride = b.arraystride, attributes = u64 b.attributecount } 24
  }
  for a in attributes {
    put VertexAttributeDesc { format = a.format, offset = a.offset, shaderlocation = a.shaderlocation } 24
  }
  if let d = desc.depth then put DepthDesc { format = d.format, write = (if d.write then 1 else 0), compare = d.compare, readmask = UNDEFINED, writemask = UNDEFINED } 68
  put RenderStage { module = desc.fragment.id, entry = Str { 1, u64 fragmententry.len }, count = u64 targets.len } 40
  text fragmententry
  for t in targets {
    put ColorTargetDesc { format = t.format, hasblend = (if blends t.blend then 1 else 0), writemask = t.writemask } 24
  }
  for t in targets { if blends t.blend then put t.blend 24 }
  done start
  RenderPipeline { h.id }
}

-- Whether a target's blend state is one: the zero value is none, the
-- fragment's output written as it is.
fn blends b BlendState -> bool = b.color.operation != 0 || b.color.srcfactor != 0 || b.color.dstfactor != 0 || b.alpha.operation != 0 || b.alpha.srcfactor != 0 || b.alpha.dstfactor != 0

-- DeviceDestroyTransfer: the device and what was made of it are gone at
-- once. Its loss follows, LOST_DESTROYED, on g.events.
fn destroy g ref Gpu, device Device = {
  room 16
  put Head { 16, CmdDeviceDestroy, device.id } 16
}

-- GPUDevice.lost: returns once the device is lost, which it may already
-- be. The loss is the Lost on g.events, with its reason and Dawn's
-- message.
fn lost g ref Gpu, device Device = {
  if device.id != g.lostdevice then fail "lost: a device other than the connection's"
  flush g
  while !g.lostcame {
    if g.gone != 0 then gone g
    if !take g (nowhere ()) then idle g
  }
}

-- GPUDevice.features and GPUDevice.limits, as Dawn's server said them
-- with the device: the features of FEATURE_ it has, added together, and
-- its limits.
fn features g ref Gpu, device Device -> u64 = {
  if device.id != g.lostdevice then fail "features: a device other than the connection's"
  g.devicefeatures
}

fn limits g ref Gpu, device Device -> Limits = {
  if device.id != g.lostdevice then fail "limits: a device other than the connection's"
  g.devicelimits
}

fn release g ref Gpu, device Device = unregister g ObjDevice device.id
