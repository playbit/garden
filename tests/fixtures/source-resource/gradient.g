resource GRADIENT "shaders/day.wgsl"

type Shader = rec resource str

fn main = {
  let resource = Shader { resource = GRADIENT }
  assert resource.resource.len > 0
  tests.gpugradient.render resource.resource
}
