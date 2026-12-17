-- Supply the two grant forms in cell/llm.h without a running GPU
-- or model. Both ends move through optional fields of a record.
fn main output wchan llm_probe.Grant = {
  let gpu, replies = channel arr byte 1
  try send output llm_probe.Grant { kind = 2, gputx = Some gpu, gpurx = Some replies }
  let client, input = channel arr byte 1
  try send output llm_probe.Grant { kind = 1, tx = Some client, rx = Some input }
}
