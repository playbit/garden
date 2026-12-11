-- A scripted llm= for exercising Home against the real source cell. Withhold
-- Done on the first ask: only a checked, rejected block can trigger a repair.
fn main = {
  let _, boot = endpoint sys.llm.Grant
  for grant in boot {
    var g = grant
    if let out = g.tx then if let inbox = g.rx then {
      use std.llm
      std.time.sleep 10000ms
      try send out (encode llm.Header { magic = llm.MAGIC, kind = u32 llm.Ready })
      var attempt = 0
      var cancelled = false
      var feedback = false
      var hold = false
      var held = u32 0
      var inspect = false
      var body = false
      var scrubbed = false
      for m in inbox {
        use sys.home.real
        let h = try llm.header m
        if h.kind == u32 llm.Ask then {
          hold = false
          inspect = false
          body = false
          scrubbed = false
        }
        if h.kind == u32 llm.Text && m.len > 24 then {
          if real.ends m[24..m.len] "inspect the code" then inspect = true
          if sys.home.source.contains m[24..m.len] "print (broken ())" then body = true
          if sys.home.source.contains m[24..m.len] "= b.len > 0" then scrubbed = true
        }
        if h.kind == u32 llm.Text && m.len > 24 && real.ends m[24..m.len] "hold for discard" then hold = true
        if h.kind == u32 llm.Text && m.len > 24 && real.starts m[24..m.len] "The compiler says:" then feedback = true
        if h.kind == u32 llm.Cancel then {
          cancelled = true
          if held == h.id then print "home_stream: discarded ask cancelled\n"
        }
        if h.kind == u32 llm.Go then {
          attempt = attempt + 1
          if inspect then {
            assert body && scrubbed
            print "home_stream: follow-up received the current main body and scrub fn\n"
            emit (clone out) h.id "The app prints the result of broken.\n\n```\ntype mismatch: expected int, found bool\nfn main = false\n```\n\n```text\n42\n```\n\n- ```text\n  fn main = {}\n  ```"
            try send out (sys.llm.done h.id { status = llm.Stop } "")
          } else if hold then {
            held = h.id
            cancelled = false
            emit (clone out) h.id "fn helper -> int = 42\nfn pending = {\n"
            print "home_stream: waiting for discard\n"
          } else if held != 0 then {
            assert cancelled
            emit (clone out) h.id "fn main = print 42"
            try send out (sys.llm.done h.id { status = llm.Stop } "")
            print "home_stream: answered after discard\n"
            held = 0
          } else if attempt == 1 then {
            emit (clone out) h.id "``"
            emit (clone out) h.id "`g\nfn helper -> int = value ()\n\nfn broken -> int = {\n"
            print "home_stream: holding the open fence\n"
            std.time.sleep 5000ms
            emit (clone out) h.id "  false\n}\nfn value -> int = 42\n```\n"
          } else {
            assert cancelled && feedback
            print "home_stream: repair received compiler feedback before Done\n"
            emit (clone out) h.id "```g\nfn broken -> int = helper ()\nscrub fn nonempty b view byte -> bool = b.len > 0\nfn main = print (broken ())\n```"
            try send out (sys.llm.done h.id { status = llm.Stop } "")
          }
        }
      }
    }
  }
}

fn emit out wchan std.scene.Msg, id u32, payload str = {
  var record = buffer byte
  let header = encode std.llm.Header { magic = std.llm.MAGIC, kind = u32 std.llm.Piece, id = id, size = u32 payload.len }
  for c in header { push record c }
  for c in payload { push record c }
  try send out (copy record[0..record.len])
}
