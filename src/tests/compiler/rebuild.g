-- A typed reply for the standalone driver. Source uses the same compiler
-- with a raw mailbox reply in guest.main.
type Result = rec size int, output opt cap Memory, diagnostic str

type Job = rec input cap Memory, reply wchan Result

fn main job Job = {
  let input = map slice byte job.input
  var output = try memcreate sys.compiler.linker.PROGRAM_MAX
  let size, why = guest.compile input (try map output)
  if why.len != 0 then try send job.reply Result { 0, None, why } else {
    try send job.reply Result { size, Some (clone output), "" }
  }
}
