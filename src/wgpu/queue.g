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
    frame g GPU_WIRE head data[k..k + n];
    k = k + n;
  };
};

-- The most data one write command carries: a frame, less the command's
-- 40 bytes, a multiple of 8.
const WRITE_MAX int = 1048536;

-- QueueSubmitTransfer and the command buffer's id.
fn submit g ref Gpu, queue Queue, commands CommandBuffer = {
  room g 32;
  put Submit { 32, CMD_QUEUE_SUBMIT, queue.id, 1 } 24;
  put commands.id 4;
};

-- QueueOnSubmittedWorkDoneTransfer: returns when the work submitted
-- before it is done, true when Dawn says it succeeded.
fn onsubmittedworkdone g ref Gpu, queue Queue -> bool = {
  room g 32;
  let future = newfuture g;
  put Ask { 32, CMD_QUEUE_ON_SUBMITTED_WORK_DONE, queue.id, Handle { INSTANCE, 0 }, future } 32;
  wait g future "" == STATUS_SUCCESS;
};

fn release g ref Gpu, queue Queue = unregister g OBJ_QUEUE queue.id;
