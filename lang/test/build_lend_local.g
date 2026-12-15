-- expect: ok
-- build: E029 main:4 Actor a variable-size message across cells, Job
-- build: E025 main:7 Schema Local holds cap Any, which stays in its cell
-- A loan needs Bedrock even within one cell. A move may stay local.
type Job = rec m cap Memory, note arr byte
type Local = rec m cap Memory, any opt cap Any
fn main = {
  let tx, rx = channel Job 2
  let m = try memcreate 4096
  try send tx Job { try memcreate 4096, copy "local" }
  try send tx Job { lend m, copy "loan" }
  let out, other = channel Local 1
  await m
  try send out Local { lend m, None }
  drop rx
  drop other
}
