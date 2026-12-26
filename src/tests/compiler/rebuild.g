-- A typed reply for the standalone driver. Source uses the same compiler
-- with a raw mailbox reply in guest.main.
type Result = rec size int, output opt cap Memory, diagnostic str

type Job = rec input cap Memory, length int, reply wchan Result

-- N7 deliberately supplies independent metadata and capacity limits
-- that a normal checked job cannot override.
fn compile data str, dst view byte -> int, str = {
  if data.len < 36 || data[34] != 11 then return guest.compile data dst
  var obj = sys.compiler.arm64.object.create false
  linker.build data[36..data.len] (sys.compiler.guest.descriptor data) 11 dst obj
}

fn main job Job = {
  let input = map slice byte job.input
  var output = try memcreate sys.compiler.linker.PROGRAM_MAX
  let size, why = compile input[0..job.length] (try map output)
  if why.len != 0 then try send job.reply Result { 0, None, why } else {
    try send job.reply Result { size, Some (clone output), "" }
  }
}
