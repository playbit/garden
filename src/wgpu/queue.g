-- wgpu.queue: GPUQueue's methods.

-- QueueWriteBufferTransfer and the data: data into buffer from offset.
-- WebGPU wants the offset and data.len multiples of 4. A command is at
-- most a frame (docs/m7.md 3), so the data goes as commands of at most
-- WRITE_MAX bytes, each a frame of its own, written straight into the
-- queue after what the batch held.
fn writebuffer g ref Gpu, queue Queue, buffer Buffer, offset u64, data view byte = {
  flush g;
  var k = 0;
  while k < data.len {
    let n = if data.len - k < WRITE_MAX then data.len - k else WRITE_MAX;
    let head = encode WriteBuffer { size = u64 (40 + pad8 n), cmd = CMD_QUEUE_WRITE_BUFFER, queue = queue.id, buffer = buffer.id, offset = offset + u64 k, datasize = u64 n };
    frame g GPU_WIRE head data[k..k + n] "";
    k = k + n;
  };
};

-- The most data one write command carries: a frame, less the command's
-- 40 bytes, a multiple of 8.
const WRITE_MAX int = 1048536;

-- QueueWriteTextureTransfer, its WGPUTexelCopyTextureInfoTransfer, the
-- data, then its WGPUTexelCopyBufferLayoutTransfer and
-- WGPUExtent3DTransfer: size texels from data, where layout says they
-- are, into destination. A command is at most a frame, as writebuffer's
-- is, so the rows go as commands of as many whole rows as a frame holds,
-- each a frame of its own written straight into the queue after what the
-- batch held: layout.bytesperrow says where a row begins, and is not 0
-- for more rows than one, as WebGPU has it. One layer.
fn writetexture g ref Gpu, queue Queue, destination TexelCopyTextureInfo, data view byte, layout TexelCopyBufferLayout, size Extent3D = {
  if size.depthorarraylayers != 1 then fail "writetexture: more layers than one";
  let rowbytes = int layout.bytesperrow;
  let rows = int size.height;
  if rowbytes == 0 && rows > 1 then fail "writetexture: rows without bytesperrow";
  let most = if rowbytes == 0 then rows else WRITE_TEXTURE_MAX / rowbytes;
  if most == 0 then fail "writetexture: a row larger than a frame";
  flush g;
  var row = 0;
  while row < rows {
    let k = if rows - row < most then rows - row else most;
    let lo = int layout.offset + row * rowbytes;
    let hi = if rowbytes != 0 && lo + k * rowbytes < data.len then lo + k * rowbytes else data.len;
    if lo > hi || hi - lo > WRITE_TEXTURE_MAX then fail "writetexture: data that is not the rows it is said to be";
    let origin = Origin3D { destination.origin.x, destination.origin.y + u32 row, destination.origin.z };
    let head = encode WriteTexture { size = u64 (80 + pad8 (hi - lo)), cmd = CMD_QUEUE_WRITE_TEXTURE, queue = queue.id, datasize = u64 (hi - lo), destination = CopyTextureDesc { texture = destination.texture.id, miplevel = destination.miplevel, origin = origin, aspect = ASPECT_ALL } };
    let tail = encode WriteTextureEnd { bytesperrow = commandencoder.stride layout.bytesperrow, rowsperimage = UNDEFINED, writesize = Extent3D { size.width, u32 k, 1 } };
    frame g GPU_WIRE head data[lo..hi] tail;
    row = row + k;
  };
};

-- The most data one writetexture command carries: a frame, less the
-- command's 80 bytes, a multiple of 8.
const WRITE_TEXTURE_MAX int = 1048496;

-- QueueSubmitTransfer and the command buffer's id.
fn submit g ref Gpu, queue Queue, commands CommandBuffer = {
  room 32;
  put Submit { 32, CMD_QUEUE_SUBMIT, queue.id, 1 } 24;
  put commands.id 4;
};

-- QueueOnSubmittedWorkDoneTransfer: returns when the work submitted
-- before it is done, true when Dawn says it succeeded.
fn onsubmittedworkdone g ref Gpu, queue Queue -> bool = {
  room 32;
  let future = newfuture g;
  put Ask { 32, CMD_QUEUE_ON_SUBMITTED_WORK_DONE, queue.id, Handle { INSTANCE, 0 }, future } 32;
  wait g future "" == STATUS_SUCCESS;
};

fn release g ref Gpu, queue Queue = unregister g OBJ_QUEUE queue.id;
