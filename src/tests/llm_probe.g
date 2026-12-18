-- Exercise the same grants from the checkout and installed supervisors.
-- Keep a real GPU stream across clients. No model weights are needed.
--   ./run.sh agent=1 incognito=1 home=0 gateway=1 source=2 gpu=3 fs=4 llm=5 \
--     _build/apps/home.g.bin _build/apps/gateway.g.bin _build/apps/source.bin \
--     _build/apps/gpu.g.bin _build/apps/fs.g.bin _build/tests/llm_probe.g.bin
--   _build/garden halt
-- run: llm_probe: GPU
-- run: llm_probe: client
fn main boot rchan sys.llm.Grant = run boot 0

-- An installation test can replace Home while a particular ask waits.
fn run boot rchan sys.llm.Grant, hold int = {
  var gpu = try recv boot
  assert gpu.kind == sys.llm.GRANT_GPU
  let tx = gpu.gputx
  let rx = gpu.gpurx
  std.wgpu.runon (try tx) (try rx) { _ =>
    print "llm_probe: GPU\n"
    clients (clone boot) hold
  }
}

fn clients boot rchan sys.llm.Grant, hold int = {
  var asks = 0
  for grant in boot {
    use std.llm
    var g = grant
    assert g.kind == sys.llm.GRANT_CLIENT
    let tx = g.tx
    let rx = g.rx
    let out = try tx
    let input = try rx
    print "llm_probe: client\n"
    try send out (encode llm.Header { magic = llm.MAGIC, kind = u32 llm.Ready })
    for m in input {
      let h = try llm.header m
      if h.kind == u32 llm.Go then {
        asks = asks + 1
        if asks == hold then {
          print "llm_probe: holding ask for replacement\n"
          continue
        }
        home_stream.emit (clone out) h.id "The local model answered."
        try send out (sys.llm.done h.id { status = llm.Stop } "")
      }
    }
  }
}
