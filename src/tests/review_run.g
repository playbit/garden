-- In Home's place, the exact result of a review runs before it is
-- published. The gateway, Source and init are the ones that Garden ships.
-- tests/review-run.py boots it and reads what the programs print.
const APP str = "const ICON str = blob \"./weather/icon.svg\"\n\nfn main startup std.start.Grants = {\n  print \"app: \" (weather.read () + weather.trend ()) \" \" ICON.len \"\\n\"\n  var held = startup\n  if let rx = held.scenein then for _ in rx { }\n}\n"

-- A program that starts another of the same project. Init prepares both
-- before the first one runs.
const PAIR str = "fn child rx rchan int = { for n in rx { print \"pair: child \" n \"\\n\" } }\n\nfn main startup std.start.Grants = {\n  let tx, rx = channel int 1\n  let made = spawn prog child rx\n  let _ = send tx 1\n  print \"pair: \" (if let _ = made then \"started\" else \"alone\") \"\\n\"\n  var held = startup\n  if let scene = held.scenein then for _ in scene { }\n}\n"

-- Weather 100 has a program, trend 1 and a small icon. Anna made the trend
-- 2. Ben made the reading 20 and drew a larger icon.
fn weather side int, bindings str, read str, trend str, icon str = {
  use sys.review
  var set = buffer byte
  review.add (ref set) "app.g" APP
  review.add (ref set) "bindings" bindings
  review.add (ref set) "pair.g" PAIR
  var body = buffer byte
  review.put (ref body) "fn read -> int = "
  review.put (ref body) read
  review.put (ref body) "\n\nfn trend -> int = "
  review.put (ref body) trend
  review.put (ref body) "\n"
  review.add (ref set) "weather.g" body
  review.add (ref set) "weather/icon.svg" icon
  review.give side set
}

const SMALL str = "<svg/>\n"
const LARGE str = "<svg></svg>\n"

type Answer = rec status int, cell u32, incarnation u64

-- An ERROR, which the gateway sends before anything reaches Source.
const REFUSED int = -1000

fn answer g ref std.gateway.Gateway -> Answer = {
  var a = Answer { }
  sys.review.begin ()
  for m in g.inbox {
    let kind = std.gateway.kind m
    let p = std.gateway.payload m
    if kind == u32 std.gateway.MsgStarted then {
      a.cell = load u32 p 0
      a.incarnation = load u64 p 8
    }
    sys.review.take kind p
    if let d = std.gateway.done m then {
      a.status = d.result
      return a
    }
    if let _ = std.gateway.fault m then {
      a.status = REFUSED
      return a
    }
  }
  panic "the gateway closed"
}

fn tell g ref std.gateway.Gateway, message str -> Answer = {
  assert std.gateway.forward g message
  answer g
}

fn ask g ref std.gateway.Gateway, text str = {
  let digest = sha256 text
  var sent = 0
  loop {
    let r = tell g (std.gateway.review text digest sent)
    sent = std.gateway.next sent text.len
    if sent == text.len then {
      sys.review.compared digest r.status
      return
    }
    assert r.status == std.gateway.SOURCE_CONTINUE
  }
}

fn run g ref std.gateway.Gateway, program str, set str, test bool -> Answer = {
  let digest = sha256 set
  var sent = 0
  loop {
    let r = tell g (std.gateway.preview program set digest sent test)
    sent = std.gateway.next sent set.len
    if sent == set.len then return r
    assert r.status == std.gateway.SOURCE_CONTINUE
  }
}

fn started g ref std.gateway.Gateway, program str, set str -> Answer = {
  let r = run g program set false
  if r.status < 0 || r.incarnation == 0 then {
    print "review: not started, status " r.status "\n" sys.review.said[0..sys.review.said.len]
    panic "no run"
  }
  r
}

-- A set as the frames that RUN takes.
fn framed out ref buffer byte, side int = {
  use sys.review
  trim out
  for n in review.sets[side].start..review.sets[side].end {
    let bytes = review.entries[n].bytes
    review.add out (review.named n) review.revisions[bytes.start..bytes.end]
  }
}

-- Check a candidate as a review does, and take the bytes it answered for.
fn checked g ref std.gateway.Gateway, out ref buffer byte = {
  use sys.review
  ask g (review.request (source_review.none ()))
  if review.outcome != review.Compared then print review.said[0..review.said.len]
  assert review.outcome == review.Compared && review.same review.programs[0..review.programs.len] "app.main\npair.main\n"
  framed out review.CANDIDATE
}

fn revisions bindings str = {
  sys.review.reset ()
  weather sys.review.BASE bindings "10" "1" SMALL
  weather sys.review.TARGET bindings "10" "2" SMALL
  weather sys.review.SOURCE bindings "20" "1" LARGE
}

-- The bytes of a program for another machine, whole and in two pieces. They
-- come after what Source says of the layout, and nothing starts. One that
-- needs artwork, another program or one Bedrock has no such bytes.
fn binaries g ref std.gateway.Gateway, set str, large str = {
  use std.gateway sys.review
  var first = arr 32 byte
  for i in 0..2 {
    let files = if i == 0 then set else large
    let digest = sha256 files
    var sent = 0
    var a = Answer { status = gateway.SOURCE_CONTINUE }
    while a.status == gateway.SOURCE_CONTINUE && sent < files.len {
      a = tell g (gateway.binary "alone.main" files digest sent)
      sent = gateway.next sent files.len
    }
    assert a.status == 0 && a.incarnation == 0 && sent == files.len
    let start = 8 + int (load u32 review.answer 4)
    let hash = sha256 review.answer[start..review.answer.len]
    assert review.answer.len > start + 4096 && (i == 0 || review.same first hash)
    first = hash
  }
  let art = tell g (gateway.binary "app.main" set (sha256 set) 0)
  assert art.status == 2 && review.same review.said[0..review.said.len] "source: app.main needs artwork, other programs or a Bedrock of its own\n"
  let pair = tell g (gateway.binary "pair.main" set (sha256 set) 0)
  assert pair.status == 2 && review.same review.said[0..review.said.len] "source: pair.main needs artwork, other programs or a Bedrock of its own\n"
  let system = tell g (gateway.binary "alone.system.main" set (sha256 set) 0)
  assert system.status == 2 && review.same review.said[0..review.said.len] "source: alone.system.main needs artwork, other programs or a Bedrock of its own\n"
  let both = gateway.piece gateway.SourceDerive (gateway.SOURCE_BINARY | gateway.SOURCE_LINK) "alone.main" set (sha256 set) 0
  assert (tell g (gateway.message gateway.MsgSource "" both)).status == REFUSED
  let form = gateway.piece gateway.SourceDerive (gateway.SOURCE_BINARY | gateway.SOURCE_FORMAT) "alone.main" set (sha256 set) 0
  assert (tell g (gateway.message gateway.MsgSource "" form)).status == REFUSED
  print "review: gave a program's bytes\n"
}

const ALONE str = "fn main = { print \"alone: here\\n\" }\n"
const SYSTEM str = "fn main = {\n  bedrock \"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\"\n  print \"system: here\\n\"\n}\n"

-- What Home may not ask for, and a selection that is not what it says.
fn refusals g ref std.gateway.Gateway, set str, large str = {
  use std.gateway sys.review
  assert (tell g (gateway.message gateway.MsgSource "" (gateway.piece gateway.SourceDerive 0 "app.main" set (sha256 set) 0))).status == REFUSED
  assert (tell g (gateway.message gateway.MsgSource "" (gateway.piece gateway.SourceDerive gateway.SOURCE_LINK "app.main" set (sha256 set) 0))).status == REFUSED
  let last = gateway.next 0 large.len
  assert (tell g (gateway.message gateway.MsgSource "" (gateway.piece gateway.SourceDerive gateway.SOURCE_LINK "app.main" large (sha256 large) last))).status == -1
  let q = gateway.piece gateway.SourceDerive gateway.SOURCE_LINK "app.main" set (sha256 set) 0
  let share = gateway.AskStart { kind = gateway.MsgStart, flags = gateway.CLIENT, rammib = 64 }
  assert (tell g (gateway.message gateway.MsgStart (encode share)[8..280] q)).status == -1
  let grants = gateway.AskStart { kind = gateway.MsgStart, flags = gateway.CLIENT | 2 }
  assert (tell g (gateway.message gateway.MsgStart (encode grants)[8..280] q)).status == -1
  var other = gateway.preview "app.main" set (sha256 set) 0 false
  other[other.len - 9] = other[other.len - 9] ^ 1
  let changed = tell g other
  let named = tell g (gateway.preview "weather" set (sha256 set) 0 false)
  assert named.status < 0 && named.incarnation == 0 && review.same review.said[0..review.said.len] "source: weather is not a program\n"
  assert changed.status < 0 && changed.incarnation == 0
  print "review: refused what Home may not ask for\n"
}

const WAITS str = "fn main = {\n  print \"waits: started\\n\"\n  loop { std.time.sleep 1000000000 }\n}\n"

-- Its child holds its own handle, so nothing but the end of the whole test
-- ends it.
const KEPT str = "fn child inbox rchan cell, up wchan bool = {\n  let me = try recv inbox\n  try send up true\n  print \"kept: child\\n\"\n  loop { std.time.sleep 1000000000 }\n  let _ = await me\n}\nfn main = {\n  let tx, rx = channel cell 1\n  let up, ready = channel bool 1\n  let c = try spawn cell child rx up\n  try send tx c\n  let _ = try recv ready\n  loop { std.time.sleep 1000000000 }\n}\n"

fn stop g ref std.gateway.Gateway, a ref Answer -> int = {
  assert std.gateway.stop g a.cell a.incarnation
  (answer g).status
}

-- Home may have one program without a window, with exactly a test's memory.
-- The last one runs on, to end with Home's link. This Home manages
-- applications. tests.home_source has what one that does not may stop.
fn tests g ref std.gateway.Gateway, bindings str = {
  use std.gateway sys.review
  var set = buffer byte
  review.add (ref set) "bindings" bindings
  review.add (ref set) "kept.g" KEPT
  review.add (ref set) "waits.g" WAITS
  let q = gateway.piece gateway.SourceDerive gateway.SOURCE_LINK "waits.main" set (sha256 set) 0
  for i in 0..4 {
    let mib = if i == 0 then 0 else if i == 1 then gateway.TEST_MIB - 1 else if i == 2 then gateway.TEST_MIB + 1 else gateway.TEST_MIB
    let ask = gateway.AskStart { kind = gateway.MsgStart, flags = (if i == 3 then gateway.CLIENT else 0), rammib = mib }
    assert (tell g (gateway.message gateway.MsgStart (encode ask)[8..280] q)).status == -1
  }
  var first = run g "waits.main" set true
  assert first.status >= 0 && first.incarnation != 0
  var second = run g "waits.main" set true
  assert second.status >= 0 && stop g (ref first) != 0
  assert stop g (ref second) == 0
  let third = run g "kept.main" set true
  assert third.status >= 0
  print "review: one test at a time\n"
}

-- The head of main, the sessions and the installed roots that Source has.
fn kept g ref std.gateway.Gateway -> buffer byte = {
  var out = buffer byte
  for i in 0..3 {
    use std.gateway
    let sent = if i == 0 then gateway.source g gateway.SourceLog gateway.SOURCE_HEAD "" "main" "" "" "" else gateway.source g (if i == 1 then gateway.SourceSessions else gateway.SourceInstalled) 0 "" "" "" "" ""
    assert sent
    assert (answer g).status == 0
    sys.review.put (ref out) sys.review.answer
  }
  out
}

fn lines text str -> int = {
  var n = 0
  for b in text { if b == 10 then n = n + 1 }
  n
}

-- One revision against itself has nothing to ask, and names its programs.
fn alone bindings str = {
  sys.review.reset ()
  for side in 0..4 { weather side bindings "10" "2" SMALL }
}

-- Once the Mac imported the libraries, plan a candidate, check it and run
-- it. A person edits it, and what was reviewed stays what runs. The edit
-- runs too once it is checked, and so does Main as it is, with nothing
-- published. A program that does not check cannot run. Source gets no
-- commit, session or installed root from any of them. The first request for
-- threads ends this Home.
fn main startup rchan std.gateway.Boot = {
  use sys.review std.gateway
  let opened = gateway.open startup
  var home = try opened
  let held = home.gateway
  var g = try held
  var bindings = buffer byte
  review.put (ref bindings) "G1\n"
  for i in 0..4 {
    let name = if i == 0 then "printbytes" else if i == 1 then "printint" else if i == 2 then "std.start.Grants" else "std.time.sleep"
    loop {
      assert gateway.source g gateway.SourceHash 0 "" "main" name "" ""
      if (answer g).status == 0 then break
      std.time.sleep 200000000
    }
    review.put (ref bindings) name
    push bindings 32
    review.put (ref bindings) review.answer[0..64]
    push bindings 10
  }
  let before = kept (ref g)
  revisions bindings
  ask g (review.request (source_review.none ()))
  assert review.outcome == review.Planned
  revisions bindings
  weather review.CANDIDATE bindings "20" "2" LARGE
  var reviewed = buffer byte
  checked g (ref reviewed)
  let _ = started g "app.main" reviewed
  revisions bindings
  weather review.CANDIDATE bindings "20" "5" LARGE
  let _ = started g "app.main" reviewed
  var edited = buffer byte
  checked g (ref edited)
  let _ = started g "app.main" edited
  let _ = started g "pair.main" edited
  print "review: ran the result and its edit\n"
  var large = buffer byte
  review.put (ref large) edited
  var filler = buffer byte
  for _ in 0..1200000 { push filler 122 }
  review.add (ref large) "zz.txt" filler
  let _ = started g "app.main" large
  refusals g reviewed large
  var own = buffer byte
  review.add (ref own) "alone.g" ALONE
  review.add (ref own) "alone/system.g" SYSTEM
  review.put (ref own) reviewed
  var more = buffer byte
  review.add (ref more) "alone.g" ALONE
  review.put (ref more) large
  binaries g own more
  alone bindings
  var main = buffer byte
  checked g (ref main)
  assert review.items.len == 0
  let _ = started g "app.main" main
  revisions bindings
  weather review.CANDIDATE bindings "true" "5" LARGE
  ask g (review.request (source_review.none ()))
  assert review.outcome == review.Unchecked && review.said.len > 0
  var bad = buffer byte
  framed (ref bad) review.CANDIDATE
  let r = run g "app.main" bad false
  assert r.status < 0 && r.incarnation == 0 && lines review.said == 1
  weather review.CANDIDATE bindings "10\n\nfn odd a Lost = {}" "5" LARGE
  ask g (review.request (source_review.none ()))
  assert review.outcome == review.Unchecked && lines review.said == 1
  let after = kept (ref g)
  assert review.same before after
  tests g bindings
  print "review: passed\n"
  for m in g.inbox { if gateway.kind m == u32 gateway.MsgThreads then return }
}
