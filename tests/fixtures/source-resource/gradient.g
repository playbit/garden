const GRADIENT str = blob "6aAimRq5oNMUt6HeD2aSKv3iuccuhE2jVBnhsfn37naE"

type Shader = rec resource str

fn main port cap Mailbox = {
  let resource = Shader { resource = GRADIENT }
  assert resource.resource.len > 0
  tests.gpu_gradient.render port resource.resource
}
