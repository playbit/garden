-- wgpu.texture: GPUTexture's methods.

-- TextureCreateViewTransfer with no descriptor: the texture's default
-- view, all of it as it was made.
fn createview g ref Gpu, texture Texture -> TextureView = {
  room g 32;
  let id = newid g OBJ_TEXTURE_VIEW;
  put MakeDefault { size = 32, cmd = CMD_TEXTURE_CREATE_VIEW, self = texture.id, result = Handle { id, 0 } } 32;
  TextureView { id };
};

fn release g ref Gpu, texture Texture = unregister g OBJ_TEXTURE texture.id;
