-- Can a file's parse be kept on its own and moved into a unit? Parse each
-- file once after the files before it, as sys.compiler.prepare does, and
-- once alone. The difference of a field says what it counts. Then move the
-- one that stands alone and compare every token and node.

-- What a field of a node was seen to hold.
const PLAIN u32 = 1
const TOKEN u32 = 2
const NODE u32 = 4
const TEXT u32 = 8
const OTHER u32 = 16

type Times = rec lex int, parse int, move int, files int, tokens int, nodes int, mixed int, wrong int

fn field n sys.compiler.parse.Node, i int -> u32 = {
  if i == 0 then return n.token
  if i == 1 then return n.a
  if i == 2 then return n.b
  if i == 3 then return n.c
  if i == 4 then return n.d
  n.next
}

fn since start MonoTime -> int = int ((monotime () - start) / 1ns)

fn answer data str = {
  use sys.compiler sys.compiler.parse sys.compiler.lex sys.compiler.prepare
  var text = buffer byte
  var unit = lex.Unit { }
  var parser = parse.Parser { }
  var seen = arr 384 u32
  var times = Times { }
  for pass in 0..2 {
    trim text
    trim unit.tokens
    trim parser.nodes
    unit.bytes = 0
    push text 0
    push unit.tokens lex.Token { }
    times = Times { }
    var pos = 0
    while pos < data.len {
      let path = pos + prepare.FRAME
      let size = int (load u32 data pos)
      let len = int (load u32 data (pos + 4))
      let body = data[path + size..path + size + len]
      pos = (path + size + len + 7) / 8 * 8
      let base = text.len
      let first = unit.tokens.len
      let node = parser.nodes.len
      times.files = times.files + 1
      let t0 = monotime ()
      parse.put text body
      let issue = lex.scan_at unit text[base..text.len] base
      assert issue.len == 0
      let t1 = monotime ()
      parser.fault = parse.OK
      parser.top = 0
      parser.comments = 0
      parser.last = 0
      parser.pos = first
      var input = parse.Input { text[0..text.len], unit.tokens[0..unit.tokens.len] }
      parse.file parser input "" None
      assert parser.fault == parse.OK
      let t2 = monotime ()
      times.lex = times.lex + int ((t1 - t0) / 1ns)
      times.parse = times.parse + int ((t2 - t1) / 1ns)
      -- Slot zero of each stays empty, so a zero is absent in both.
      var own_text = buffer byte
      var own = lex.Unit { }
      var apart = parse.Parser { }
      push own_text 0
      push own.tokens lex.Token { }
      parse.put own_text body
      let _ = lex.scan_at own own_text[1..own_text.len] 1
      apart.pos = 1
      var alone = parse.Input { own_text[0..own_text.len], own.tokens[0..own.tokens.len] }
      parse.file apart alone "" None
      let count = own.tokens.len - 1
      let made = apart.nodes.len - 1
      let place = if node == 0 then 1 else node
      assert count == unit.tokens.len - first && made == parser.nodes.len - place
      times.tokens = times.tokens + count
      times.nodes = times.nodes + made
      let d_text = u32 (base - 1)
      let d_token = u32 (first - 1)
      let d_node = u32 (place - 1)
      if pass == 0 then {
        -- Bases that are equal do not tell fields apart.
        if d_token == 0 || d_node == 0 || d_token == d_node then continue
        for i in 1..apart.nodes.len {
          let n = apart.nodes[i]
          let m = parser.nodes[place - 1 + i]
          for k in 0..6 {
            let x = field n k
            let y = field m k
            if x == 0 && y == 0 then continue
            let slot = int (byte n.kind) * 6 + k
            let what = if x == y then PLAIN else if y < x then OTHER else if y - x == d_token then TOKEN else if y - x == d_node then NODE else if y - x == d_text then TEXT else OTHER
            seen[slot] = seen[slot] | what
          }
        }
        continue
      }
      var tokens = buffer lex.Token
      var nodes = buffer parse.Node
      let t3 = monotime ()
      for i in 0..count {
        let t = own.tokens[1 + i]
        push tokens lex.Token { t.offset + d_text, t.length, t.kind, t.bad_escape }
      }
      for i in 0..made {
        var n = apart.nodes[1 + i]
        let slot = int (byte n.kind) * 6
        n.token = moved n.token seen[slot] d_token d_node
        n.a = moved n.a seen[slot + 1] d_token d_node
        n.b = moved n.b seen[slot + 2] d_token d_node
        n.c = moved n.c seen[slot + 3] d_token d_node
        n.d = moved n.d seen[slot + 4] d_token d_node
        n.next = moved n.next seen[slot + 5] d_token d_node
        push nodes n
      }
      times.move = times.move + since t3
      for i in 0..count {
        let x = tokens[i]
        let y = unit.tokens[first + i]
        if x.offset != y.offset || x.length != y.length || x.kind != y.kind || x.bad_escape != y.bad_escape then times.wrong = times.wrong + 1
      }
      for i in 0..made {
        let x = nodes[i]
        let y = parser.nodes[place + i]
        var same = byte x.kind == byte y.kind && x.flags == y.flags
        for k in 0..6 { if field x k != field y k then same = false }
        if !same then times.wrong = times.wrong + 1
      }
    }
  }
  for i in 0..seen.len {
    let s = seen[i]
    if s == 0 || s & (s - 1) == 0 then continue
    times.mixed = times.mixed + 1
    print "mixed kind " (i / 6) " field " (i % 6) " holds " s "\n"
  }
  print "local files " times.files " tokens " times.tokens " nodes " times.nodes " mixed " times.mixed " wrong " times.wrong "\n"
  print "local us lex " (times.lex / 1000) " parse " (times.parse / 1000) " move " (times.move / 1000) "\n"
}

fn moved x u32, what u32, tokens u32, nodes u32 -> u32 = {
  if x == 0 then return 0
  if what == TOKEN then return x + tokens
  if what == NODE then return x + nodes
  x
}

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 32 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    answer bytes[0..n]
    try send tx (copy "D")
  }
  print "compiler: done\n"
}
