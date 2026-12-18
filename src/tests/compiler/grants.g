-- Supply the two grant forms in cell/llm.h without a running GPU
-- or model. Both ends move through optional fields of a record.
fn main output wchan sys.llm.Grant = {
  use sys.llm
  let gpu, replies = channel std.wgpu.Note 1
  try send output llm.Grant { kind = llm.GRANT_GPU, gputx = Some gpu, gpurx = Some replies }
  let client, input = channel std.scene.Msg 1
  try send output llm.Grant { kind = llm.GRANT_CLIENT, tx = Some client, rx = Some input }
}
