-- A scripted llm= for exercising Home against the real source cell. Withhold
-- Done on the first answer: only a checked, rejected block can trigger a repair.
-- The second answer ends before its error is found, so its repair goes on in
-- the same conversation.
fn main boot rchan sys.llm.Grant = {
  var grant = try recv boot
  let reader = grant.opens
  let opens = try reader
  var attempt = 0
  var cancelled = false
  var feedback = false
  var discarded = false
  for var o in opens {
    var hold = false
    var inspect = false
    var body = false
    var scrubbed = false
    var answered = false
    var says = 0
    for turn in o.turns {
      use std.llm
      match turn {
        llm.Say _ _ said => {
          says = says + 1
          let text = said[0..said.len]
          if sys.home.real.ends text "inspect the code" then inspect = true
          if sys.home.real.ends text "hold for discard" then hold = true
          if sys.home.real.starts text "The compiler says:" then feedback = true
          if sys.home.source.contains text "print (broken ())" then body = true
          if sys.home.source.contains text "= b.len > 0" then scrubbed = true
        }
        llm.Go _ => {
          attempt = attempt + 1
          answered = true
          if attempt == 1 then {
            try send o.events llm.Loading
            std.time.sleep 5000ms
          }
          if inspect then {
            assert body && scrubbed
            print "home_stream: follow-up received the current main body and scrub fn\n"
            emit (ref o) "The app prints the result of broken.\n\n```\ntype mismatch: expected int, found bool\nfn main = false\n```\n\n```text\n42\n```\n\n- ```text\n  fn main = {}\n  ```"
            try send o.events llm.Done { status = llm.Stop }
          } else if hold then {
            answered = false
            emit (ref o) "fn helper -> int = 42\nfn pending = {\n"
            print "home_stream: waiting for discard\n"
          } else if discarded then {
            emit (ref o) "fn main = print 42"
            try send o.events llm.Done { status = llm.Stop }
            print "home_stream: answered after discard\n"
            discarded = false
          } else if attempt == 1 then {
            answered = false
            emit (ref o) "``"
            emit (ref o) "`g\nfn helper -> int = value ()\n\nfn broken -> int = {\n"
            print "home_stream: holding the open fence\n"
            std.time.sleep 5000ms
            emit (ref o) "  false\n}\nfn value -> int = 42\n```\n"
          } else if attempt == 2 then {
            assert cancelled && feedback
            print "home_stream: repair received compiler feedback before Done\n"
            emit (ref o) "fn main -> int = false"
            try send o.events llm.Done { status = llm.Stop }
            says = 0
            feedback = false
          } else {
            assert says == 1 && feedback
            print "home_stream: repair went on in the answer's conversation\n"
            emit (ref o) "```g\nfn broken -> int = helper ()\nscrub fn nonempty b view byte -> bool = b.len > 0\nfn main = print (broken ())\n```"
            try send o.events llm.Done { status = llm.Stop }
          }
        }
      }
    }
    if !answered then {
      cancelled = true
      if hold then {
        discarded = true
        print "home_stream: discarded conversation dropped\n"
      }
    }
  }
}

fn emit o ref std.llm.Open, text str = {
  var off = 0
  while off < text.len {
    let n = if text.len - off < std.llm.PIECE_MAX then text.len - off else std.llm.PIECE_MAX
    var part = buffer std.llm.PIECE_MAX byte
    for c in text[off..off + n] { push part c }
    try send o.events std.llm.Piece { text = part }
    off = off + n
  }
}
