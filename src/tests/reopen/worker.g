-- A second display that can present while the first has no owner.
fn main boot rchan std.scene.host.Boot = {
  var s = try recv boot
  let tx = s.gpusend
  let rx = s.gpurecv
  let down = s.send
  let up = s.recv
  let pixels = s.memory
  std.scene.worker.serveon (try tx) (try rx) (try down) (try up) 512 512 (try pixels)
}
