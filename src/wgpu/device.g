-- wgpu.device: GPUDevice's methods. Each returns at once with the object
-- it makes; Dawn reports what it refuses as the device's error (wgpu).

-- DeviceGetQueueTransfer: the device's queue, GPUDevice.queue.
fn getqueue g ref Gpu, device Device -> Queue = {
  room g 24;
  let id = newid g OBJ_QUEUE;
  put Make { 24, CMD_DEVICE_GET_QUEUE, device.id, Handle { id, 0 } } 24;
  Queue { id };
};

-- DeviceCreateBufferTransfer and WGPUBufferDescriptorTransfer.
fn createbuffer g ref Gpu, device Device, desc BufferDescriptor -> Buffer = {
  room g 88;
  let start = len;
  let id = newid g OBJ_BUFFER;
  put CreateBuffer { cmd = CMD_DEVICE_CREATE_BUFFER, device = device.id, result = Handle { id, 0 } } 40;
  put BufferDesc { label = nolabel (), usage = desc.usage, size = desc.size } 48;
  done start;
  Buffer { id };
};

-- DeviceCreateShaderModuleTransfer, WGPUShaderModuleDescriptorTransfer,
-- the chained WGPUShaderSourceWGSLTransfer and the WGSL source, which
-- Dawn compiles: a module from text made at run time.
fn createshadermodule g ref Gpu, device Device, code view byte -> ShaderModule = {
  room g (72 + pad8 code.len);
  let start = len;
  let id = newid g OBJ_SHADER_MODULE;
  put Make { cmd = CMD_DEVICE_CREATE_SHADER_MODULE, self = device.id, result = Handle { id, 0 } } 24;
  put Labelled { next = 1, label = nolabel () } 24;
  put Wgsl { stype = STYPE_SHADER_SOURCE_WGSL, code = Str { 1, u64 code.len } } 24;
  text code;
  done start;
  ShaderModule { id };
};

-- DeviceCreateComputePipelineTransfer, WGPUComputePipelineDescriptorTransfer
-- and the entry point's name: the pipeline of module's entrypoint, with
-- the layout "auto", which Dawn derives from the shader and
-- wgpu.computepipeline.getbindgrouplayout gives.
fn createcomputepipeline g ref Gpu, device Device, module ShaderModule, entrypoint view byte -> ComputePipeline = {
  room g (88 + pad8 entrypoint.len);
  let start = len;
  let id = newid g OBJ_COMPUTE_PIPELINE;
  put Make { cmd = CMD_DEVICE_CREATE_COMPUTE_PIPELINE, self = device.id, result = Handle { id, 0 } } 24;
  put ComputePipelineDesc { label = nolabel (), stage = Stage { module = module.id, entry = Str { 1, u64 entrypoint.len } } } 64;
  text entrypoint;
  done start;
  ComputePipeline { id };
};

-- DeviceCreateBindGroupTransfer, WGPUBindGroupDescriptorTransfer and a
-- WGPUBindGroupEntryTransfer per entry.
fn createbindgroup g ref Gpu, device Device, layout BindGroupLayout, entries view BindGroupEntry -> BindGroup = {
  room g (64 + 40 * entries.len);
  let start = len;
  let id = newid g OBJ_BIND_GROUP;
  put Make { cmd = CMD_DEVICE_CREATE_BIND_GROUP, self = device.id, result = Handle { id, 0 } } 24;
  put BindGroupDesc { label = nolabel (), layout = layout.id, entries = u64 entries.len } 40;
  for e in entries {
    put BindGroupEntryDesc { binding = e.binding, buffer = e.buffer.id, offset = e.offset, size = e.size } 40;
  };
  done start;
  BindGroup { id };
};

-- DeviceCreateCommandEncoderTransfer, with no descriptor.
fn createcommandencoder g ref Gpu, device Device -> CommandEncoder = {
  room g 32;
  let id = newid g OBJ_COMMAND_ENCODER;
  put MakeDefault { size = 32, cmd = CMD_DEVICE_CREATE_COMMAND_ENCODER, self = device.id, result = Handle { id, 0 } } 32;
  CommandEncoder { id };
};

-- DeviceCreateTextureTransfer and WGPUTextureDescriptorTransfer.
fn createtexture g ref Gpu, device Device, desc TextureDescriptor -> Texture = {
  room g 96;
  let start = len;
  let id = newid g OBJ_TEXTURE;
  put Make { cmd = CMD_DEVICE_CREATE_TEXTURE, self = device.id, result = Handle { id, 0 } } 24;
  put TextureDesc { label = nolabel (), usage = desc.usage, dimension = DIMENSION_2D, size = desc.size, format = desc.format, miplevels = 1, samples = 1 } 72;
  done start;
  Texture { id };
};

-- DeviceCreateBindGroupLayoutTransfer, WGPUBindGroupLayoutDescriptorTransfer
-- and a WGPUBindGroupLayoutEntryTransfer per entry.
fn createbindgrouplayout g ref Gpu, device Device, entries view BindGroupLayoutEntry -> BindGroupLayout = {
  room g (56 + 88 * entries.len);
  let start = len;
  let id = newid g OBJ_BIND_GROUP_LAYOUT;
  put Make { cmd = CMD_DEVICE_CREATE_BIND_GROUP_LAYOUT, self = device.id, result = Handle { id, 0 } } 24;
  put BindGroupLayoutDesc { label = nolabel (), entries = u64 entries.len } 32;
  for e in entries {
    put BindGroupLayoutEntryDesc { binding = e.binding, visibility = e.visibility, buffertype = e.buffer, textureview = VIEW_2D, storageview = VIEW_2D } 88;
  };
  done start;
  BindGroupLayout { id };
};

-- DeviceCreatePipelineLayoutTransfer, WGPUPipelineLayoutDescriptorTransfer
-- and the bind group layouts' ids, group 0 first.
fn createpipelinelayout g ref Gpu, device Device, layouts view BindGroupLayout -> PipelineLayout = {
  room g (64 + pad8 (4 * layouts.len));
  let start = len;
  let id = newid g OBJ_PIPELINE_LAYOUT;
  put Make { cmd = CMD_DEVICE_CREATE_PIPELINE_LAYOUT, self = device.id, result = Handle { id, 0 } } 24;
  put PipelineLayoutDesc { label = nolabel (), layouts = u64 layouts.len } 40;
  for i in 0..layouts.len { store batch[0..FRAME_MAX] (len + 4 * i) layouts[i].id; };
  for i in len + 4 * layouts.len..len + pad8 (4 * layouts.len) { batch[i] = 0; };
  len = len + pad8 (4 * layouts.len);
  done start;
  PipelineLayout { id };
};

-- DeviceCreateRenderPipelineTransfer, WGPURenderPipelineDescriptorTransfer
-- and what follows it: the pipeline of desc that draws with desc.vertex's
-- entry point vertexentry, whose inputs are buffers, each with the next
-- attributecount of attributes, and desc.fragment's fragmententry, whose
-- outputs go to targets, one a location.
fn createrenderpipeline g ref Gpu, device Device, desc RenderPipelineDescriptor, vertexentry view byte, buffers view VertexBufferLayout, attributes view VertexAttribute, fragmententry view byte, targets view ColorTargetState -> RenderPipeline = {
  var n = 0;
  for b in buffers { n = n + int b.attributecount; };
  if n != attributes.len then fail "createrenderpipeline: buffers whose attributes are not the attributes given";
  room g (184 + pad8 vertexentry.len + 24 * buffers.len + 24 * attributes.len + pad8 fragmententry.len + 24 * targets.len);
  let start = len;
  let id = newid g OBJ_RENDER_PIPELINE;
  put Make { cmd = CMD_DEVICE_CREATE_RENDER_PIPELINE, self = device.id, result = Handle { id, 0 } } 24;
  put RenderPipelineDesc { label = nolabel (), layout = desc.layout.id, vertex = RenderStage { module = desc.vertex.id, entry = Str { 1, u64 vertexentry.len }, count = u64 buffers.len }, primitive = PrimitiveDesc { topology = desc.topology }, multisample = MultisampleDesc { count = 1, mask = UNDEFINED }, hasfragment = 1 } 120;
  text vertexentry;
  for b in buffers {
    put VertexBufferDesc { stepmode = b.stepmode, arraystride = b.arraystride, attributes = u64 b.attributecount } 24;
  };
  for a in attributes {
    put VertexAttributeDesc { format = a.format, offset = a.offset, shaderlocation = a.shaderlocation } 24;
  };
  put RenderStage { module = desc.fragment.id, entry = Str { 1, u64 fragmententry.len }, count = u64 targets.len } 40;
  text fragmententry;
  for t in targets { put ColorTargetDesc { format = t.format, writemask = t.writemask } 24; };
  done start;
  RenderPipeline { id };
};

-- DeviceDestroyTransfer: the device and what was made of it are gone at
-- once. Its loss follows, LOST_DESTROYED, on g.events.
fn destroy g ref Gpu, device Device = {
  room g 16;
  put Head { 16, CMD_DEVICE_DESTROY, device.id } 16;
};

-- GPUDevice.lost: returns once the device is lost, which it may already
-- be. The loss is the Lost on g.events, with its reason and Dawn's
-- message.
fn lost g ref Gpu, device Device = {
  if device.id != g.lostdevice then fail "lost: a device other than the connection's";
  flush g;
  while !g.lostcame { if g.gone != 0 then gone g; if !take g "" then idle g; };
};

fn release g ref Gpu, device Device = unregister g OBJ_DEVICE device.id;
