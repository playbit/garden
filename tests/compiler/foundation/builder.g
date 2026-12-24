-- Each invocation receives exactly one immutable frozen source request.
type Job = rec input cap Memory, size int, reply wchan arr byte

fn main job Job = {
  let data = map slice byte job.input
  let op = load u32 data 0
  assert op == 0xfffffff8 || op == 0xfffffff9
  tests.compiler.scan.packed_source data[4..job.size] op (clone job.reply) ""
}
