-- Supply the grant in cell/llm.h without a running GPU or model. All
-- three ends move through optional fields of a record.
fn main output wchan sys.llm.Grant = {
  let models, opens = channel std.llm.Open 1
  let gpu, replies = channel std.wgpu.Note 1
  try send output sys.llm.Grant { opens = Some opens, gputx = Some gpu, gpurx = Some replies }
  var chat = try std.llm.open models
  try std.llm.answer (ref chat) 23
  if let _ = recv chat.events then panic "an event before the end"
}
