fn main = exit shared.count
fn launch = shared.each {
  let bytes = arr 32 byte
  let p = try decode prog wchan int (encode bytes)
  let w, _ = channel int
  let _ = spawn prog p w
}
fn nested input rchan prog wchan int = drop input

fn admit instance ref cap Instance, binary ref cap Memory, assets ref opt cap Memory, heap ref opt cap Space, data ref opt cap Space, arg ref opt prog wchan int = {
  let _, _, _ = std.instance.start instance "test" binary 1024 assets 2097152 heap data arg
}
