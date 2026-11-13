-- wgpu.commandencoder: GPUCommandEncoder's methods.

-- CommandEncoderBeginComputePassTransfer, with no descriptor.
fn begincomputepass g ref Gpu, encoder CommandEncoder -> ComputePassEncoder = {
  room g 32;
  let id = newid g OBJ_COMPUTE_PASS_ENCODER;
  put MakeDefault { size = 32, cmd = CMD_COMMAND_ENCODER_BEGIN_COMPUTE_PASS, self = encoder.id, result = Handle { id, 0 } } 32;
  ComputePassEncoder { id };
};

-- CommandEncoderCopyBufferToBufferTransfer.
fn copybuffertobuffer g ref Gpu, encoder CommandEncoder, source Buffer, sourceoffset u64, destination Buffer, destinationoffset u64, size u64 = {
  room g 56;
  put CopyBufferToBuffer { 56, CMD_COMMAND_ENCODER_COPY_BUFFER_TO_BUFFER, encoder.id, source.id, 0, sourceoffset, destination.id, 0, destinationoffset, size } 56;
};

-- CommandEncoderFinishTransfer, with no descriptor: the encoder's
-- commands as a command buffer.
fn finish g ref Gpu, encoder CommandEncoder -> CommandBuffer = {
  room g 32;
  let id = newid g OBJ_COMMAND_BUFFER;
  put MakeDefault { size = 32, cmd = CMD_COMMAND_ENCODER_FINISH, self = encoder.id, result = Handle { id, 0 } } 32;
  CommandBuffer { id };
};

fn release g ref Gpu, encoder CommandEncoder = unregister g OBJ_COMMAND_ENCODER encoder.id;
