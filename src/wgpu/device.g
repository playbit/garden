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

fn release g ref Gpu, device Device = unregister g OBJ_DEVICE device.id;
