-- Same boot type as the compiler, no result for any request.
fn main job builder.Job = {
  assert job.size > 0
  exit 42
}
