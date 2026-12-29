-- A compiler that never answers, for tests/compiler/jobs.py.
fn main job sys.compiler.guest.Job = { loop { std.time.sleep 1000ms } }
