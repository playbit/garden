// host/web/wire.js: a server of Dawn's wire protocol, dawn_wire at
// chromium/7895 (GPU_DAWN in cell/gpu.h), for one stream, over the page's
// WebGPU. On the Mac vzrun hands a stream's bytes to Dawn's own
// dawn::wire::WireServer over Dawn native (host/macos/dawn.cc); a page has
// no Dawn, so this module stands in for both, for the subset of the wire
// that Garden's client, src/std/wgpu.g and src/std/wgpu/, speaks.
//
// The client is the definition of the subset: every command it encodes is
// handled here and every answer it parses is produced here, byte for byte.
// The layouts are the package's generated
// gen/dawn/wire/WireCmd_autogen.{h,cpp}: a command is its Transfer struct
// at its first byte (size u64 at 0, WireCmd u32 at 8), then what the
// struct points at, each piece padded to 8 bytes, in the order Dawn's
// Deserialize reads it: an extensible struct's chain first, then its
// members in order, an array's structs all first, then each one's own
// pieces. Each handler names the Dawn struct it reads or writes.
//
// What the JS API does otherwise than Dawn native, and what is done here:
// - Errors are asynchronous in JS: validation errors come as the device's
//   uncapturederror event, which the GPU task source orders before a later
//   onSubmittedWorkDone or mapAsync settles, as Dawn orders its callbacks.
// - A JS call can throw (a TypeError for a descriptor the IDL refuses, an
//   enum value with no JS name). Dawn would have made an error object and
//   reported a validation error: here the error is the device's uncaptured
//   error, and the id holds a placeholder (obj null). A command that names
//   a placeholder is not made: a create reports an error and makes another
//   placeholder, an encoder's command marks the encoder, whose finish then
//   reports the error and gives a placeholder command buffer, which a submit
//   refuses with an error, as Dawn refuses an invalid one.
// - JS has no explicit release: an unregistered object is dropped and left
//   to the collector, and a released device says nothing more.

// cell/gpu.h, GPU_FRAME_MAX: the most bytes one emit carries, as vzrun's
// serializer allows (host/macos/dawn.cc, Outbound).
const FRAME_MAX = 0x100000

// ChunkedCommandTransfer's 40 bytes and the piece after them: a chunk of a
// return command larger than a frame is a frame's worth.
const CHUNK_MAX = FRAME_MAX - 40

// The most bytes of commands kept while a requestAdapter or requestDevice
// holds the stream back: four queues of the ring (GPU_QUEUE, 2 MiB), eight
// frames. A client that sends more is refused, since the page that keeps
// them hosts Bedrock and every other cell.
const HELD_MAX = 8 * 1024 * 1024
// What a frame that is no command counts as there (inOrder): a GPU_SHARE's
// bytes with its header.
const MARK = 56

const ALL_ONES = 0xffffffffffffffffn
const UNDEFINED32 = 0xffffffff

// WGPUBackendType_WebGPU: the adapter runs on a WebGPU implementation, the
// browser's. The client tells only WGPUBackendType_Null (1) apart, which
// runs nothing; this one runs everything, so its results are checked.
const BACKEND_WEBGPU = 2
const ADAPTER_TYPE_CPU = 3
const ADAPTER_TYPE_UNKNOWN = 4

// The wire's ObjectType, as the client numbers the kinds it releases
// (ObjectKind in src/std/wgpu.g). Instance and Surface are never released
// by the client and are only this table's keys here (inferred numbers).
const ADAPTER = 0
const BIND_GROUP = 1
const BIND_GROUP_LAYOUT = 2
const BUFFER = 3
const COMMAND_BUFFER = 4
const COMMAND_ENCODER = 5
const COMPUTE_PIPELINE = 6
const DEVICE = 7
const INSTANCE = 9
const PIPELINE_LAYOUT = 10
const QUEUE = 12
const RENDER_PIPELINE = 14
const SHADER_MODULE = 17
const SURFACE = 18
const TEXTURE = 20
const TEXTURE_VIEW = 21
const COMPUTE_PASS = 22
const RENDER_PASS = 24

const KIND_NAMES = {
  [ADAPTER]: 'adapter',
  [BIND_GROUP]: 'bind group',
  [BIND_GROUP_LAYOUT]: 'bind group layout',
  [BUFFER]: 'buffer',
  [COMMAND_BUFFER]: 'command buffer',
  [COMMAND_ENCODER]: 'command encoder',
  [COMPUTE_PIPELINE]: 'compute pipeline',
  [DEVICE]: 'device',
  [INSTANCE]: 'instance',
  [PIPELINE_LAYOUT]: 'pipeline layout',
  [QUEUE]: 'queue',
  [RENDER_PIPELINE]: 'render pipeline',
  [SHADER_MODULE]: 'shader module',
  [SURFACE]: 'surface',
  [TEXTURE]: 'texture',
  [TEXTURE_VIEW]: 'texture view',
  [COMPUTE_PASS]: 'compute pass encoder',
  [RENDER_PASS]: 'render pass encoder',
}

// The kinds the client unregisters (UnregisterObject).
const RELEASABLE = new Set([ADAPTER, BIND_GROUP, BIND_GROUP_LAYOUT, BUFFER, COMMAND_BUFFER,
  COMMAND_ENCODER, COMPUTE_PIPELINE, DEVICE, PIPELINE_LAYOUT, QUEUE, RENDER_PIPELINE,
  SHADER_MODULE, TEXTURE, TEXTURE_VIEW, COMPUTE_PASS, RENDER_PASS])

// WireCmd, by number, from WireCmd_autogen.h: every name, so that a refusal
// of a command outside the subset says which.
const WIRE_COMMANDS = [
  'ChunkedCommand', 'AdapterRequestDevice', 'BindGroupLayoutSetLabel', 'BindGroupSetLabel',
  'BufferCreateTexelView', 'BufferDestroy', 'BufferMapAsync', 'BufferSetLabel', 'BufferUnmap',
  'BufferUpdateMappedData', 'CommandBufferSetLabel', 'CommandEncoderBeginComputePass',
  'CommandEncoderBeginRenderPass', 'CommandEncoderClearBuffer', 'CommandEncoderCopyBufferToBuffer',
  'CommandEncoderCopyBufferToTexture', 'CommandEncoderCopyTextureToBuffer',
  'CommandEncoderCopyTextureToTexture', 'CommandEncoderFinish', 'CommandEncoderInjectValidationError',
  'CommandEncoderInsertDebugMarker', 'CommandEncoderPopDebugGroup', 'CommandEncoderPushDebugGroup',
  'CommandEncoderResolveQuerySet', 'CommandEncoderSetLabel', 'CommandEncoderWriteBuffer',
  'CommandEncoderWriteTimestamp', 'ComputePassEncoderDispatchWorkgroups',
  'ComputePassEncoderDispatchWorkgroupsIndirect', 'ComputePassEncoderEnd',
  'ComputePassEncoderInsertDebugMarker', 'ComputePassEncoderPopDebugGroup',
  'ComputePassEncoderPushDebugGroup', 'ComputePassEncoderSetBindGroup',
  'ComputePassEncoderSetImmediates', 'ComputePassEncoderSetLabel', 'ComputePassEncoderSetPipeline',
  'ComputePassEncoderSetResourceTable', 'ComputePassEncoderWriteTimestamp',
  'ComputePipelineGetBindGroupLayout', 'ComputePipelineSetLabel', 'DeviceCreateBindGroup',
  'DeviceCreateBindGroupLayout', 'DeviceCreateBuffer', 'DeviceCreateCommandEncoder',
  'DeviceCreateComputePipeline', 'DeviceCreateComputePipelineAsync', 'DeviceCreateErrorBuffer',
  'DeviceCreateErrorExternalTexture', 'DeviceCreateErrorShaderModule', 'DeviceCreateErrorTexture',
  'DeviceCreateExternalTexture', 'DeviceCreatePipelineLayout', 'DeviceCreateQuerySet',
  'DeviceCreateRenderBundleEncoder', 'DeviceCreateRenderPipeline', 'DeviceCreateRenderPipelineAsync',
  'DeviceCreateResourceTable', 'DeviceCreateSampler', 'DeviceCreateShaderModule', 'DeviceCreateTexture',
  'DeviceDestroy', 'DeviceForceLoss', 'DeviceGetQueue', 'DeviceInjectError', 'DevicePopErrorScope',
  'DevicePushErrorScope', 'DeviceSetLabel', 'DeviceTick', 'DeviceValidateTextureDescriptor',
  'ExternalTextureDestroy', 'ExternalTextureExpire', 'ExternalTextureRefresh',
  'ExternalTextureSetLabel', 'InstanceProcessEvents', 'InstanceRequestAdapter',
  'PipelineLayoutSetLabel', 'QuerySetDestroy', 'QuerySetSetLabel', 'QueueCopyExternalTextureForBrowser',
  'QueueCopyTextureForBrowser', 'QueueOnSubmittedWorkDone', 'QueueSetLabel', 'QueueSubmit',
  'QueueWriteBuffer', 'QueueWriteBufferXl', 'QueueWriteTexture', 'QueueWriteTextureXl',
  'RenderBundleEncoderDraw', 'RenderBundleEncoderDrawIndexed', 'RenderBundleEncoderDrawIndexedIndirect',
  'RenderBundleEncoderDrawIndirect', 'RenderBundleEncoderFinish', 'RenderBundleEncoderInsertDebugMarker',
  'RenderBundleEncoderPopDebugGroup', 'RenderBundleEncoderPushDebugGroup',
  'RenderBundleEncoderSetBindGroup', 'RenderBundleEncoderSetImmediates',
  'RenderBundleEncoderSetIndexBuffer', 'RenderBundleEncoderSetLabel', 'RenderBundleEncoderSetPipeline',
  'RenderBundleEncoderSetResourceTable', 'RenderBundleEncoderSetVertexBuffer', 'RenderBundleSetLabel',
  'RenderPassEncoderBeginOcclusionQuery', 'RenderPassEncoderDraw', 'RenderPassEncoderDrawIndexed',
  'RenderPassEncoderDrawIndexedIndirect', 'RenderPassEncoderDrawIndirect', 'RenderPassEncoderEnd',
  'RenderPassEncoderEndOcclusionQuery', 'RenderPassEncoderExecuteBundles',
  'RenderPassEncoderInsertDebugMarker', 'RenderPassEncoderMultiDrawIndexedIndirect',
  'RenderPassEncoderMultiDrawIndirect', 'RenderPassEncoderPixelLocalStorageBarrier',
  'RenderPassEncoderPopDebugGroup', 'RenderPassEncoderPushDebugGroup', 'RenderPassEncoderSetBindGroup',
  'RenderPassEncoderSetBlendConstant', 'RenderPassEncoderSetImmediates',
  'RenderPassEncoderSetIndexBuffer', 'RenderPassEncoderSetLabel', 'RenderPassEncoderSetPipeline',
  'RenderPassEncoderSetResourceTable', 'RenderPassEncoderSetScissorRect',
  'RenderPassEncoderSetStencilReference', 'RenderPassEncoderSetVertexBuffer',
  'RenderPassEncoderSetViewport', 'RenderPassEncoderWriteTimestamp', 'RenderPipelineGetBindGroupLayout',
  'RenderPipelineSetLabel', 'ResourceTableDestroy', 'ResourceTableRemoveBinding', 'ResourceTableSetLabel',
  'ResourceTableUpdate', 'SamplerSetLabel', 'ShaderModuleGetCompilationInfo', 'ShaderModuleSetLabel',
  'SurfaceConfigure', 'SurfaceGetCurrentTexture', 'SurfacePresent', 'SurfaceSetLabel',
  'SurfaceUnconfigure', 'TexelBufferViewSetLabel', 'TextureCreateErrorView', 'TextureCreateView',
  'TextureDestroy', 'TexturePin', 'TextureSetLabel', 'TextureUnpin', 'TextureViewSetLabel',
  'UnregisterObject',
]

// ReturnWireCmd numbers, the same count after UnregisterObject (152).
const RETURN_ADAPTER_REQUEST_DEVICE = 153
const RETURN_BUFFER_MAP_ASYNC = 154
const RETURN_DEVICE_LOST = 158
const RETURN_DEVICE_UNCAPTURED_ERROR = 160
const RETURN_INSTANCE_REQUEST_ADAPTER = 161
const RETURN_QUEUE_WORK_DONE = 162

// webgpu.h statuses, reasons and error types.
const REQUEST_ADAPTER_SUCCESS = 1
const REQUEST_ADAPTER_UNAVAILABLE = 3
const REQUEST_ADAPTER_ERROR = 4
const REQUEST_DEVICE_SUCCESS = 1
const REQUEST_DEVICE_ERROR = 3
const MAP_SUCCESS = 1
const MAP_ERROR = 3
const MAP_ABORTED = 4
const WORK_DONE_SUCCESS = 1
const WORK_DONE_ERROR = 3
const LOST_UNKNOWN = 1
const LOST_DESTROYED = 2
const LOST_FAILED_CREATION = 4
const ERROR_VALIDATION = 2
const ERROR_OUT_OF_MEMORY = 3
const ERROR_INTERNAL = 4
const ERROR_UNKNOWN = 5
const STYPE_SHADER_SOURCE_WGSL = 2
const MAP_MODE_READ = 1

// webgpu.h enums as the JS API's strings, indexed by Dawn's number. A hole
// at 0 is webgpu.h's Undefined, which the JS API has as a member left out.
// A number with no JS name becomes a string the JS API refuses with a
// TypeError, which is reported as the device's validation error, as Dawn
// native reports an enum value it does not take.

// WGPUTextureFormat, all of webgpu.h's but the multi-planar ones of
// 0x00050000 and up, which the JS API has no names for.
const TEXTURE_FORMATS = [
  undefined, 'r8unorm', 'r8snorm', 'r8uint', 'r8sint', 'r16unorm', 'r16snorm', 'r16uint', 'r16sint',
  'r16float', 'rg8unorm', 'rg8snorm', 'rg8uint', 'rg8sint', 'r32float', 'r32uint', 'r32sint',
  'rg16unorm', 'rg16snorm', 'rg16uint', 'rg16sint', 'rg16float', 'rgba8unorm', 'rgba8unorm-srgb',
  'rgba8snorm', 'rgba8uint', 'rgba8sint', 'bgra8unorm', 'bgra8unorm-srgb', 'rgb10a2uint',
  'rgb10a2unorm', 'rg11b10ufloat', 'rgb9e5ufloat', 'rg32float', 'rg32uint', 'rg32sint',
  'rgba16unorm', 'rgba16snorm', 'rgba16uint', 'rgba16sint', 'rgba16float', 'rgba32float',
  'rgba32uint', 'rgba32sint', 'stencil8', 'depth16unorm', 'depth24plus', 'depth24plus-stencil8',
  'depth32float', 'depth32float-stencil8', 'bc1-rgba-unorm', 'bc1-rgba-unorm-srgb', 'bc2-rgba-unorm',
  'bc2-rgba-unorm-srgb', 'bc3-rgba-unorm', 'bc3-rgba-unorm-srgb', 'bc4-r-unorm', 'bc4-r-snorm',
  'bc5-rg-unorm', 'bc5-rg-snorm', 'bc6h-rgb-ufloat', 'bc6h-rgb-float', 'bc7-rgba-unorm',
  'bc7-rgba-unorm-srgb', 'etc2-rgb8unorm', 'etc2-rgb8unorm-srgb', 'etc2-rgb8a1unorm',
  'etc2-rgb8a1unorm-srgb', 'etc2-rgba8unorm', 'etc2-rgba8unorm-srgb', 'eac-r11unorm', 'eac-r11snorm',
  'eac-rg11unorm', 'eac-rg11snorm', 'astc-4x4-unorm', 'astc-4x4-unorm-srgb', 'astc-5x4-unorm',
  'astc-5x4-unorm-srgb', 'astc-5x5-unorm', 'astc-5x5-unorm-srgb', 'astc-6x5-unorm',
  'astc-6x5-unorm-srgb', 'astc-6x6-unorm', 'astc-6x6-unorm-srgb', 'astc-8x5-unorm',
  'astc-8x5-unorm-srgb', 'astc-8x6-unorm', 'astc-8x6-unorm-srgb', 'astc-8x8-unorm',
  'astc-8x8-unorm-srgb', 'astc-10x5-unorm', 'astc-10x5-unorm-srgb', 'astc-10x6-unorm',
  'astc-10x6-unorm-srgb', 'astc-10x8-unorm', 'astc-10x8-unorm-srgb', 'astc-10x10-unorm',
  'astc-10x10-unorm-srgb', 'astc-12x10-unorm', 'astc-12x10-unorm-srgb', 'astc-12x12-unorm',
  'astc-12x12-unorm-srgb',
]

// WGPUVertexFormat, which has no Undefined: 0 is no format.
const VERTEX_FORMATS = [
  undefined, 'uint8', 'uint8x2', 'uint8x4', 'sint8', 'sint8x2', 'sint8x4', 'unorm8', 'unorm8x2',
  'unorm8x4', 'snorm8', 'snorm8x2', 'snorm8x4', 'uint16', 'uint16x2', 'uint16x4', 'sint16',
  'sint16x2', 'sint16x4', 'unorm16', 'unorm16x2', 'unorm16x4', 'snorm16', 'snorm16x2', 'snorm16x4',
  'float16', 'float16x2', 'float16x4', 'float32', 'float32x2', 'float32x3', 'float32x4', 'uint32',
  'uint32x2', 'uint32x3', 'uint32x4', 'sint32', 'sint32x2', 'sint32x3', 'sint32x4',
  'unorm10-10-10-2', 'unorm8x4-bgra',
]

const TEXTURE_DIMENSIONS = [undefined, '1d', '2d', '3d']
const TEXTURE_VIEW_DIMENSIONS = [undefined, '1d', '2d', '2d-array', 'cube', 'cube-array', '3d']
// WGPUTextureAspect; Plane0Only and up (0x00050000) have no JS name.
const TEXTURE_ASPECTS = [undefined, 'all', 'stencil-only', 'depth-only']
const PRIMITIVE_TOPOLOGIES = [undefined, 'point-list', 'line-list', 'line-strip', 'triangle-list', 'triangle-strip']
const INDEX_FORMATS = [undefined, 'uint16', 'uint32']
const FRONT_FACES = [undefined, 'ccw', 'cw']
const CULL_MODES = [undefined, 'none', 'front', 'back']
const COMPARE_FUNCTIONS = [undefined, 'never', 'less', 'equal', 'less-equal', 'greater', 'not-equal', 'greater-equal', 'always']
const STENCIL_OPERATIONS = [undefined, 'keep', 'zero', 'replace', 'invert', 'increment-clamp', 'decrement-clamp', 'increment-wrap', 'decrement-wrap']
const BLEND_OPERATIONS = [undefined, 'add', 'subtract', 'reverse-subtract', 'min', 'max']
const BLEND_FACTORS = [
  undefined, 'zero', 'one', 'src', 'one-minus-src', 'src-alpha', 'one-minus-src-alpha', 'dst',
  'one-minus-dst', 'dst-alpha', 'one-minus-dst-alpha', 'src-alpha-saturated', 'constant',
  'one-minus-constant', 'src1', 'one-minus-src1', 'src1-alpha', 'one-minus-src1-alpha',
]
const VERTEX_STEP_MODES = [undefined, 'vertex', 'instance']
// WGPULoadOp; ExpandResolveTexture (0x00050003) has no JS name.
const LOAD_OPS = [undefined, 'load', 'clear']
const STORE_OPS = [undefined, 'store', 'discard']
// The binding types after webgpu.h's BindingNotUsed (0), which leaves the
// member out, and Undefined (1), the JS default.
const BUFFER_BINDING_TYPES = [undefined, undefined, 'uniform', 'storage', 'read-only-storage']
const SAMPLER_BINDING_TYPES = [undefined, undefined, 'filtering', 'non-filtering', 'comparison']
const TEXTURE_SAMPLE_TYPES = [undefined, undefined, 'float', 'unfilterable-float', 'depth', 'sint', 'uint']
const STORAGE_TEXTURE_ACCESSES = [undefined, undefined, 'write-only', 'read-only', 'read-write']
const FEATURE_LEVELS = [undefined, 'compatibility', 'core']
const POWER_PREFERENCES = [undefined, 'low-power', 'high-performance']
// WGPUCompositeAlphaMode: Auto (0) is the canvas's default, opaque.
// Unpremultiplied (3) and Inherit (4) have no canvas equivalent and are
// refused before the surface is touched (surfaceConfigure).
const ALPHA_MODES = ['opaque', 'opaque', 'premultiplied']
// The formats of the surface's presentation modes (cell/gpu.h, GPU_MODE_*;
// host/web/gpu.js, Surface.configure).
const SURFACE_FORMATS = ['bgra8unorm', 'rgba16float']
// WGPUPresentMode: Undefined (0) leaves it to the host, Fifo (1) is what a
// canvas does. FifoRelaxed (2), Immediate (3) and Mailbox (4) it cannot do.
const PRESENT_FIFO = 1

// WGPUFeatureName by the JS API's name, for the features an answer lists.
// A JS feature with no number here is not listed, as Dawn's server lists
// only the features its wire knows.
const FEATURES = {
  'core-features-and-limits': 0x01, 'depth-clip-control': 0x02, 'depth32float-stencil8': 0x03,
  'texture-compression-bc': 0x04, 'texture-compression-bc-sliced-3d': 0x05,
  'texture-compression-etc2': 0x06, 'texture-compression-astc': 0x07,
  'texture-compression-astc-sliced-3d': 0x08, 'timestamp-query': 0x09,
  'indirect-first-instance': 0x0a, 'shader-f16': 0x0b, 'rg11b10ufloat-renderable': 0x0c,
  'bgra8unorm-storage': 0x0d, 'float32-filterable': 0x0e, 'float32-blendable': 0x0f,
  'clip-distances': 0x10, 'dual-source-blending': 0x11, 'subgroups': 0x12,
  'texture-formats-tier1': 0x13, 'texture-formats-tier2': 0x14, 'primitive-index': 0x15,
  'texture-component-swizzle': 0x16,
}

// WGPULimitsTransfer, 152 bytes: each limit's offset and whether it is a
// uint64_t. hasNextInChain at 0 stays 0: no chained limits are sent.
const LIMITS = [
  ['maxTextureDimension1D', 4, false], ['maxTextureDimension2D', 8, false],
  ['maxTextureDimension3D', 12, false], ['maxTextureArrayLayers', 16, false],
  ['maxBindGroups', 20, false], ['maxBindGroupsPlusVertexBuffers', 24, false],
  ['maxBindingsPerBindGroup', 28, false], ['maxDynamicUniformBuffersPerPipelineLayout', 32, false],
  ['maxDynamicStorageBuffersPerPipelineLayout', 36, false], ['maxSampledTexturesPerShaderStage', 40, false],
  ['maxSamplersPerShaderStage', 44, false], ['maxStorageBuffersPerShaderStage', 48, false],
  ['maxStorageTexturesPerShaderStage', 52, false], ['maxUniformBuffersPerShaderStage', 56, false],
  ['maxUniformBufferBindingSize', 64, true], ['maxStorageBufferBindingSize', 72, true],
  ['minUniformBufferOffsetAlignment', 80, false], ['minStorageBufferOffsetAlignment', 84, false],
  ['maxVertexBuffers', 88, false], ['maxBufferSize', 96, true], ['maxVertexAttributes', 104, false],
  ['maxVertexBufferArrayStride', 108, false], ['maxInterStageShaderVariables', 112, false],
  ['maxColorAttachments', 116, false], ['maxColorAttachmentBytesPerSample', 120, false],
  ['maxComputeWorkgroupStorageSize', 124, false], ['maxComputeInvocationsPerWorkgroup', 128, false],
  ['maxComputeWorkgroupSizeX', 132, false], ['maxComputeWorkgroupSizeY', 136, false],
  ['maxComputeWorkgroupSizeZ', 140, false], ['maxComputeWorkgroupsPerDimension', 144, false],
  ['maxImmediateSize', 148, false],
]
const LIMITS_SIZE = 152

const encoder = new TextEncoder()
const decoder = new TextDecoder()

function pad8(n) {
  return Math.ceil(n / 8) * 8
}

// A Dawn enum number as the JS API's string: undefined for a hole, the
// member left to its default, and past the table a name the JS API
// refuses.
function name(table, v) {
  return v < table.length ? table[v] : `wire value ${v}`
}

function messageOf(err) {
  if (err && typeof err.message === 'string') {
    return err.message
  }
  return String(err)
}

// What the client sent that this server refuses: the stream is over.
class WireError extends Error {}

// One command of the client's, read in Dawn's order: at is where its next
// piece begins. Offsets passed to the readers are absolute in bytes.
class Cmd {
  constructor(bytes, dv, start, end) {
    this.bytes = bytes
    this.dv = dv
    this.start = start
    this.end = end
    this.at = start
  }

  // The next piece of n bytes, padded to 8 as Dawn's DeserializeBuffer
  // reads it: its offset.
  piece(n) {
    const o = this.at
    if (!(n >= 0) || pad8(n) > this.end - o) {
      throw new WireError(`a piece of ${n} bytes at ${o - this.start} that is past the command's ${this.end - this.start}`)
    }
    this.at = o + pad8(n)
    return o
  }

  u8(o) { return this.dv.getUint8(o) }
  u32(o) { return this.dv.getUint32(o, true) }
  i32(o) { return this.dv.getInt32(o, true) }
  f32(o) { return this.dv.getFloat32(o, true) }
  f64(o) { return this.dv.getFloat64(o, true) }
  bool(o) { return this.dv.getUint32(o, true) !== 0 }
  handle(o) { return { id: this.u32(o), gen: this.u32(o + 4) } }
  big(o) { return this.dv.getBigUint64(o, true) }

  // A uint64_t as a JS number. One past 2^53 loses its low bits, and the
  // JS API's [EnforceRange] refuses it, as Dawn's validation would.
  u64(o) { return Number(this.dv.getBigUint64(o, true)) }

  // A size whose all-ones value is webgpu.h's WHOLE_SIZE: the JS default.
  size(o) {
    const v = this.dv.getBigUint64(o, true)
    return v === ALL_ONES ? undefined : Number(v)
  }

  // A WGPUOptionalBool: False 0, True 1, Undefined 2.
  optionalBool(o) {
    const v = this.u32(o)
    return v === 2 ? undefined : v !== 0
  }

  // A count of things that follow, which the bytes must hold.
  count(o) {
    const v = this.dv.getBigUint64(o, true)
    if (v > BigInt(this.end - this.start)) {
      throw new WireError(`a count of ${v} at ${o - this.start} that the command cannot hold`)
    }
    return Number(v)
  }

  // A WGPUStringViewTransfer at o, its bytes the next piece: undefined for
  // nil (no data, length all ones), as Dawn's WGPUStringViewDeserialize.
  str(o) {
    const has = this.u8(o) !== 0
    const n = this.big(o + 8)
    if (!has) {
      if (n === 0n) return ''
      if (n === ALL_ONES) return undefined
      throw new WireError(`a string of ${n} bytes and no data at ${o - this.start}`)
    }
    if (n === 0n) return ''
    if (n > BigInt(this.end - this.start)) {
      throw new WireError(`a string of ${n} bytes at ${o - this.start} that the command cannot hold`)
    }
    const p = this.piece(Number(n))
    // A copy: TextDecoder refuses a view of shared memory, which the ring is.
    return decoder.decode(this.bytes.slice(p, p + Number(n)))
  }

  // n bytes of data, the next piece, in place.
  data(n) {
    const p = this.piece(n)
    return this.bytes.subarray(p, p + n)
  }

  // n uint32_t, the next piece.
  u32s(n) {
    const p = this.piece(4 * n)
    const a = []
    for (let i = 0; i < n; i++) {
      a.push(this.u32(p + 4 * i))
    }
    return a
  }

  // An extensible struct's hasNextInChain at o: the client chains nothing
  // but the WGSL source, so any chain is outside the subset.
  unchained(o, what) {
    if (this.u32(o) !== 0) {
      throw new WireError(`${what} with a chained struct, outside the subset`)
    }
  }
}

// A return command of size bytes: its header written.
function answer(size, num) {
  const b = new Uint8Array(size)
  const dv = new DataView(b.buffer)
  dv.setBigUint64(0, BigInt(size), true)
  dv.setUint32(8, num, true)
  return { b, dv }
}

// A WGPUStringViewTransfer at view and its bytes at at: where the next
// piece goes. An empty string is Dawn's "" form, no data and length 0.
function putString(w, view, at, bytes) {
  w.dv.setUint8(view, bytes.length !== 0 ? 1 : 0)
  w.dv.setBigUint64(view + 8, BigInt(bytes.length), true)
  w.b.set(bytes, at)
  return at + pad8(bytes.length)
}

function putLimits(w, at, limits) {
  for (const [key, o, wide] of LIMITS) {
    const v = (limits && limits[key]) || 0
    if (wide) {
      w.dv.setBigUint64(at + o, BigInt(v), true)
    } else {
      w.dv.setUint32(at + o, v, true)
    }
  }
}

function featureNumbers(features) {
  const a = []
  if (!features) return a
  for (const f of features) {
    if (FEATURES[f] !== undefined) a.push(FEATURES[f])
  }
  return a
}

function errorType(error) {
  const kind = error && error.constructor ? error.constructor.name : ''
  if (kind === 'GPUValidationError') return ERROR_VALIDATION
  if (kind === 'GPUOutOfMemoryError') return ERROR_OUT_OF_MEMORY
  if (kind === 'GPUInternalError') return ERROR_INTERNAL
  return ERROR_UNKNOWN
}

export class WireServer {
  constructor({ gpu, emit, fail, log }) {
    this.gpu = gpu
    this.emitter = emit
    this.failer = fail
    this.log = log
    // Each kind's objects by id: index 0 is no object, and the next id
    // the client may make is the array's length, as Dawn's KnownObjects.
    this.tables = new Map()
    this.out = new Uint8Array(FRAME_MAX)
    this.used = 0
    this.flushAsked = false
    this.chunks = 0
    // The stream is over, refused or destroyed: nothing more is done.
    this.over = false
    // A requestAdapter or requestDevice is under way: what comes after it
    // waits, since it may name what it makes.
    this.held = false
    this.waiting = []
    this.waitingBytes = 0
    this.devices = []
    this.surface = null
  }

  // The instance the client reserved (GPU_OPEN), standing for gpu.
  injectInstance(id, generation) {
    try {
      const e = this.allocate(INSTANCE, { id, gen: generation })
      e.obj = this.gpu
      return true
    } catch (err) {
      if (!(err instanceof WireError)) throw err
      this.log(`wire: the instance refused: ${err.message}`)
      return false
    }
  }

  // The window's surface under the handle the client reserved.
  injectSurface(id, generation, surface) {
    try {
      const e = this.allocate(SURFACE, { id, gen: generation })
      e.obj = surface
      this.surface = { entry: e, configured: false, device: null }
      return true
    } catch (err) {
      if (!(err instanceof WireError)) throw err
      this.log(`wire: the surface refused: ${err.message}`)
      return false
    }
  }

  handle(bytes) {
    if (this.over) return
    if (this.held) {
      if (this.waitingBytes + bytes.length > HELD_MAX) {
        this.refuse(`more than ${HELD_MAX} bytes of commands sent while a request held the stream back`)
        return
      }
      // A copy: the caller's bytes may be its ring's, written again.
      this.waiting.push(bytes.slice())
      this.waitingBytes += bytes.length
      return
    }
    this.run(bytes)
    this.flush()
  }

  // What stands in the stream's order among its commands and is none of
  // the wire's (cell/gpu.h, GPU_SHARE and GPU_PRESENT): done now, or, when
  // a request holds the stream back, after the commands that wait. One
  // that waits counts as MARK bytes of what is kept.
  inOrder(fn) {
    if (this.over) return
    if (!this.held) {
      this.mark(fn)
      this.flush()
      return
    }
    if (this.waitingBytes + MARK > HELD_MAX) {
      this.refuse(`more than ${HELD_MAX} bytes of commands sent while a request held the stream back`)
      return
    }
    this.waiting.push(fn)
    this.waitingBytes += MARK
  }

  mark(fn) {
    try {
      fn()
    } catch (err) {
      this.refuse(`the host failed at a frame that is no command: ${err && err.stack ? err.stack : err}`)
    }
  }

  // A texture of the device the client names by id and generation, under
  // the handle it reserved (GPU_SHARE), as Dawn's server injects one: the
  // entry, whose obj is null for a texture the device refused, or null
  // with the stream refused for a handle or a device the server does not
  // take. texture makes it of the GPUDevice, or throws what the device's
  // error then says. letGo is called once, when the client lets the
  // texture go.
  shareTexture(h, device, texture, letGo) {
    try {
      const d = this.get(DEVICE, device.id)
      if (d.gen !== device.gen) throw new WireError(`device ${device.id} is at generation ${d.gen}, not ${device.gen}`)
      const e = this.make(TEXTURE, h, d, [], () => texture(d.obj))
      e.letGo = letGo
      return e
    } catch (err) {
      if (!(err instanceof WireError)) throw err
      this.refuse(`a shared texture: ${err.message}`)
      return null
    }
  }

  destroy() {
    this.over = true
    this.waiting = []
    this.waitingBytes = 0
    this.used = 0
    if (this.surface && this.surface.configured) {
      try {
        this.surface.entry.obj.unconfigure()
      } catch (err) {
        this.log(`wire: the surface's unconfigure: ${messageOf(err)}`)
      }
    }
    for (const d of this.devices) {
      try {
        d.destroy()
      } catch (err) {
        this.log(`wire: a device's destroy: ${messageOf(err)}`)
      }
    }
    this.devices = []
    this.tables = new Map()
    this.surface = null
  }

  // ---- The stream ---------------------------------------------------------

  refuse(what) {
    if (this.over) return
    this.over = true
    this.waiting = []
    this.waitingBytes = 0
    this.used = 0
    this.failer(what)
  }

  // A promise's callback (or a microtask's): a throw in it, a RangeError
  // from an answer too large to allocate or a bug here, ends the stream,
  // and is never an unhandled rejection with a future left unanswered.
  safe(fn) {
    return (...args) => {
      try {
        return fn(...args)
      } catch (err) {
        this.refuse(`the server failed in a callback: ${err && err.stack ? err.stack : err}`)
        return undefined
      }
    }
  }

  // Whole commands from bytes, in order, until one holds the stream back.
  run(bytes) {
    const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
    let k = 0
    while (k < bytes.length && !this.over) {
      if (bytes.length - k < 12) {
        this.refuse(`a command at offset ${k} shorter than its header: ${bytes.length - k} bytes`)
        return
      }
      const size = dv.getBigUint64(k, true)
      const num = dv.getUint32(k + 8, true)
      const what = `${WIRE_COMMANDS[num] || 'an unknown command'} (WireCmd ${num}) at offset ${k}`
      if (size < 12n || size > BigInt(bytes.length - k)) {
        this.refuse(`${what}: a size of ${size} bytes, and ${bytes.length - k} are left`)
        return
      }
      const c = new Cmd(bytes, dv, k, k + Number(size))
      let hold
      try {
        hold = this.dispatch(c, num)
      } catch (err) {
        if (err instanceof WireError) {
          this.refuse(`${what}: ${err.message}`)
        } else {
          this.refuse(`${what}: the server failed: ${err && err.stack ? err.stack : err}`)
        }
        return
      }
      k += Number(size)
      if (hold) {
        this.held = true
        if (k < bytes.length) {
          this.waiting.unshift(bytes.slice(k))
          this.waitingBytes += bytes.length - k
        }
        hold.then(this.safe(() => this.resume()), this.safe((err) => this.refuse(`${what}: the server failed: ${err && err.stack ? err.stack : err}`)))
        return
      }
    }
  }

  // The request that held the stream back has its answer: the commands that
  // waited run.
  resume() {
    this.held = false
    if (this.over) return
    this.flush()
    while (!this.held && !this.over && this.waiting.length !== 0) {
      const b = this.waiting.shift()
      if (typeof b === 'function') {
        this.waitingBytes -= MARK
        this.mark(b)
      } else {
        this.waitingBytes -= b.length
        this.run(b)
      }
    }
    this.flush()
  }

  // A whole return command to the client; one larger than a frame goes as
  // ChunkedCommands, which the client puts together (fn chunk in wgpu.g).
  send(b) {
    if (this.over) return
    if (b.length <= FRAME_MAX) {
      this.append(b)
      return
    }
    this.chunks++
    for (let k = 0; k < b.length; k += CHUNK_MAX) {
      const n = Math.min(CHUNK_MAX, b.length - k)
      // ChunkedCommandTransfer: WireCmd 0, an id, the whole command's size,
      // the piece's size, then the piece.
      const w = answer(40 + pad8(n), 0)
      w.dv.setBigUint64(16, BigInt(this.chunks), true)
      w.dv.setBigUint64(24, BigInt(b.length), true)
      w.dv.setUint32(32, n, true)
      w.b.set(b.subarray(k, k + n), 40)
      this.append(w.b)
    }
  }

  // Into the batch, which goes out first when the command does not fit, as
  // Dawn's serializer flushes when GetCmdSpace finds no room.
  append(b) {
    if (FRAME_MAX - this.used < b.length) this.flush()
    this.out.set(b, this.used)
    this.used += b.length
  }

  flush() {
    if (this.over || this.used === 0) return
    const b = this.out.slice(0, this.used)
    this.used = 0
    this.emitter(b)
  }

  // An answer that came outside handle(): it goes out at the end of this
  // turn of the page's event loop, with whatever else came in it.
  later() {
    if (this.flushAsked) return
    this.flushAsked = true
    queueMicrotask(this.safe(() => {
      this.flushAsked = false
      this.flush()
    }))
  }

  // ---- The objects --------------------------------------------------------

  table(kind) {
    let t = this.tables.get(kind)
    if (!t) {
      t = [null]
      this.tables.set(kind, t)
    }
    return t
  }

  // A new object under the handle the client chose: an id given in order,
  // or one released before at a higher generation, as Dawn's server takes.
  allocate(kind, h) {
    const t = this.table(kind)
    const kindName = KIND_NAMES[kind]
    if (h.id === 0) throw new WireError(`${kindName} made under id 0`)
    if (h.id > t.length) throw new WireError(`${kindName} made under id ${h.id}, and the next is ${t.length}`)
    const old = h.id < t.length ? t[h.id] : null
    if (old && old.live) throw new WireError(`${kindName} made under id ${h.id}, which is in use`)
    if (old && h.gen <= old.gen) {
      throw new WireError(`${kindName} made under id ${h.id} at generation ${h.gen}, which is not past ${old.gen}`)
    }
    // obj null is a placeholder, Dawn's error object, until it is made.
    const e = { kind, what: kindName, id: h.id, gen: h.gen, live: true, obj: null, device: null }
    t[h.id] = e
    return e
  }

  get(kind, id, optional) {
    const kindName = KIND_NAMES[kind]
    if (id === 0) {
      if (optional) return null
      throw new WireError(`no ${kindName} where one is required`)
    }
    const e = this.table(kind)[id]
    if (!e || !e.live) throw new WireError(`${kindName} ${id} names nothing`)
    return e
  }

  // A JS call that may throw: its exception is the device's validation
  // error, and the result null, a placeholder.
  attempt(device, fn) {
    try {
      return fn()
    } catch (err) {
      this.deviceError(device, messageOf(err))
      return null
    }
  }

  deviceError(device, message) {
    if (device && device.obj) {
      this.uncaptured(device, ERROR_VALIDATION, message)
    } else {
      this.log(`wire: an error with no device to say it: ${message}`)
    }
  }

  // An object made of device from what args name: a placeholder when the
  // device is one, or when an argument is, which Dawn reports.
  make(kind, h, device, args, fn) {
    const e = this.allocate(kind, h)
    e.device = device
    if (!device || !device.obj) return e
    for (const a of args) {
      if (a && !a.obj) {
        this.deviceError(device, `a ${e.what} made of an invalid ${a.what}`)
        return e
      }
    }
    e.obj = this.attempt(device, fn)
    return e
  }

  // A command of an encoder, or of a pass, whose encoder is its root: not
  // done once the encoder has an error, which its finish reports.
  record(enc, args, fn) {
    const root = enc.encoder || enc
    if (!enc.obj || root.poison) return
    for (const a of args) {
      if (a && !a.obj) {
        root.poison = `a command that names an invalid ${a.what}`
        return
      }
    }
    try {
      fn()
    } catch (err) {
      root.poison = messageOf(err)
    }
  }

  // ---- The client's commands ----------------------------------------------

  dispatch(c, num) {
    switch (num) {
      case 1: return this.adapterRequestDevice(c)
      case 6: return this.bufferMapAsync(c)
      case 8: return this.bufferUnmap(c)
      case 11: return this.commandEncoderBeginComputePass(c)
      case 12: return this.commandEncoderBeginRenderPass(c)
      case 14: return this.commandEncoderCopyBufferToBuffer(c)
      case 16: return this.commandEncoderCopyTextureToBuffer(c)
      case 18: return this.commandEncoderFinish(c)
      case 27: return this.computePassEncoderDispatchWorkgroups(c)
      case 29: return this.passEncoderEnd(c, COMPUTE_PASS)
      case 33: return this.passEncoderSetBindGroup(c, COMPUTE_PASS)
      case 36: return this.passEncoderSetPipeline(c, COMPUTE_PASS, COMPUTE_PIPELINE)
      case 39: return this.pipelineGetBindGroupLayout(c, COMPUTE_PIPELINE)
      case 41: return this.deviceCreateBindGroup(c)
      case 42: return this.deviceCreateBindGroupLayout(c)
      case 43: return this.deviceCreateBuffer(c)
      case 44: return this.deviceCreateCommandEncoder(c)
      case 45: return this.deviceCreateComputePipeline(c)
      case 52: return this.deviceCreatePipelineLayout(c)
      case 55: return this.deviceCreateRenderPipeline(c)
      case 59: return this.deviceCreateShaderModule(c)
      case 60: return this.deviceCreateTexture(c)
      case 61: return this.deviceDestroy(c)
      case 63: return this.deviceGetQueue(c)
      case 75: return this.instanceRequestAdapter(c)
      case 81: return this.queueOnSubmittedWorkDone(c)
      case 83: return this.queueSubmit(c)
      case 84: return this.queueWriteBuffer(c)
      case 86: return this.queueWriteTexture(c)
      case 105: return this.renderPassEncoderDraw(c)
      case 109: return this.passEncoderEnd(c, RENDER_PASS)
      case 118: return this.passEncoderSetBindGroup(c, RENDER_PASS)
      case 123: return this.passEncoderSetPipeline(c, RENDER_PASS, RENDER_PIPELINE)
      case 127: return this.renderPassEncoderSetVertexBuffer(c)
      case 130: return this.pipelineGetBindGroupLayout(c, RENDER_PIPELINE)
      case 139: return this.surfaceConfigure(c)
      case 140: return this.surfaceGetCurrentTexture(c)
      case 141: return this.surfacePresent(c)
      case 146: return this.textureCreateView(c)
      case 152: return this.unregisterObject(c)
    }
    throw new WireError('a command outside the subset this server speaks')
  }

  // InstanceRequestAdapterTransfer, WireCmd 75 (48 bytes), and
  // WGPURequestAdapterOptionsTransfer (24). Holds the stream back.
  instanceRequestAdapter(c) {
    const t = c.piece(48)
    this.get(INSTANCE, c.u32(t + 12))
    const manager = c.handle(t + 16)
    const future = c.big(t + 24)
    const adapter = this.allocate(ADAPTER, c.handle(t + 32))
    const options = {}
    if (c.bool(t + 40)) {
      const o = c.piece(24)
      c.unchained(o, 'WGPURequestAdapterOptions')
      options.featureLevel = name(FEATURE_LEVELS, c.u32(o + 4))
      options.powerPreference = name(POWER_PREFERENCES, c.u32(o + 8))
      options.forceFallbackAdapter = c.bool(o + 12)
      // backendType at 16 is the client's wish for Metal: the browser has
      // the one backend it chose. compatibleSurface at 20 is checked only.
      this.get(SURFACE, c.u32(o + 20), true)
    }
    let request
    try {
      request = Promise.resolve(this.gpu.requestAdapter(options))
    } catch (err) {
      request = Promise.reject(err)
    }
    return request.then(this.safe((a) => {
      if (this.over) return
      if (!a) {
        this.answerAdapter(manager, future, REQUEST_ADAPTER_UNAVAILABLE, 'the browser has no WebGPU adapter to give', null)
        return
      }
      adapter.obj = a
      this.answerAdapter(manager, future, REQUEST_ADAPTER_SUCCESS, '', a)
    }), this.safe((err) => {
      if (this.over) return
      this.answerAdapter(manager, future, REQUEST_ADAPTER_ERROR, messageOf(err), null)
    }))
  }

  // ReturnInstanceRequestAdapterCallbackTransfer, ReturnWireCmd 161 (72
  // bytes): the message's bytes, then for an adapter its
  // WGPUAdapterInfoTransfer (96) and the info's four strings, its
  // WGPULimitsTransfer (152) and its features, a uint32_t each.
  answerAdapter(manager, future, status, message, a) {
    const m = encoder.encode(message)
    let size = 72 + pad8(m.length)
    let strings = null
    let features = null
    if (a) {
      const info = a.info || {}
      strings = [info.vendor, info.architecture, info.device, info.description].map((s) => encoder.encode(s || ''))
      size += 96
      for (const s of strings) size += pad8(s.length)
      size += LIMITS_SIZE
      features = featureNumbers(a.features)
      size += pad8(4 * features.length)
    }
    const w = answer(size, RETURN_INSTANCE_REQUEST_ADAPTER)
    w.dv.setUint32(12, manager.id, true)
    w.dv.setUint32(16, manager.gen, true)
    w.dv.setBigUint64(24, future, true)
    w.dv.setUint32(32, status, true)
    let at = putString(w, 40, 72, m)
    if (a) {
      const info = a.info || {}
      w.dv.setUint32(56, 1, true) // has_info
      w.dv.setUint32(60, 1, true) // has_limits
      w.dv.setUint32(64, features.length, true)
      const i = at
      at += 96
      at = putString(w, i + 8, at, strings[0])
      at = putString(w, i + 24, at, strings[1])
      at = putString(w, i + 40, at, strings[2])
      at = putString(w, i + 56, at, strings[3])
      w.dv.setUint32(i + 72, BACKEND_WEBGPU, true)
      w.dv.setUint32(i + 76, info.isFallbackAdapter ? ADAPTER_TYPE_CPU : ADAPTER_TYPE_UNKNOWN, true)
      // vendorID and deviceID at 80 and 84: the JS API has no numbers.
      w.dv.setUint32(i + 88, info.subgroupMinSize || 0, true)
      w.dv.setUint32(i + 92, info.subgroupMaxSize || 0, true)
      putLimits(w, at, a.limits)
      at += LIMITS_SIZE
      for (let k = 0; k < features.length; k++) w.dv.setUint32(at + 4 * k, features[k], true)
    }
    this.send(w.b)
  }

  // AdapterRequestDeviceTransfer, WireCmd 1 (48 bytes), and
  // WGPUDeviceDescriptorTransfer (64) with its WGPUQueueDescriptorTransfer
  // at 40. Holds the stream back.
  adapterRequestDevice(c) {
    const t = c.piece(48)
    const adapter = this.get(ADAPTER, c.u32(t + 12))
    const manager = c.handle(t + 16)
    const future = c.big(t + 24)
    const device = this.allocate(DEVICE, c.handle(t + 32))
    const lostFuture = c.big(t + 40)
    const d = c.piece(64)
    c.unchained(d, 'WGPUDeviceDescriptor')
    if (c.count(d + 24) !== 0) throw new WireError('required features, outside the subset')
    if (c.bool(d + 32)) throw new WireError('required limits, outside the subset')
    c.unchained(d + 40, 'WGPUQueueDescriptor')
    const label = c.str(d + 8)
    const queueLabel = c.str(d + 48)
    const failed = (message) => {
      this.answerDevice(manager, future, REQUEST_DEVICE_ERROR, message, null)
      // Dawn's server says the loss of a device it could not make, too.
      this.answerLost(manager, lostFuture, LOST_FAILED_CREATION, message)
    }
    if (!adapter.obj) {
      failed('the adapter is invalid')
      return null
    }
    let request
    try {
      request = Promise.resolve(adapter.obj.requestDevice({ label, defaultQueue: { label: queueLabel } }))
    } catch (err) {
      request = Promise.reject(err)
    }
    return request.then(this.safe((dev) => {
      if (this.over) {
        // The stream ended while the device was made: destroy() has run
        // and does not know it, so it goes now.
        try {
          dev.destroy()
        } catch (err) {
          this.log(`wire: a device's destroy: ${messageOf(err)}`)
        }
        return
      }
      device.obj = dev
      this.devices.push(dev)
      this.watch(device, manager, lostFuture)
      this.answerDevice(manager, future, REQUEST_DEVICE_SUCCESS, '', dev)
    }), this.safe((err) => {
      if (this.over) return
      failed(messageOf(err))
    }))
  }

  // The device's uncaptured errors and its loss, as Dawn's server forwards
  // them: ReturnDeviceUncapturedErrorCallback and ReturnDeviceLostCallback.
  watch(device, manager, lostFuture) {
    const dev = device.obj
    if (typeof dev.addEventListener === 'function') {
      dev.addEventListener('uncapturederror', this.safe((ev) => {
        // The client prints the error; the browser's console need not.
        if (typeof ev.preventDefault === 'function') ev.preventDefault()
        this.uncaptured(device, errorType(ev.error), ev.error ? messageOf(ev.error) : '')
        this.later()
      }))
    }
    Promise.resolve(dev.lost).then(this.safe((info) => {
      if (this.over || device.released || !info) return
      const reason = info.reason === 'destroyed' ? LOST_DESTROYED : LOST_UNKNOWN
      this.answerLost(manager, lostFuture, reason, info.message || '')
      this.later()
    }))
  }

  // ReturnAdapterRequestDeviceCallbackTransfer, ReturnWireCmd 153 (64
  // bytes): the message's bytes, then for a device its WGPULimitsTransfer
  // and its features.
  answerDevice(manager, future, status, message, dev) {
    const m = encoder.encode(message)
    const features = dev ? featureNumbers(dev.features) : []
    let size = 64 + pad8(m.length)
    if (dev) size += LIMITS_SIZE + pad8(4 * features.length)
    const w = answer(size, RETURN_ADAPTER_REQUEST_DEVICE)
    w.dv.setUint32(12, manager.id, true)
    w.dv.setUint32(16, manager.gen, true)
    w.dv.setBigUint64(24, future, true)
    w.dv.setUint32(32, status, true)
    let at = putString(w, 40, 64, m)
    if (dev) {
      w.dv.setUint32(56, 1, true) // has_limits
      w.dv.setUint32(60, features.length, true)
      putLimits(w, at, dev.limits)
      at += LIMITS_SIZE
      for (let k = 0; k < features.length; k++) w.dv.setUint32(at + 4 * k, features[k], true)
    }
    this.send(w.b)
  }

  // ReturnDeviceLostCallbackTransfer, ReturnWireCmd 158 (56 bytes).
  answerLost(manager, future, reason, message) {
    const m = encoder.encode(message)
    const w = answer(56 + pad8(m.length), RETURN_DEVICE_LOST)
    w.dv.setUint32(12, manager.id, true)
    w.dv.setUint32(16, manager.gen, true)
    w.dv.setBigUint64(24, future, true)
    w.dv.setUint32(32, reason, true)
    putString(w, 40, 56, m)
    this.send(w.b)
  }

  // ReturnDeviceUncapturedErrorCallbackTransfer, ReturnWireCmd 160 (40
  // bytes): the device's handle, the error's type and its message.
  uncaptured(device, type, message) {
    if (this.over || device.released) return
    const m = encoder.encode(message)
    const w = answer(40 + pad8(m.length), RETURN_DEVICE_UNCAPTURED_ERROR)
    w.dv.setUint32(12, device.id, true)
    w.dv.setUint32(16, device.gen, true)
    w.dv.setUint32(20, type, true)
    putString(w, 24, 40, m)
    this.send(w.b)
  }

  // DeviceGetQueueTransfer, WireCmd 63 (24 bytes).
  deviceGetQueue(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    this.make(QUEUE, c.handle(t + 16), device, [], () => device.obj.queue)
  }

  // DeviceDestroyTransfer, WireCmd 61 (16 bytes). The loss follows from
  // device.lost, LOST_DESTROYED.
  deviceDestroy(c) {
    const t = c.piece(16)
    const device = this.get(DEVICE, c.u32(t + 12))
    if (device.obj) this.attempt(device, () => device.obj.destroy())
  }

  // DeviceCreateBufferTransfer, WireCmd 43 (40 bytes), and
  // WGPUBufferDescriptorTransfer (48). The two handle lengths are of a
  // memory transfer service's handles; Dawn's default service, which the
  // client assumes, has none.
  deviceCreateBuffer(c) {
    const t = c.piece(40)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    if (c.big(t + 24) !== 0n || c.big(t + 32) !== 0n) throw new WireError('memory transfer handles, outside the subset')
    const d = c.piece(48)
    c.unchained(d, 'WGPUBufferDescriptor')
    // Mapped at creation, the bytes would go back at unmap, which the
    // client cannot send (BufferUpdateMappedData).
    if (c.bool(d + 40)) throw new WireError('a buffer mapped at creation, outside the subset')
    const desc = { usage: c.u64(d + 24), size: c.u64(d + 32) }
    const label = c.str(d + 8)
    if (label !== undefined) desc.label = label
    this.make(BUFFER, h, device, [], () => device.obj.createBuffer(desc))
  }

  // BufferMapAsyncTransfer, WireCmd 6 (56 bytes). The answer carries a
  // read mapping's bytes, as Dawn's default memory transfer service does.
  bufferMapAsync(c) {
    const t = c.piece(56)
    const buffer = this.get(BUFFER, c.u32(t + 12))
    const manager = c.handle(t + 16)
    const future = c.big(t + 24)
    const mode = c.u64(t + 32)
    const offset = c.u64(t + 40)
    const size = c.size(t + 48)
    // A write mapping's bytes go back with BufferUpdateMappedData, which
    // the client cannot send.
    if (mode !== MAP_MODE_READ) throw new WireError(`a map of mode ${mode}, outside the subset: MAP_READ only`)
    if (!buffer.obj) {
      this.answerMap(manager, future, MAP_ERROR, 'the buffer is invalid', null)
      return null
    }
    const buf = buffer.obj
    let mapping
    try {
      mapping = Promise.resolve(buf.mapAsync(mode, offset, size))
    } catch (err) {
      mapping = Promise.reject(err)
    }
    mapping.then(this.safe(() => {
      if (this.over) return
      let data
      try {
        data = new Uint8Array(buf.getMappedRange(offset, size)).slice()
      } catch (err) {
        this.answerMap(manager, future, MAP_ERROR, messageOf(err), null)
        this.later()
        return
      }
      this.answerMap(manager, future, MAP_SUCCESS, '', data)
      this.later()
    }), this.safe((err) => {
      if (this.over) return
      const status = err && err.name === 'AbortError' ? MAP_ABORTED : MAP_ERROR
      this.answerMap(manager, future, status, messageOf(err), null)
      this.later()
    }))
    return null
  }

  // ReturnBufferMapAsyncCallbackTransfer, ReturnWireCmd 154 (64 bytes):
  // readDataUpdateInfoLength at 56, the message's bytes, then the data.
  answerMap(manager, future, status, message, data) {
    const m = encoder.encode(message)
    const n = data ? data.length : 0
    const w = answer(64 + pad8(m.length) + pad8(n), RETURN_BUFFER_MAP_ASYNC)
    w.dv.setUint32(12, manager.id, true)
    w.dv.setUint32(16, manager.gen, true)
    w.dv.setBigUint64(24, future, true)
    w.dv.setUint32(32, status, true)
    w.dv.setBigUint64(56, BigInt(n), true)
    const at = putString(w, 40, 64, m)
    if (data) w.b.set(data, at)
    this.send(w.b)
  }

  // BufferUnmapTransfer, WireCmd 8 (16 bytes).
  bufferUnmap(c) {
    const t = c.piece(16)
    const buffer = this.get(BUFFER, c.u32(t + 12))
    if (buffer.obj) this.attempt(buffer.device, () => buffer.obj.unmap())
  }

  // DeviceCreateShaderModuleTransfer, WireCmd 59 (24 bytes),
  // WGPUShaderModuleDescriptorTransfer (24) and its chained
  // WGPUShaderSourceWGSLTransfer (24): the chain and its code come before
  // the descriptor's label, as Dawn deserializes an extensible struct.
  deviceCreateShaderModule(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(24)
    if (!c.bool(d)) throw new WireError('a shader module with no source')
    const s = c.piece(24)
    if (c.u32(s) !== STYPE_SHADER_SOURCE_WGSL) throw new WireError(`a shader source of sType ${c.u32(s)}, outside the subset: WGSL only`)
    if (c.u8(s + 4) !== 0) throw new WireError('a shader source chained further, outside the subset')
    const code = c.str(s + 8)
    const label = c.str(d + 8)
    const desc = { code: code || '' }
    if (label !== undefined) desc.label = label
    this.make(SHADER_MODULE, h, device, [], () => device.obj.createShaderModule(desc))
  }

  // DeviceCreateComputePipelineTransfer, WireCmd 45 (24 bytes), and
  // WGPUComputePipelineDescriptorTransfer (64) with its
  // WGPUComputeStateTransfer at 32. Layout 0 is "auto".
  deviceCreateComputePipeline(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(64)
    c.unchained(d, 'WGPUComputePipelineDescriptor')
    c.unchained(d + 32, 'WGPUComputeState')
    const label = c.str(d + 8)
    const layout = this.get(PIPELINE_LAYOUT, c.u32(d + 24), true)
    const module = this.get(SHADER_MODULE, c.u32(d + 36))
    const entryPoint = c.str(d + 40)
    if (c.count(d + 56) !== 0) throw new WireError('pipeline constants, outside the subset')
    this.make(COMPUTE_PIPELINE, h, device, [layout, module], () => {
      const desc = { layout: layout ? layout.obj : 'auto', compute: { module: module.obj, entryPoint } }
      if (label !== undefined) desc.label = label
      return device.obj.createComputePipeline(desc)
    })
  }

  // ComputePipelineGetBindGroupLayoutTransfer, WireCmd 39, and
  // RenderPipelineGetBindGroupLayoutTransfer, WireCmd 130 (32 bytes each).
  pipelineGetBindGroupLayout(c, kind) {
    const t = c.piece(32)
    const pipeline = this.get(kind, c.u32(t + 12))
    const index = c.u32(t + 16)
    const h = c.handle(t + 20)
    this.make(BIND_GROUP_LAYOUT, h, pipeline.device, [pipeline], () => pipeline.obj.getBindGroupLayout(index))
  }

  // DeviceCreateBindGroupLayoutTransfer, WireCmd 42 (24 bytes),
  // WGPUBindGroupLayoutDescriptorTransfer (32) and a
  // WGPUBindGroupLayoutEntryTransfer (88) per entry: a binding type of
  // BindingNotUsed (0) leaves that member out.
  deviceCreateBindGroupLayout(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(32)
    c.unchained(d, 'WGPUBindGroupLayoutDescriptor')
    const label = c.str(d + 8)
    const n = c.count(d + 24)
    const p = c.piece(88 * n)
    const entries = []
    for (let i = 0; i < n; i++) {
      const o = p + 88 * i
      c.unchained(o, 'WGPUBindGroupLayoutEntry')
      c.unchained(o + 24, 'WGPUBufferBindingLayout')
      c.unchained(o + 48, 'WGPUSamplerBindingLayout')
      c.unchained(o + 56, 'WGPUTextureBindingLayout')
      c.unchained(o + 72, 'WGPUStorageTextureBindingLayout')
      const e = { binding: c.u32(o + 4), visibility: c.u64(o + 8) }
      // bindingArraySize at 16, Dawn's, which the JS API lacks: 0 and 1
      // are one binding; more is refused by the JS API by name.
      if (c.u32(o + 16) > 1) e.bindingArraySize = c.u32(o + 16)
      if (c.u32(o + 28) !== 0) {
        e.buffer = { type: name(BUFFER_BINDING_TYPES, c.u32(o + 28)), hasDynamicOffset: c.bool(o + 32), minBindingSize: c.u64(o + 40) }
      }
      if (c.u32(o + 52) !== 0) e.sampler = { type: name(SAMPLER_BINDING_TYPES, c.u32(o + 52)) }
      if (c.u32(o + 60) !== 0) {
        e.texture = { sampleType: name(TEXTURE_SAMPLE_TYPES, c.u32(o + 60)), viewDimension: name(TEXTURE_VIEW_DIMENSIONS, c.u32(o + 64)), multisampled: c.bool(o + 68) }
      }
      if (c.u32(o + 76) !== 0) {
        e.storageTexture = { access: name(STORAGE_TEXTURE_ACCESSES, c.u32(o + 76)), format: name(TEXTURE_FORMATS, c.u32(o + 80)), viewDimension: name(TEXTURE_VIEW_DIMENSIONS, c.u32(o + 84)) }
      }
      entries.push(e)
    }
    const desc = { entries }
    if (label !== undefined) desc.label = label
    this.make(BIND_GROUP_LAYOUT, h, device, [], () => device.obj.createBindGroupLayout(desc))
  }

  // DeviceCreatePipelineLayoutTransfer, WireCmd 52 (24 bytes),
  // WGPUPipelineLayoutDescriptorTransfer (40) and the bind group layouts'
  // ids. immediateSize at 32 is Dawn's and must be 0 here.
  deviceCreatePipelineLayout(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(40)
    c.unchained(d, 'WGPUPipelineLayoutDescriptor')
    if (c.u32(d + 32) !== 0) throw new WireError('immediate data, outside the subset')
    const label = c.str(d + 8)
    const layouts = c.u32s(c.count(d + 24)).map((id) => this.get(BIND_GROUP_LAYOUT, id, true))
    this.make(PIPELINE_LAYOUT, h, device, layouts, () => {
      const desc = { bindGroupLayouts: layouts.map((l) => (l ? l.obj : null)) }
      if (label !== undefined) desc.label = label
      return device.obj.createPipelineLayout(desc)
    })
  }

  // DeviceCreateBindGroupTransfer, WireCmd 41 (24 bytes),
  // WGPUBindGroupDescriptorTransfer (40) and a WGPUBindGroupEntryTransfer
  // (40) per entry: a buffer's binding, or a texture view's.
  deviceCreateBindGroup(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(40)
    c.unchained(d, 'WGPUBindGroupDescriptor')
    const label = c.str(d + 8)
    const layout = this.get(BIND_GROUP_LAYOUT, c.u32(d + 24))
    const n = c.count(d + 32)
    const p = c.piece(40 * n)
    const args = [layout]
    const entries = []
    for (let i = 0; i < n; i++) {
      const o = p + 40 * i
      c.unchained(o, 'WGPUBindGroupEntry')
      // No sampler can be made by the client: a sampler's id names nothing.
      if (c.u32(o + 32) !== 0) throw new WireError(`a bind group entry with sampler ${c.u32(o + 32)}, outside the subset`)
      const buffer = this.get(BUFFER, c.u32(o + 8), true)
      const view = this.get(TEXTURE_VIEW, c.u32(o + 36), true)
      args.push(buffer, view)
      entries.push({ binding: c.u32(o + 4), buffer, offset: c.u64(o + 16), size: c.size(o + 24), view })
    }
    this.make(BIND_GROUP, h, device, args, () => {
      const desc = {
        layout: layout.obj,
        entries: entries.map((e) => ({
          binding: e.binding,
          resource: e.buffer ? { buffer: e.buffer.obj, offset: e.offset, size: e.size } : (e.view ? e.view.obj : undefined),
        })),
      }
      if (label !== undefined) desc.label = label
      return device.obj.createBindGroup(desc)
    })
  }

  // DeviceCreateTextureTransfer, WireCmd 60 (24 bytes), and
  // WGPUTextureDescriptorTransfer (72), its label, then its view formats.
  deviceCreateTexture(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(72)
    c.unchained(d, 'WGPUTextureDescriptor')
    const label = c.str(d + 8)
    const desc = {
      usage: c.u64(d + 24),
      dimension: name(TEXTURE_DIMENSIONS, c.u32(d + 32)),
      size: { width: c.u32(d + 36), height: c.u32(d + 40), depthOrArrayLayers: c.u32(d + 44) },
      format: name(TEXTURE_FORMATS, c.u32(d + 48)),
      mipLevelCount: c.u32(d + 52),
      sampleCount: c.u32(d + 56),
    }
    desc.viewFormats = c.u32s(c.count(d + 64)).map((f) => name(TEXTURE_FORMATS, f))
    if (label !== undefined) desc.label = label
    this.make(TEXTURE, h, device, [], () => device.obj.createTexture(desc))
  }

  // TextureCreateViewTransfer, WireCmd 146 (32 bytes), with no descriptor:
  // the texture's default view.
  textureCreateView(c) {
    const t = c.piece(32)
    const texture = this.get(TEXTURE, c.u32(t + 12))
    if (c.bool(t + 16)) throw new WireError('a view with a descriptor, outside the subset')
    this.make(TEXTURE_VIEW, c.handle(t + 20), texture.device, [texture], () => texture.obj.createView())
  }

  // DeviceCreateRenderPipelineTransfer, WireCmd 55 (24 bytes), and
  // WGPURenderPipelineDescriptorTransfer (120): the vertex state at 32,
  // the primitive state at 72, the multisample state at 100. After it, in
  // Dawn's order: the label, the vertex stage's entry point, its
  // WGPUVertexBufferLayoutTransfers (24) and each one's
  // WGPUVertexAttributeTransfers (24), the WGPUDepthStencilStateTransfer
  // (68, padded to 72), the WGPUFragmentStateTransfer (40), its entry
  // point, its WGPUColorTargetStateTransfers (24) and the
  // WGPUBlendStateTransfer (24) of each target that has one.
  deviceCreateRenderPipeline(c) {
    const t = c.piece(24)
    const device = this.get(DEVICE, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(120)
    c.unchained(d, 'WGPURenderPipelineDescriptor')
    c.unchained(d + 32, 'WGPUVertexState')
    c.unchained(d + 72, 'WGPUPrimitiveState')
    c.unchained(d + 100, 'WGPUMultisampleState')
    const label = c.str(d + 8)
    const layout = this.get(PIPELINE_LAYOUT, c.u32(d + 24), true)
    const vertexModule = this.get(SHADER_MODULE, c.u32(d + 36))
    const vertexEntry = c.str(d + 40)
    if (c.count(d + 56) !== 0) throw new WireError('vertex constants, outside the subset')
    const nbuffers = c.count(d + 64)
    const bp = c.piece(24 * nbuffers)
    const buffers = []
    for (let i = 0; i < nbuffers; i++) {
      const o = bp + 24 * i
      c.unchained(o, 'WGPUVertexBufferLayout')
      buffers.push({ stepMode: name(VERTEX_STEP_MODES, c.u32(o + 4)), arrayStride: c.u64(o + 8), n: c.count(o + 16) })
    }
    for (const b of buffers) {
      const ap = c.piece(24 * b.n)
      b.attributes = []
      for (let i = 0; i < b.n; i++) {
        const o = ap + 24 * i
        c.unchained(o, 'WGPUVertexAttribute')
        b.attributes.push({ format: name(VERTEX_FORMATS, c.u32(o + 4)), offset: c.u64(o + 8), shaderLocation: c.u32(o + 16) })
      }
      delete b.n
    }
    const primitive = {
      topology: name(PRIMITIVE_TOPOLOGIES, c.u32(d + 76)),
      stripIndexFormat: name(INDEX_FORMATS, c.u32(d + 80)),
      frontFace: name(FRONT_FACES, c.u32(d + 84)),
      cullMode: name(CULL_MODES, c.u32(d + 88)),
      unclippedDepth: c.bool(d + 92),
    }
    const multisample = { count: c.u32(d + 104), mask: c.u32(d + 108), alphaToCoverageEnabled: c.bool(d + 112) }
    let depthStencil
    if (c.bool(d + 96)) {
      const o = c.piece(68)
      c.unchained(o, 'WGPUDepthStencilState')
      const face = (f) => ({
        compare: name(COMPARE_FUNCTIONS, c.u32(f)),
        failOp: name(STENCIL_OPERATIONS, c.u32(f + 4)),
        depthFailOp: name(STENCIL_OPERATIONS, c.u32(f + 8)),
        passOp: name(STENCIL_OPERATIONS, c.u32(f + 12)),
      })
      depthStencil = {
        format: name(TEXTURE_FORMATS, c.u32(o + 4)),
        depthWriteEnabled: c.optionalBool(o + 8),
        depthCompare: name(COMPARE_FUNCTIONS, c.u32(o + 12)),
        stencilFront: face(o + 16),
        stencilBack: face(o + 32),
        stencilReadMask: c.u32(o + 48),
        stencilWriteMask: c.u32(o + 52),
        depthBias: c.i32(o + 56),
        depthBiasSlopeScale: c.f32(o + 60),
        depthBiasClamp: c.f32(o + 64),
      }
    }
    let fragmentModule = null
    let fragment
    if (c.bool(d + 116)) {
      const f = c.piece(40)
      c.unchained(f, 'WGPUFragmentState')
      fragmentModule = this.get(SHADER_MODULE, c.u32(f + 4))
      const entryPoint = c.str(f + 8)
      if (c.count(f + 24) !== 0) throw new WireError('fragment constants, outside the subset')
      const ntargets = c.count(f + 32)
      const tp = c.piece(24 * ntargets)
      const targets = []
      const blended = []
      for (let i = 0; i < ntargets; i++) {
        const o = tp + 24 * i
        c.unchained(o, 'WGPUColorTargetState')
        // A target of format Undefined is Dawn's unused location, null in JS.
        const format = c.u32(o + 4)
        targets.push(format === 0 ? null : { format: name(TEXTURE_FORMATS, format), writeMask: c.u64(o + 16) })
        if (c.bool(o + 8)) blended.push(i)
      }
      for (const i of blended) {
        const o = c.piece(24)
        const component = (k) => ({
          operation: name(BLEND_OPERATIONS, c.u32(k)),
          srcFactor: name(BLEND_FACTORS, c.u32(k + 4)),
          dstFactor: name(BLEND_FACTORS, c.u32(k + 8)),
        })
        const blend = { color: component(o), alpha: component(o + 12) }
        if (targets[i]) targets[i].blend = blend
      }
      fragment = { entryPoint, targets }
    }
    this.make(RENDER_PIPELINE, h, device, [layout, vertexModule, fragmentModule], () => {
      const desc = {
        layout: layout ? layout.obj : 'auto',
        vertex: { module: vertexModule.obj, entryPoint: vertexEntry, buffers },
        primitive,
        multisample,
      }
      if (depthStencil) desc.depthStencil = depthStencil
      if (fragment) desc.fragment = { module: fragmentModule.obj, entryPoint: fragment.entryPoint, targets: fragment.targets }
      if (label !== undefined) desc.label = label
      return device.obj.createRenderPipeline(desc)
    })
  }

  // DeviceCreateCommandEncoderTransfer, WireCmd 44 (32 bytes), with no
  // descriptor.
  deviceCreateCommandEncoder(c) {
    const t = c.piece(32)
    const device = this.get(DEVICE, c.u32(t + 12))
    if (c.bool(t + 16)) throw new WireError('a command encoder with a descriptor, outside the subset')
    this.make(COMMAND_ENCODER, c.handle(t + 20), device, [], () => device.obj.createCommandEncoder())
  }

  // CommandEncoderBeginComputePassTransfer, WireCmd 11 (32 bytes), with no
  // descriptor.
  commandEncoderBeginComputePass(c) {
    const t = c.piece(32)
    const enc = this.get(COMMAND_ENCODER, c.u32(t + 12))
    if (c.bool(t + 16)) throw new WireError('a compute pass with a descriptor, outside the subset')
    const pass = this.allocate(COMPUTE_PASS, c.handle(t + 20))
    pass.device = enc.device
    pass.encoder = enc
    this.record(enc, [], () => {
      pass.obj = enc.obj.beginComputePass()
    })
  }

  // CommandEncoderBeginRenderPassTransfer, WireCmd 12 (24 bytes),
  // WGPURenderPassDescriptorTransfer (48), a
  // WGPURenderPassColorAttachmentTransfer (56) per color attachment and a
  // WGPURenderPassDepthStencilAttachmentTransfer (40) when it has one.
  commandEncoderBeginRenderPass(c) {
    const t = c.piece(24)
    const enc = this.get(COMMAND_ENCODER, c.u32(t + 12))
    const h = c.handle(t + 16)
    const d = c.piece(48)
    c.unchained(d, 'WGPURenderPassDescriptor')
    if (c.u32(d + 36) !== 0) throw new WireError('an occlusion query set, outside the subset')
    if (c.bool(d + 40)) throw new WireError('timestamp writes, outside the subset')
    const label = c.str(d + 8)
    const n = c.count(d + 24)
    const p = c.piece(56 * n)
    const args = []
    const colors = []
    for (let i = 0; i < n; i++) {
      const o = p + 56 * i
      c.unchained(o, 'WGPURenderPassColorAttachment')
      const view = this.get(TEXTURE_VIEW, c.u32(o + 4), true)
      const resolve = this.get(TEXTURE_VIEW, c.u32(o + 12), true)
      args.push(view, resolve)
      const slice = c.u32(o + 8)
      colors.push({
        view,
        resolve,
        depthSlice: slice === UNDEFINED32 ? undefined : slice,
        loadOp: name(LOAD_OPS, c.u32(o + 16)),
        storeOp: name(STORE_OPS, c.u32(o + 20)),
        clearValue: { r: c.f64(o + 24), g: c.f64(o + 32), b: c.f64(o + 40), a: c.f64(o + 48) },
      })
    }
    let depth
    if (c.bool(d + 32)) {
      const o = c.piece(40)
      c.unchained(o, 'WGPURenderPassDepthStencilAttachment')
      const view = this.get(TEXTURE_VIEW, c.u32(o + 4))
      args.push(view)
      depth = {
        view,
        depthLoadOp: name(LOAD_OPS, c.u32(o + 8)),
        depthStoreOp: name(STORE_OPS, c.u32(o + 12)),
        depthClearValue: c.f32(o + 16),
        depthReadOnly: c.bool(o + 20),
        stencilLoadOp: name(LOAD_OPS, c.u32(o + 24)),
        stencilStoreOp: name(STORE_OPS, c.u32(o + 28)),
        stencilClearValue: c.u32(o + 32),
        stencilReadOnly: c.bool(o + 36),
      }
    }
    const pass = this.allocate(RENDER_PASS, h)
    pass.device = enc.device
    pass.encoder = enc
    this.record(enc, args, () => {
      const desc = {
        colorAttachments: colors.map((a) => (a.view ? {
          view: a.view.obj,
          resolveTarget: a.resolve ? a.resolve.obj : undefined,
          depthSlice: a.depthSlice,
          loadOp: a.loadOp,
          storeOp: a.storeOp,
          clearValue: a.clearValue,
        } : null)),
      }
      if (depth) desc.depthStencilAttachment = { ...depth, view: depth.view.obj }
      if (label !== undefined) desc.label = label
      pass.obj = enc.obj.beginRenderPass(desc)
    })
  }

  // CommandEncoderCopyBufferToBufferTransfer, WireCmd 14 (56 bytes).
  commandEncoderCopyBufferToBuffer(c) {
    const t = c.piece(56)
    const enc = this.get(COMMAND_ENCODER, c.u32(t + 12))
    const source = this.get(BUFFER, c.u32(t + 16))
    const sourceOffset = c.u64(t + 24)
    const destination = this.get(BUFFER, c.u32(t + 32))
    const destinationOffset = c.u64(t + 40)
    const size = c.size(t + 48)
    this.record(enc, [source, destination], () => {
      enc.obj.copyBufferToBuffer(source.obj, sourceOffset, destination.obj, destinationOffset, size)
    })
  }

  // CommandEncoderCopyTextureToBufferTransfer, WireCmd 16 (16 bytes), its
  // WGPUTexelCopyTextureInfoTransfer (24), WGPUTexelCopyBufferInfoTransfer
  // (24) and WGPUExtent3DTransfer (12).
  commandEncoderCopyTextureToBuffer(c) {
    const t = c.piece(16)
    const enc = this.get(COMMAND_ENCODER, c.u32(t + 12))
    const s = c.piece(24)
    const texture = this.get(TEXTURE, c.u32(s))
    const source = {
      mipLevel: c.u32(s + 4),
      origin: { x: c.u32(s + 8), y: c.u32(s + 12), z: c.u32(s + 16) },
      aspect: name(TEXTURE_ASPECTS, c.u32(s + 20)),
    }
    const b = c.piece(24)
    const bytesPerRow = c.u32(b + 8)
    const rowsPerImage = c.u32(b + 12)
    const buffer = this.get(BUFFER, c.u32(b + 16))
    const destination = {
      offset: c.u64(b),
      bytesPerRow: bytesPerRow === UNDEFINED32 ? undefined : bytesPerRow,
      rowsPerImage: rowsPerImage === UNDEFINED32 ? undefined : rowsPerImage,
    }
    const e = c.piece(12)
    const size = { width: c.u32(e), height: c.u32(e + 4), depthOrArrayLayers: c.u32(e + 8) }
    this.record(enc, [texture, buffer], () => {
      enc.obj.copyTextureToBuffer({ ...source, texture: texture.obj }, { ...destination, buffer: buffer.obj }, size)
    })
  }

  // CommandEncoderFinishTransfer, WireCmd 18 (32 bytes), with no
  // descriptor. An encoder with an error gives a placeholder, and the
  // error is reported now, as Dawn's finish reports it.
  commandEncoderFinish(c) {
    const t = c.piece(32)
    const enc = this.get(COMMAND_ENCODER, c.u32(t + 12))
    if (c.bool(t + 16)) throw new WireError('a finish with a descriptor, outside the subset')
    const e = this.allocate(COMMAND_BUFFER, c.handle(t + 20))
    e.device = enc.device
    if (!enc.obj) return
    if (enc.poison) {
      this.deviceError(enc.device, `the command encoder is invalid: ${enc.poison}`)
      return
    }
    e.obj = this.attempt(enc.device, () => enc.obj.finish())
  }

  // ComputePassEncoderSetPipelineTransfer, WireCmd 36, and
  // RenderPassEncoderSetPipelineTransfer, WireCmd 123 (24 bytes each).
  passEncoderSetPipeline(c, kind, pipelineKind) {
    const t = c.piece(24)
    const pass = this.get(kind, c.u32(t + 12))
    const pipeline = this.get(pipelineKind, c.u32(t + 16))
    this.record(pass, [pipeline], () => pass.obj.setPipeline(pipeline.obj))
  }

  // ComputePassEncoderSetBindGroupTransfer, WireCmd 33, and
  // RenderPassEncoderSetBindGroupTransfer, WireCmd 118 (32 bytes each),
  // then the dynamic offsets, a uint32_t each.
  passEncoderSetBindGroup(c, kind) {
    const t = c.piece(32)
    const pass = this.get(kind, c.u32(t + 12))
    const index = c.u32(t + 16)
    const group = this.get(BIND_GROUP, c.u32(t + 20), true)
    const offsets = c.u32s(c.count(t + 24))
    this.record(pass, [group], () => pass.obj.setBindGroup(index, group ? group.obj : null, offsets))
  }

  // ComputePassEncoderDispatchWorkgroupsTransfer, WireCmd 27 (32 bytes).
  computePassEncoderDispatchWorkgroups(c) {
    const t = c.piece(32)
    const pass = this.get(COMPUTE_PASS, c.u32(t + 12))
    const x = c.u32(t + 16)
    const y = c.u32(t + 20)
    const z = c.u32(t + 24)
    this.record(pass, [], () => pass.obj.dispatchWorkgroups(x, y, z))
  }

  // ComputePassEncoderEndTransfer, WireCmd 29, and
  // RenderPassEncoderEndTransfer, WireCmd 109 (16 bytes each).
  passEncoderEnd(c, kind) {
    const t = c.piece(16)
    const pass = this.get(kind, c.u32(t + 12))
    this.record(pass, [], () => pass.obj.end())
  }

  // RenderPassEncoderSetVertexBufferTransfer, WireCmd 127 (40 bytes).
  renderPassEncoderSetVertexBuffer(c) {
    const t = c.piece(40)
    const pass = this.get(RENDER_PASS, c.u32(t + 12))
    const slot = c.u32(t + 16)
    const buffer = this.get(BUFFER, c.u32(t + 20), true)
    const offset = c.u64(t + 24)
    const size = c.size(t + 32)
    this.record(pass, [buffer], () => pass.obj.setVertexBuffer(slot, buffer ? buffer.obj : null, offset, size))
  }

  // RenderPassEncoderDrawTransfer, WireCmd 105 (32 bytes).
  renderPassEncoderDraw(c) {
    const t = c.piece(32)
    const pass = this.get(RENDER_PASS, c.u32(t + 12))
    const vertexCount = c.u32(t + 16)
    const instanceCount = c.u32(t + 20)
    const firstVertex = c.u32(t + 24)
    const firstInstance = c.u32(t + 28)
    this.record(pass, [], () => pass.obj.draw(vertexCount, instanceCount, firstVertex, firstInstance))
  }

  // QueueSubmitTransfer, WireCmd 83 (24 bytes), and the command buffers'
  // ids. One invalid command buffer refuses the whole submit, as Dawn's.
  queueSubmit(c) {
    const t = c.piece(24)
    const queue = this.get(QUEUE, c.u32(t + 12))
    const commands = c.u32s(c.count(t + 16)).map((id) => this.get(COMMAND_BUFFER, id))
    if (!queue.obj) return
    for (const cb of commands) {
      if (!cb.obj) {
        this.deviceError(queue.device, 'a submit of an invalid command buffer')
        return
      }
    }
    this.attempt(queue.device, () => queue.obj.submit(commands.map((cb) => cb.obj)))
  }

  // QueueWriteBufferTransfer, WireCmd 84 (40 bytes), and the data.
  queueWriteBuffer(c) {
    const t = c.piece(40)
    const queue = this.get(QUEUE, c.u32(t + 12))
    const buffer = this.get(BUFFER, c.u32(t + 16))
    const offset = c.u64(t + 24)
    const n = c.count(t + 32)
    const data = c.data(n)
    if (!queue.obj) return
    if (!buffer.obj) {
      this.deviceError(queue.device, 'a write into an invalid buffer')
      return
    }
    this.attempt(queue.device, () => queue.obj.writeBuffer(buffer.obj, offset, data, 0, n))
  }

  // QueueWriteTextureTransfer, WireCmd 86 (24 bytes), its
  // WGPUTexelCopyTextureInfoTransfer (24), the data, its
  // WGPUTexelCopyBufferLayoutTransfer (16) and WGPUExtent3DTransfer (12).
  queueWriteTexture(c) {
    const t = c.piece(24)
    const queue = this.get(QUEUE, c.u32(t + 12))
    const n = c.count(t + 16)
    const s = c.piece(24)
    const texture = this.get(TEXTURE, c.u32(s))
    const destination = {
      mipLevel: c.u32(s + 4),
      origin: { x: c.u32(s + 8), y: c.u32(s + 12), z: c.u32(s + 16) },
      aspect: name(TEXTURE_ASPECTS, c.u32(s + 20)),
    }
    const data = c.data(n)
    const l = c.piece(16)
    const bytesPerRow = c.u32(l + 8)
    const rowsPerImage = c.u32(l + 12)
    const layout = {
      offset: c.u64(l),
      bytesPerRow: bytesPerRow === UNDEFINED32 ? undefined : bytesPerRow,
      rowsPerImage: rowsPerImage === UNDEFINED32 ? undefined : rowsPerImage,
    }
    const e = c.piece(12)
    const size = { width: c.u32(e), height: c.u32(e + 4), depthOrArrayLayers: c.u32(e + 8) }
    if (!queue.obj) return
    if (!texture.obj) {
      this.deviceError(queue.device, 'a write into an invalid texture')
      return
    }
    this.attempt(queue.device, () => queue.obj.writeTexture({ ...destination, texture: texture.obj }, data, layout, size))
  }

  // QueueOnSubmittedWorkDoneTransfer, WireCmd 81 (32 bytes), answered by
  // ReturnQueueWorkDoneCallbackTransfer, ReturnWireCmd 162 (56 bytes).
  queueOnSubmittedWorkDone(c) {
    const t = c.piece(32)
    const queue = this.get(QUEUE, c.u32(t + 12))
    const manager = c.handle(t + 16)
    const future = c.big(t + 24)
    const done = (status, message) => {
      if (this.over) return
      const m = encoder.encode(message)
      const w = answer(56 + pad8(m.length), RETURN_QUEUE_WORK_DONE)
      w.dv.setUint32(12, manager.id, true)
      w.dv.setUint32(16, manager.gen, true)
      w.dv.setBigUint64(24, future, true)
      w.dv.setUint32(32, status, true)
      putString(w, 40, 56, m)
      this.send(w.b)
      this.later()
    }
    if (!queue.obj) {
      done(WORK_DONE_ERROR, 'the queue is invalid')
      return null
    }
    let work
    try {
      work = Promise.resolve(queue.obj.onSubmittedWorkDone())
    } catch (err) {
      work = Promise.reject(err)
    }
    work.then(this.safe(() => done(WORK_DONE_SUCCESS, '')), this.safe((err) => done(WORK_DONE_ERROR, messageOf(err))))
    return null
  }

  // SurfaceConfigureTransfer, WireCmd 139 (16 bytes), and
  // WGPUSurfaceConfigurationTransfer (48), then its view formats. The
  // client chains nothing to it: no color management struct comes.
  surfaceConfigure(c) {
    const t = c.piece(16)
    const surface = this.get(SURFACE, c.u32(t + 12))
    const s = c.piece(48)
    c.unchained(s, 'WGPUSurfaceConfiguration')
    const device = this.get(DEVICE, c.u32(s + 4))
    const format = c.u32(s + 8)
    const usage = c.big(s + 16)
    const alpha = c.u32(s + 40)
    const views = c.u32s(c.count(s + 32))
    const width = c.u32(s + 24)
    const height = c.u32(s + 28)
    if (!device.obj) return
    // A configure ends the configuration before it, whether or not it
    // takes, as vzrun's does (host/macos/dawn.cc, surface_configure): a
    // refused one leaves no drawable, the next tick says so, and the
    // client configures again. What the page cannot take is refused here,
    // as Dawn's validation refuses it, before the host's surface is asked.
    // A size no texture of the device can have is one of those:
    // createTexture does not throw for it, it gives an invalid texture.
    // The format is one of the two presentation modes the surface says
    // (cell/gpu.h, GPU_MODE_*), as on the Mac. The present mode is Fifo or
    // left to the host: a canvas is shown at the screen's refresh by the
    // browser's compositor, so a frame at once, torn or not, and a
    // mailbox are not to be had, and are refused rather than given Fifo.
    // What only the device can say, and says later, a view format the
    // format cannot have, a usage a surface's texture cannot have, no
    // memory, leaves the stream its error and a texture that draws nothing.
    if (this.surface.configured) surface.obj.unconfigure()
    this.surface.configured = false
    const known = (table, v) => v < table.length && table[v] !== undefined
    const most = device.obj.limits.maxTextureDimension2D
    const present = c.u32(s + 44)
    let refused = null
    if (usage > 0xffffffffn) refused = `a surface usage of ${usage}, with bits the JS API does not have`
    else if (!known(TEXTURE_FORMATS, format)) refused = `a surface format of ${format}, which has no JS name`
    else if (!SURFACE_FORMATS.includes(TEXTURE_FORMATS[format])) refused = `a surface format of ${TEXTURE_FORMATS[format]}, which is no presentation mode of the surface`
    else if (!known(ALPHA_MODES, alpha)) refused = `a surface alpha mode of ${alpha}, which a canvas does not have`
    else if (present > PRESENT_FIFO) refused = `a present mode of ${present}, which a canvas does not have: its frames are shown at the screen's refresh`
    else if (width === 0 || height === 0 || width > most || height > most) refused = `a surface of ${width} by ${height}, which no texture of the device can be`
    else {
      for (const f of views) {
        if (!known(TEXTURE_FORMATS, f)) refused = `a surface view format of ${f}, which has no JS name`
      }
    }
    if (refused) {
      this.deviceError(device, refused)
      return
    }
    const config = {
      format: TEXTURE_FORMATS[format],
      usage: Number(usage),
      width,
      height,
      alphaMode: ALPHA_MODES[alpha],
      viewFormats: views.map((f) => TEXTURE_FORMATS[f]),
    }
    this.attempt(device, () => {
      surface.obj.configure(device.obj, config)
      this.surface.device = device
      this.surface.configured = true
    })
  }

  // SurfaceGetCurrentTextureTransfer, WireCmd 140 (28 bytes): the texture
  // under the client's handle is the host's, reused frame after frame, and
  // never destroyed here. With none to give, the handle is a placeholder,
  // as Dawn's server gives an error texture.
  surfaceGetCurrentTexture(c) {
    const t = c.piece(28)
    const surface = this.get(SURFACE, c.u32(t + 12))
    const device = this.get(DEVICE, c.u32(t + 16))
    const e = this.allocate(TEXTURE, c.handle(t + 20))
    e.device = device
    if (!device.obj) return
    const got = this.attempt(device, () => surface.obj.getCurrentTexture())
    if (got && got.texture) e.obj = got.texture
  }

  // SurfacePresentTransfer, WireCmd 141 (16 bytes).
  surfacePresent(c) {
    const t = c.piece(16)
    const surface = this.get(SURFACE, c.u32(t + 12))
    this.attempt(this.surface.device, () => surface.obj.present())
  }

  // UnregisterObjectTransfer, WireCmd 152 (24 bytes): the client's
  // reference is gone. The JS object is left to the collector: a texture,
  // the surface's above all, is never destroyed here.
  unregisterObject(c) {
    const t = c.piece(24)
    const kind = c.u32(t + 12)
    if (!RELEASABLE.has(kind)) throw new WireError(`a release of object type ${kind}, outside the subset`)
    const e = this.get(kind, c.u32(t + 16))
    e.live = false
    e.released = true
    if (e.letGo) {
      e.letGo()
      e.letGo = null // what it held, a shared texture's side, is the collector's
    }
    e.obj = null
  }
}
