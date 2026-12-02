-- One durable job for the dedicated transfer client. The sealed record is
-- already durable before queue. Only the worker handling the matching
-- authenticated request can complete it after checking RETAINED(id).
type State = enum#u32 Pending#0 | Retained#1

type Job = rec
  state State,
  id std.fs.Digest,
  account arr 16 byte,
  provider std.fs.Digest

persist jobs buffer Job

fn matches job ref Job, id std.fs.Digest, account arr 16 byte, provider std.fs.Digest -> bool = std.ap.equal job.id id && std.ap.equal job.account account && std.ap.equal job.provider provider

fn queue id std.fs.Digest, account arr 16 byte, provider std.fs.Digest -> bool = {
  if jobs.len == 1 && jobs[0].state == Pending then return matches jobs[0] id account provider
  trim jobs
  push jobs Job { Pending, id, account, provider }
  commit jobs
  true
}

fn complete id std.fs.Digest, account arr 16 byte, provider std.fs.Digest = {
  assert jobs.len == 1 && jobs[0].state == Pending && matches jobs[0] id account provider
  jobs[0].state = Retained
  commit jobs
}
