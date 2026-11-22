-- std.wgpu.texture: GPUTexture's methods.

-- TextureCreateViewTransfer with no descriptor: the texture's default
-- view, all of it as it was made.
fn createview g ref Gpu, texture Texture -> TextureView = {
  room 32
  let h = newid g ObjTextureView
  put MakeDefault { size = 32, cmd = CmdTextureCreateView, self = texture.id, result = h } 32
  TextureView { h.id }
}

fn release g ref Gpu, texture Texture = unregister g ObjTexture texture.id
