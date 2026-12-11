-- A scripted llm= for exercising Home against the real source cell. Withhold
-- Done on the first ask: only a checked, rejected block can trigger a repair.
fn main = {
  let _, boot = endpoint sys.llm.Grant
  for grant in boot {
    var g = grant
    if let out = g.tx then if let inbox = g.rx then {
      var attempt = 0
      var cancelled = false
      var feedback = false
      for m in inbox {
        let h = try std.llm.header m
        if h.kind == u32 std.llm.Text && m.len > 24 && sys.home.real.starts m[24..m.len] "The compiler says:" then feedback = true
        if h.kind == u32 std.llm.Cancel then cancelled = true
        if h.kind == u32 std.llm.Go then {
          attempt = attempt + 1
          if attempt == 1 then {
            emit (clone out) h.id "``"
            emit (clone out) h.id "`g\nfn helper -> int = 42\n\nfn broken -> int = {\n"
            print "homestream: holding the open fence\n"
            std.time.sleep 5000ms
            emit (clone out) h.id "  false\n}\n```\n"
          } else {
            assert cancelled && feedback
            print "homestream: repair received compiler feedback before Done\n"
            emit (clone out) h.id "```g\nfn broken -> int = helper ()\nfn main = print (broken ())\n```"
            try send out (sys.llm.done h.id { status = std.llm.Stop } "")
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
