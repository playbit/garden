-- Exercise the same grants from the checkout and installed supervisors.
-- Keep a real GPU stream across Homes. No model weights are needed.
--   ./run.sh agent=1 incognito=1 home=0 gateway=1 source=2 gpu=3 fs=4 llm=5 \
--     _build/apps/home.g.bin _build/apps/gateway.g.bin _build/apps/source.bin \
--     _build/apps/gpu.g.bin _build/apps/fs.g.bin _build/tests/llm_probe.g.bin
--   _build/garden halt
-- run: llm_probe: GPU
-- run: llm_probe: conversation
fn main boot rchan sys.llm.Grant = run boot 0

-- An installation test can replace Home while a particular answer waits.
fn run boot rchan sys.llm.Grant, hold int = {
  var grant = try recv boot
  let tx = grant.gputx
  let rx = grant.gpurx
  let reader = grant.opens
  let opens = try reader
  std.wgpu.runon (try tx) (try rx) { _ =>
    print "llm_probe: GPU\n"
    answers (clone opens) hold
  }
}

fn answers opens rchan std.llm.Open, hold int = {
  var asks = 0
  for var o in opens {
    print "llm_probe: conversation\n"
    var held = false
    for turn in o.turns {
      match turn {
        std.llm.Say _ _ _ => { }
        std.llm.Go _ => {
          asks = asks + 1
          held = asks == hold
          if held then print "llm_probe: holding ask for replacement\n" else {
            home_stream.emit (ref o) "The local model answered."
            try send o.events std.llm.Done { status = std.llm.Stop }
          }
        }
      }
    }
    if held then print "llm_probe: held conversation dropped\n"
  }
}
