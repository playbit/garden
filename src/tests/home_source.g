-- run: home_source: concluded thread withdrew only the unsent source request
-- run: home_source: a thread query survived a 35-message save
-- run: home_source: presence, retained revisions and review state are independent
-- run: home_source: program selection and cancelled requests keep their revisions separate
-- run: home_source: startup failures and pending scenes preserve other windows
-- run: home_source: private window trials follow the exact entry and draft
-- run: home_source: inspector history and late replies respect cell incarnations
-- run: home_source: old and current AP source links resolved

-- Show Source for an installed cell across old and current source graphs.

-- The AP header straddles two records after both ordinary Home buffers would fill.
-- An older reply can still be in flight when the head of the same ref changes.
fn main = {
  use sys.home.real sys.home sys.home.data sys.home.look
  if look.parsehash "" then panic "empty hash"
  if look.parsehash "00000000000000000000000000000000" then panic "invalid base58 digit"
  if look.parsehash "111111111111111111111111111111111111111111111" then panic "overlong hash"
  assert data.same (try look.parsehash "11111111111111111111111111111111") real.ZERO_HASH
  var ap = std.gateway.Cell { state = std.gateway.Runnable }
  let binary = "/garden/_build/apps/gardenap.g.bin"
  for i in 0..binary.len { ap.name[i] = binary[i] }
  real.cell ap
  real.cells 0
  assert data.ncells == 1
  assert data.cells[0].program.len == 0
  data.live = true
  let tx, rx = channel std.scene.Msg 16
  var gateway = std.gateway.Gateway { out = tx, inbox = rx }
  data.sourceagain "main"
  real.pump (ref gateway)
  assert real.nasks == 1 && real.nsent == 1
  assert real.asks[0].kind == real.AskMains
  if let request = recv gateway.inbox then {
    assert load u32 request 8 == u32 std.gateway.SourceFind
    assert load u32 request 12 == 0
  } else panic "missing main search"
  let prefix = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefgh"
  for i in 100..1100 {
    real.mainbytes "fn "
    real.mainbytes (look.num prefix i)
    real.mainbytes ".main\n"
  }
  real.mainbytes "fn apps.gard"
  real.mainbytes "enap.main\n"
  real.finish 0
  assert data.isprogram (look.num prefix 227)
  assert data.isprogram "apps.gardenap"
  real.pump (ref gateway)
  assert real.nasks == 1 && real.asks[0].kind == real.AskCells
  real.cell ap
  real.finish 0
  assert data.same data.cells[0].program "apps.gardenap.main"
  data.sourceagain "main"
  real.pump (ref gateway)
  real.mainbytes "fn apps.gardenap.main\n"
  data.sourceagain "main"
  real.pump (ref gateway)
  assert real.nasks == 2
  real.finish 0
  assert !data.isprogram "apps.gardenap"
  real.mainbytes "fn apps.gardenap.main\nfn sys.ap.main\n"
  real.finish 0
  real.pump (ref gateway)
  real.cell ap
  real.finish 0
  assert data.same data.cells[0].program "sys.ap.main"
  data.sourceagain "empty"
  real.pump (ref gateway)
  real.finish 2
  real.pump (ref gateway)
  real.cell ap
  real.finish 0
  assert data.cells[0].program.len == 0
  explanationfences ()
  cancelledop ()
  aliaslinks ()
  fragmented ()
  replacement ()
  stopping ()
  crowded ()
  runtimebuilt ()
  launches ()
  availability ()
  discovery ()
  admission ()
  windowtrial ()
  inspectors ()
  print "home_source: old and current AP source links resolved\n"
}

-- Independent runs queue together. A late shared start cannot finish
-- a newly opened dialog. Slot reuse never transfers a preview's source.
fn launches = {
  use sys.home sys.home.real sys.home.sharing sys.home.editor
  real.nasks = 0
  assert real.queue real.AskRun 0 "a.main" "main" ""
  assert real.queue real.AskRun 0 "b.main" "main" ""
  assert real.nasks == 2
  let old = real.Ask { kind = real.AskRun, cell = sharing.generation }
  sharing.close ()
  sharing.phase = sharing.Building
  sharing.answer old (-1) "" "late failure"
  sharing.answer old 7 "" ""
  assert sharing.phase == sharing.Building
  push editor.previews editor.Preview { cell = 7, incarnation = 11 }
  real.nfresh = 1
  real.fresh[0] = home.data.Cell { id = 7, incarnation = 11 }
  editor.refresh ()
  assert editor.preview 7 11 == 0
  real.fresh[0].incarnation = 12
  editor.refresh ()
  assert editor.preview 7 12 == -1 && editor.previews.len == 0
}

-- An operator query and a Source answer both belong to the old link.
-- Replace a trusted Home before its reader closes. A late reply, the old
-- writer closing and Source EOF must leave the new link alone.
fn replacement = {
  use sys.gateway.home sys.gateway sys.gateway.service sys.home.data
  let grants, boots = channel gateway.Boot
  var state = gateway.State { boots = boots }
  var port = gateway.Output { }
  let tx, old = channel arr byte
  let writer, reader = channel arr byte
  gateway.attach state port tx reader true
  var request = gateway.Output { homeGeneration = home.generation }
  assert home.port port (u32 std.gateway.MsgThreads) ""
  if let output = state.homeTx then {
    try send output (try home.next ())
    state.homeTx = Some output
    state.busy = true
  } else panic "missing old writer"
  let answers, packets = channel std.mailbox.Packet 1
  state.service.sourceRx = Some packets
  let next, replies = channel arr byte
  let input, inbox = channel arr byte 1
  gateway.attach state port next inbox false
  assert !home.relaying () && !home.management && !state.busy
  gateway.done request (u32 std.gateway.MsgSource) 42
  assert home.ready ()
  drop answers
  let source = state.service.sourceRx
  if let _ = service.source.replies state request (try source) 1 "" then panic "reply after EOF"
  assert (service.source.closed (ref state.service)).status == service.CLOSED
  drop writer
  drop old
  try send input (copy "new")
  let current = state.inputs.home
  let received = try recv (try current)
  assert data.same received "new" && home.active
  let output = state.homeTx
  try send (try output) received
  assert data.same (try recv replies) "new"
  let ack = state.written
  assert try recv (try ack)
  gateway.closehome state port
  drop grants
}

-- An accepted stop can still be present on the next page. A replacement
-- at the same index completes observation of the old incarnation.
fn stopping = {
  use sys.home.data sys.home.real
  data.acting = 7
  data.actinginc = 41
  data.action = data.Ending
  data.acted 7
  real.nfresh = 0
  real.cell { index = 7, state = std.gateway.Waiting, incarnation = 41 }
  real.cell { index = 8, state = std.gateway.Waiting, incarnation = 2 }
  real.cells 2
  let queued = real.nasks
  data.pause 8
  data.stop 7
  assert real.nasks == queued
  assert data.acting == 7 && data.ended < 0
  real.nfresh = 0
  real.stillrunning = false
  real.cell { index = 7, state = std.gateway.Waiting, incarnation = 42 }
  real.cells 1
  assert data.acting < 0 && data.ended == 7 && data.endedinc == 41
}

-- The 65th live row may be a new window. A role refusal survives a
-- refresh of that client, but never follows it into the next occupant.
fn crowded = {
  use sys.home.data sys.home.real std.gateway
  data.showingcells = false
  real.nfresh = 0
  for i in 0..64 { real.cell { index = u32 i, state = gateway.Waiting, incarnation = 1 } }
  let client = gateway.Cell { index = 64, state = gateway.Waiting, incarnation = 1, flags = real.CLIENT }
  real.cell client
  real.cells 65
  assert data.truncated && data.cellindex 63 < 0
  assert data.ncells == 64 && data.cellindex 64 == 63 && data.showcell == 64
  data.refused 63 true
  real.nfresh = 0
  real.cell client
  real.cells 1
  assert !data.truncated && data.cells[0].role && data.noted == 64
  real.nfresh = 0
  real.cell { index = 64, state = gateway.Waiting, incarnation = 2 }
  real.cells 1
  assert !data.cells[0].role && data.noted == -1
}

-- Both links may build a runtime. Only management can choose a cell to restart.
fn runtimebuilt = {
  use sys.home.editor sys.home sys.home.data
  let result = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n"
  editor.session = data.sessionname 2
  data.management = false
  editor.phase = editor.Building
  editor.answer 0 result ""
  assert editor.phase == editor.Editing && home.real.ends editor.message result[0..64]
  data.management = true
  editor.phase = editor.Building
  editor.answer 0 result ""
  assert editor.phase == editor.Choosing && data.same editor.digest result[0..64]
  assert data.same editor.session (data.sessionname 2)
  editor.close ()
  assert editor.session.len == 0
}

-- The same linked word in two sibling blocks can name different definitions.
fn aliaslinks = {
  use sys.home.source
  sys.home.data.nrefs = 0
  sys.home.real.readshow "fn example = { }\n\nfn firstplace.fs.scale\nfn secondplace.fs.scale\nfn app.firstplace.fs.scale\n"
  var lines = arr 4 str
  var n = source.usescope lines 0 "    use firstplace.fs lib.math" 4
  assert source.linked "fs.scale" lines[0..n] "app" == 2
  assert source.linked "fs.scale" lines[0..n] "" == 0
  n = source.usescope lines n "  }" 2
  assert source.linked "fs.scale" lines[0..n] "" == -1
  n = source.usescope lines n "    use @secondplace.fs" 4
  assert source.linked "fs.scale" lines[0..n] "" == 1
  assert source.linked "@firstplace.fs.scale" lines[0..n] "app" == 0
}

-- Concluding a thread withdraws its unsent edit while preserving the order
-- of other requests. A request on the wire still owns its reply.
fn cancelledop = {
  use sys.home.real sys.home sys.home.llm
  llm.slots[0].used = true
  llm.slots[0].thread = 2
  real.nasks = 0
  real.nsent = 0
  assert real.queue real.AskCells 0 "" "" ""
  assert real.queue real.AskOp 0 "" "" ""
  assert real.queue real.AskMains 0 "" "" ""
  real.nsent = 1
  llm.closed 2
  assert real.nasks == 2 && real.nsent == 1 && real.asks[1].kind == real.AskMains
  assert llm.slots[0].opdone && llm.slots[0].result < 0
  assert real.queue real.AskOp 0 "" "" ""
  real.nsent = 3
  llm.slots[0].opdone = false
  llm.closed 2
  assert real.nasks == 3 && real.nsent == 3 && !llm.slots[0].opdone
  print "home_source: concluded thread withdrew only the unsent source request\n"
}

-- A fenced example stays in chat even when its body looks like G. The
-- following G fence can arrive in pieces and only its own body is staged.
fn explanationfences = {
  use sys.home.llm sys.home sys.home.data
  var p = llm.Stream { start = -1, comments = -1 }
  let s = "See this example:\n````text\n42\n    ````\n- ````\n> ````\n```\nfn bogus = 0\n````\n```\n42\n```\n"
  let _, size = llm.nextdefinition (ref p) s true true
  assert size == 0 && !p.code
  var diagnostic = llm.Stream { start = -1, comments = -1 }
  let report = "The compiler reported:\n```\ntype mismatch: expected int, found bool\nfn main = false\n```"
  let _, diagnosticbytes = llm.nextdefinition (ref diagnostic) report true true
  assert diagnosticbytes == 0 && !diagnostic.code
  var prose = llm.Stream { start = -1, comments = -1 }
  let dotnet = "```\nglobal variables in .NET\nfn main = false\n```"
  for n in 1..dotnet.len + 1 {
    let _, count = llm.nextdefinition (ref prose) dotnet[0..n] (n == dotnet.len) (n == dotnet.len)
    assert count == 0 && !prose.code
  }
  assert !llm.declaration "global variable not initialized" false
  assert llm.declaration "global count int -- Requests handled" false
  assert llm.declaration "global place @Point" false
  assert llm.declaration "global count int;" false && llm.declaration "global place Point;" false
  assert llm.declaration "global count int--note" false && llm.declaration "global count int align\t16" false
  assert llm.declaration "global count(int)" false && llm.declaration "global place@Point" false
  continuedheaders ()
  var inferred = llm.Stream { start = -1, comments = -1 }
  let untagged = "```\nfn main = {}\n```"
  let pos, count = llm.nextdefinition (ref inferred) untagged true true
  assert data.same untagged[pos..pos + count] "fn main = {}\n"
  var list = llm.Stream { start = -1, comments = -1 }
  let example = "- Example:\n\n  ```g\n  fn main = {}\n  ```\n- Example:\n\n  ```\n  fn main = {}\n  ```\n- ```text\n  fn main = {}\n  ```\n> 1. ~~~text\n>    fn bogus = 1\n>    ~~~\n"
  let _, listed = llm.nextdefinition (ref list) example true true
  assert listed == 0 && !list.code
  for close in 0..2 {
    var after = llm.Stream { start = -1, comments = -1 }
    let body = if close == 0 then "- Example:\n\n  ```g\n  fn bogus = {}\n    ```\n\n```g\nfn main = {}\n```" else "- Example:\n\n  ```g\n  fn bogus = {}\n\n```g\nfn main = {}\n```"
    let offset, n = llm.nextdefinition (ref after) body true true
    assert data.same body[offset..offset + n] "fn main = {}\n"
  }
  assert llm.listitem "-" && llm.listitem "1." && !llm.listitem "1" && !llm.listitem "--"
  var emptyitem = llm.Stream { start = -1, comments = -1 }
  let body = "-\n  ```g\n  fn example = {}\n    ```\n\n```g\nfn main = {}\n```"
  let offset, length = llm.nextdefinition (ref emptyitem) body true true
  assert data.same body[offset..offset + length] "fn main = {}\n"
  var q = llm.Stream { start = -1, comments = -1 }
  let mixed = "~~~text\nfn wrong = 0\n~~~\n```g\tapp\nfn right = 1\n```"
  let _, incomplete = llm.nextdefinition (ref q) mixed[0..mixed.len - 1] false false
  assert incomplete == 0 && q.code
  let start, n = llm.nextdefinition (ref q) mixed true true
  assert data.same mixed[start..start + n] "fn right = 1\n"
}

-- Delivery may split any header token. A completed header and the next
-- definition both land before Done. A cut-off header contributes no code.
fn continuedheaders = {
  use sys.home.llm
  continuedheader "fn answer -> -- result type\n\n    -- next line\n    int = 42\n"
  continuedheader "fn identity x ref int ->\n    ref\n    int = x\n"
  continuedheader "fn apply f (fn\n    int -> int) -> int = f 42\n"
  continuedheader "fn echo x ref\n    int -> ref int = x\n"
  continuedheader "fn echo x @app.\n    Point -> @app.Point = x\n"
  continuedheader "fn\n    answer -> int = 42\n"
  continuedheader "scrub fn -- doc\n    present b view byte -> bool = b.len > 0\n"
  continuedheader "type\n    Point = rec value int\n"
  continuedheader "const\n    LIMIT int = 2\n"
  continuedheader "global\n    value int = 42\n"
  continuedheader "persist\n    weight int\n"
  continuedheader "global selected ref\n    int = ref value\n"
  continuedheader "persist state app. -- type namespace\n    State\n"
  continuedheader "persist state app .State\n"
  continuedheader "persist state app\t.\n    State\n"
  continuedheader "persist state app\r.\rState\n"
  continuedheader "global -- storage\n\n    -- its name\n    selected ref\n    int = ref value\n"
  continuedheader "type Callback = (\nfn\n int -> int)\n"
  continuedheader "fn label -> str = {\n  -- }\n  \"escaped \\\" and delimiters (}] --\"\n}\n"
  var unfinished = llm.Stream { start = -1, comments = -1 }
  let _, pending = llm.nextdefinition (ref unfinished) "```\nfn example ->\n```" true true
  assert pending == 0 && !unfinished.code
  var diagnostic = llm.Stream { start = -1, comments = -1 }
  let report = "```\ntype -- checker output\n    mismatch: expected int\nfn main = false\n```"
  let _, size = llm.nextdefinition (ref diagnostic) report true true
  assert size == 0 && !diagnostic.code
}

fn continuedheader first str = {
  let second = "fn main = {}\n"
  var wrapped = sys.home.llm.Stream { start = -1, comments = -1 }
  var block = buffer byte
  for c in "```\n" { push block c }
  for c in first { push block c }
  for c in second { push block c }
  for c in "```\n" { push block c }
  var seen = 0
  for n in 1..block.len + 1 {
    let pos, count = sys.home.llm.nextdefinition (ref wrapped) block[0..n] false false
    if count > 0 then {
      assert sys.home.data.same block[pos..pos + count] (if seen == 0 then first else second)
      seen = seen + 1
    }
  }
  assert wrapped.code && seen == 2
}

-- A source-selected Home can only start a draft. Exercise all four
-- linked START shapes through the public encoders.
fn permissions = {
  use sys.gateway.home std.gateway
  let tx, rx = channel std.scene.Msg 4
  var g = gateway.Gateway { out = tx, inbox = rx }
  let hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  let start = u32 gateway.MsgStart
  assert !home.allowed start (encode (arr 272 byte))
  assert gateway.launch (ref g) "notes.main" "main" "" (arr 32 byte)
  assert !home.allowed start (gateway.payload (try recv g.inbox))
  assert gateway.launch (ref g) "" hash "" (arr 32 byte)
  assert !home.allowed start (gateway.payload (try recv g.inbox))
  assert gateway.restart (ref g) "notes.main" "main" hash 7 11
  assert !home.allowed start (gateway.payload (try recv g.inbox))
  assert gateway.launch (ref g) "notes.main" "main" "home-main" (arr 32 byte)
  assert home.allowed start (gateway.payload (try recv g.inbox))
  assert !home.allowed (u32 gateway.MsgStop) "" && !home.allowed (u32 gateway.MsgPause) ""
  assert !home.allowed (u32 gateway.MsgResume) "" && !home.allowed (u32 gateway.MsgBinaries) ""
  stops (ref g)
}

-- It can stop the test that it started, and no other cell, incarnation or
-- earlier test.
fn stops g ref std.gateway.Gateway = {
  use sys.gateway.service.bounded sys.gateway.home std.gateway
  let stop = u32 gateway.MsgStop
  assert gateway.stop g 7 11
  let asked = try recv g.inbox
  let test = gateway.payload asked
  assert !home.allowed stop test
  bounded.began { cell = 7, incarnation = 11 } true
  assert home.allowed stop test && !home.allowed (u32 gateway.MsgPause) test && !home.allowed stop ""
  let ends = try bounded.deadline ()
  assert !bounded.due () && ends > monotime () && ends <= monotime () + 60sec
  for i in 0..2 {
    assert if i == 0 then gateway.stop g 7 12 else gateway.stop g 8 11
    assert !home.allowed stop (gateway.payload (try recv g.inbox))
  }
  bounded.began { cell = 8, incarnation = 12 } true
  assert !home.allowed stop test
  bounded.expire ()
  assert bounded.due ()
  bounded.began { cell = 9, incarnation = 13 } false
  assert bounded.due ()
}

-- A thread query arrives after the first fragment of a namespace
-- replacement. Home finishes sending the text before it can reply.
fn fragmented = {
  use sys.gateway.home std.gateway
  home.attach false
  permissions ()
  var port = sys.gateway.Output { homeGeneration = home.generation }
  var out = sys.gateway.Output { homeGeneration = home.generation }
  var part = arr 4000 byte
  store part 0 (u32 gateway.MsgSource)
  store part 4 (u32 (35 * 4000 - 8))
  store part 8 (u32 gateway.SourceReplaceAll)
  store part 16 (u32 (35 * 4000 - 8 - 1376))
  if let _ = home.request part port out then assert false
  assert home.port port (u32 gateway.MsgThreads) ""
  store part 0 (u32 gateway.MsgDone)
  for i in 1..35 {
    store part 8 (u32 i)
    if let _ = home.request part port out then assert false
  }
  assert home.relaying () && home.requests == 1
  let done = gateway.TellDone { kind = gateway.MsgDone, size = 16, request = gateway.MsgThreads }
  if let _ = home.request (encode done) port out then assert false
  assert !home.relaying ()
  var complete = false
  for _ in 1..35 {
    let msg = if let m = home.stashed () then m else copy ""
    assert msg.len == 4000
    if let full = home.request msg port out then {
      assert !complete && full.len == 140000
      for i in 1..35 { assert load u32 full (4000 * i + 8) == u32 i }
      complete = true
    }
  }
  assert complete && home.requests == 0
  home.close port
  print "home_source: a thread query survived a 35-message save\n"
}

-- Presence changes cannot create a replica. A completed status read
-- belongs to the exact program and the catalog it was requested for.
-- nothing here answers for init
fn availability = {
  use sys.home.devices sys.home sys.home.real sys.home.files sys.home.data sys.fs.shared
  let a = sha256 "Sketch"
  let b = sha256 "other revision"
  real.nasks = 0
  files.listed = true
  push files.rows files.Entry { id = 1, program = a }
  push files.rows files.Entry { id = 2, program = a }
  push files.rows files.Entry { id = 3, program = b }
  push files.rows files.Entry { id = 4, program = a, conflict = true }
  push files.rows files.Entry { id = 5, desktop = true, target = 2 }
  let tx, _ = channel files.Action 1
  files.requests = Some tx
  devices.refresh ()
  devices.advance ()
  let old = real.asks[0]
  assert real.nasks == 1 && old.kind == real.AskStatus
  real.told std.gateway.ShareChanged
  devices.checked old 0 "installed 0 objects"
  assert devices.state 0 == devices.Checking
  real.nasks = 0
  devices.advance ()
  devices.checked real.asks[0] 0 "on-demand 0 objects"
  assert devices.state (files.original 5) == devices.OnDemand
  devices.advance ()
  assert real.nasks == 2 && data.same real.asks[1].where (shared.hex b)
  devices.checked real.asks[1] 0 "installed 0 objects"
  assert devices.state 2 == devices.Verifying
  devices.advance ()
  assert real.nasks == 3 && real.asks[2].kind == real.AskOpener && data.same real.asks[2].where (shared.hex b)
  var reply = buffer 512 byte
  data.addtext (ref reply) (shared.hex b)
  push reply 32
  data.addtext (ref reply) (shared.hex (sourceof std.open_file.OpenFile))
  push reply 10
  devices.checked real.asks[2] 0 reply
  assert devices.state 2 == devices.Unknown
  let checked = devices.generation
  devices.answered (Some devices.Held { sys.prepare.Status, checked, b, 0 })
  assert devices.state 2 == devices.Unready
  devices.answered (Some devices.Held { sys.prepare.Status, checked, b, 1 })
  devices.answered (Some devices.Held { sys.prepare.Status, checked + 1, b, 0 })
  assert devices.state 2 == devices.Installed
  assert data.same (devices.summary ()) "1 of 4 available offline"
  var peers = std.instances.View { online = 1, count = 3 }
  peers.ids[1][0] = 1
  peers.ids[2][0] = 2
  home.members peers
  assert data.nmachines == 3
  home.members { }
  assert data.nmachines == 1 && data.same (devices.summary ()) "1 of 4 available offline"
  assert data.same (devices.label 3) "Needs review"
  assert devices.retention 0 "published 0 objects" == devices.Missing
  assert devices.retention (-1) "installed 0 objects" == devices.Unknown
  print "home_source: presence, retained revisions and review state are independent\n"
}

-- Local search shows window entries, independent of the active Source ref.
-- A late answer for a different selection cannot change what Open uses.
fn discovery = {
  use sys.home sys.home.finder sys.home.real sys.home.sharing sys.home.frame
  real.nasks = 0
  real.nsent = 0
  finder.received 0 "fn notes.main grants std.start.Grants\nfn tests.reader.main request std.open_file.OpenFile\nfn tide_clock.main startup std.start.Grants\nfn other.main\n"
  assert finder.local.len == 2 && home.data.same (finder.title finder.local[1].name) "Tide clock"
  assert finder.matches finder.local[1].name "TIDE c" && !finder.matches finder.local[0].name "Tide"
  let window = frame.FILES
  let p = finder.page window
  let _ = std.ui.set (ref p.field) p.input "note"
  finder.filter window
  finder.choose window finder.local[0]
  for i in 0..4 { p.input[i] = "tide"[i] }
  finder.filter window
  assert p.item.name.len == 0
  finder.choose window finder.local[1]
  assert real.nasks == 2 && real.asks[1].kind == real.AskProgramHash && home.data.same real.asks[1].where "main"
  let hash = "1020304050607080900010203040506070809000102030405060708090000000 - tide_clock.main"
  finder.resolved window finder.local[0].name 0 hash
  assert p.item.hash[0] == 0
  finder.resolved window finder.local[1].name 0 hash
  assert p.item.hash[0] == 16
  finder.begin window sharing.Window
  assert real.asks[2].kind == real.AskStatus && sharing.receiving ()
  let old = real.asks[2]
  finder.leave window
  sharing.answer old 0 "installed 0 objects" ""
  assert sharing.phase == sharing.Closed && home.launch.owner == 0 && real.nasks == 3
  finder.begin window sharing.Read
  sharing.answer real.asks[3] 0 "on-demand 0 objects" ""
  assert sharing.phase == sharing.Closed && frame.iscode frame.opening
  let code = home.revision.page frame.opening
  assert code.step == home.revision.Entry && std.ap.equal code.pin p.item.hash
  finder.begin window sharing.Read
  let check = real.nasks - 1
  sharing.answer real.asks[check] 0 "failed 1 objects" "Missing asset"
  assert real.asks[check + 1].kind == real.AskEntry
  sharing.answer real.asks[check + 1] 0 "tide_clock.main\nfn main startup std.start.Grants" ""
  assert sharing.phase == sharing.Closed && real.asks[check + 2].kind == real.AskCode
  finder.begin window sharing.Read
  let absent = real.nasks - 1
  sharing.answer real.asks[absent] 0 "failed 0 objects" ""
  sharing.answer real.asks[absent + 1] 2 "" "No local source"
  assert real.asks[absent + 2].kind == real.AskOnDemand
  finder.leave window
  print "home_source: program selection and cancelled requests keep their revisions separate\n"
}

-- A drawing and a standalone program may finish startup before the
-- compositor takes either BootClient. The last slot belongs to one view.
-- The clipboard reply also uses BootClient but takes no scene.
fn admission = {
  use sys.home sys.home.launch sys.home.frame sys.home.drawings std.scene.host sys.home.finder
  let tx, inbox = channel host.Boot 1
  let out, rx = channel host.Boot 1
  let worker = spawn coro drawings.forward inbox out
  for i in 0..home.files.VIEWS - 2 { home.files.sheets[i].scene = drawings.sceneid () }
  launch.windows[0].scene = drawings.sceneid ()
  assert drawings.room ()
  try send tx host.Boot { kind = u32 sys.BootClient, flags = 0x80000000 }
  let _ = try recv rx
  assert drawings.room ()
  try send tx host.Boot { kind = u32 sys.BootClient, cell = 12 }
  let _ = try recv rx
  assert !drawings.room ()
  launch.owner = frame.FILES
  launch.open (Some launch.starter.Started { })
  assert launch.windows[1].scene == 0 && launch.owner == 0
  assert home.real.starts (finder.page frame.FILES).message "Close a window"
  try send tx host.Boot { kind = u32 sys.BootGone, cell = 12 }
  let _ = try recv rx
  drop tx
  try await worker
  assert drawings.room ()
  launch.owner = frame.FILES
  launch.open None
  assert launch.owner == 0 && home.real.starts (finder.page frame.FILES).message "The program could not start"
  launch.owner = frame.FILES
  launch.ready (Some launch.Prepared { status = sys.prepare.NOCOMPILER })
  assert launch.owner == 0 && home.data.same (finder.page frame.FILES).message launch.NOTREADY
  launch.owner = frame.FILES
  launch.ready (Some launch.Prepared { status = sys.prepare.BUSY })
  assert launch.owner == 0 && home.data.same (finder.page frame.FILES).message launch.TOOBUSY
  print "home_source: startup failures and pending scenes preserve other windows\n"
}

-- The selected helper, the branch's tree and its runnable entry are
-- distinct. Reopening the branch must restore the original entry.
fn windowtrial = {
  use sys.home sys.home.real sys.home.revision sys.home.sharing sys.home.data
  let branch = home.look.words "private-south-pier"
  let entry = "tide_clock.main"
  let original = sha256 "North Beach"
  var item = home.programs.Origin { branch = branch, pin = original }
  for c in entry { push item.entry c }
  push home.programs.origins item
  real.nasks = 0
  real.nsent = 0
  revision.reopen branch
  let id = home.frame.opening
  assert home.frame.iscode id
  let p = revision.page id
  assert data.same p.entry entry && std.ap.equal p.pin original
  p.step = revision.Testing
  trim p.selected
  for c in "tide_clock.caption" { push p.selected c }
  p.draft.root = sha256 "South Pier"
  let tx, rx = channel std.scene.Msg 1
  var g = std.gateway.Gateway { out = tx, inbox = rx }
  assert revision.sendone (ref g) id
  if let msg = recv g.inbox then {
    assert load u32 msg 8 == u32 std.gateway.SourceHash
    assert load u32 msg 12 == std.gateway.SOURCE_IF_SESSION
    assert data.same msg[24..56] (sha256 (encode p.draft))
    assert data.same msg[200..200 + entry.len] entry
  } else panic "missing draft check"
  real.nasks = 0
  revision.answer id 0 "1020304050607080900010203040506070809000102030405060708090000000 - tide_clock.main" ""
  assert sharing.action == sharing.Window && home.finder.owner == id
  assert real.nasks == 1 && real.asks[0].kind == real.AskStatus
  let pending = real.asks[0]
  assert revision.canclose id
  sharing.answer pending 0 "installed 0 objects" ""
  assert sharing.phase == sharing.Closed && home.launch.owner == 0
  print "home_source: private window trials follow the exact entry and draft\n"
}

-- A slot is reusable before the inspector's log and capability replies
-- arrive. Neither Back nor a late reply may select the new occupant.
fn inspectors = {
  use sys.home sys.home.data sys.home.real sys.home.running sys.home.files sys.home.cell
  use sys.home.frame std.gateway
  data.live = true
  real.nfresh = 0
  real.cell { index = 5, state = gateway.Waiting, incarnation = 11, share = 3 }
  real.cell { index = 8, state = gateway.Waiting, incarnation = 15, share = 8 }
  real.cells 2
  std.ui.mycell = 3
  running.manage = true
  assert !running.controllable 0 && running.controllable 1
  running.manage = false
  assert !running.controllable 1
  let first = files.bywindow frame.FILES
  let other = files.bywindow (frame.FILES - 1)
  let old = data.cells[0].key
  files.reveal first old
  files.reveal other data.cells[1].key
  let a = running.page first
  let b = running.page other
  assert a.id == 5 && a.inc == 11 && b.id == 8 && b.inc == 15
  assert files.expanded first files.CELLS && files.depth old files.INSTANCES == 3
  a.state = data.Asked
  b.state = data.Asked
  real.nfreshcaps = 1
  cell.capabilitiesread 5 11 1
  real.nfreshcaps = 0
  for i in 0..cell.CAPS + 1 { real.capability { slot = u32 i } }
  cell.capabilitiesread 8 15 (cell.CAPS + 1)
  assert a.state == data.Asked && a.checking
  a.confirm = true
  frame.started = true
  frame.open 5
  real.nfresh = 0
  real.cell { index = 5, state = gateway.Waiting, incarnation = 12, flags = real.CLIENT }
  real.cell { index = 8, state = gateway.Waiting, incarnation = 15 }
  real.cells 2
  data.cells[0].presented = true
  frame.sync ()
  assert frame.index 5 < 0
  cell.verify 2
  assert a.state == data.Refused && b.state == data.Filled
  assert b.ncaps == cell.CAPS && b.total == cell.CAPS + 1
  assert running.row old == -1 && running.row other.place.id == 1
  files.reveal first data.cells[0].key
  assert a.inc == 12 && !a.confirm && a.ncaps == 0
  assert !cell.readlog 5 11 (-1) "" && !a.unavailable && !b.unavailable
  files.travel first (-1)
  assert first.place.id == old && a.inc == 11 && running.row old == -1
  assert cell.readlog 5 11 (-1) "" && a.unavailable && !b.unavailable
  assert b.id == 8 && b.inc == 15 && b.state == data.Filled
  data.cellsowed = false
  running.refresh other
  assert b.state == data.Unasked && b.ncaps == 0 && data.cellsowed
  assert a.inc == 11 && a.unavailable
  print "home_source: inspector history and late replies respect cell incarnations\n"
}
