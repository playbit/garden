-- run: home_source: independent source visits keep their commits
-- run: home_branches: stale draft, exact merge and concurrent changes
-- run: home_source: branch drafts and late comparisons stay separate
-- run: home_branches: stable promotion checks its destination and keeps the reviewed commit
-- Each Agent branch is a stable object even when the title changes.
-- A Source notification invalidates both sides of an in-flight comparison.
fn main = {
  use sys.home sys.home.data sys.home.real sys.home.work sys.home.files
  sourcebrowser ()
  data.live = false
  data.begin ()
  data.branch "main" ""
  data.branch "stable" ""
  let t = data.say data.MAIN "South Pier" ""
  let u = data.say data.MAIN "High tide" ""
  assert t == 2 && u == 3
  let a = files.bywindow home.frame.FILES
  let b = files.bywindow (home.frame.FILES - 1)
  let root = work.ensure t
  let other = work.ensure u
  data.hassession[t] = true
  data.diffs[t] = data.Refused
  real.nasks = 0
  home.sources.read (root - 3)
  assert real.nasks == 1 && data.same real.asks[0].where (data.refname t)
  trim real.text
  real.historybytes "1020304050607080900010203040506070809000102030405060708090000000 merge "
  for _ in 0..65536 { real.historybytes "x" }
  real.historybytes "\n2020304050607080900010203040506070809000102030405060708090000000 merge next\n"
  assert !real.cut && real.text.len < 340 && real.ends real.text "...\n2020304050607080900010203040506070809000102030405060708090000000 merge next\n"
  trim real.text
  files.visit a root (root - 1)
  files.visit b other (other - 1)
  var outline = buffer int
  assert files.makeoutline a (ref outline) == 1 && outline.len == 5
  let d = work.composer a
  let _ = std.ui.set (ref d.field) d.text "Keep UTC"
  assert (work.composer b).field.len == 0
  files.visit a root (root - 2)
  let p = work.page a
  let request = real.Ask { kind = real.AskAfter, cell = p.ticket }
  p.after.state = data.Asked
  data.rediff t
  p.after.state = data.Asked
  work.received request 0 "old"
  assert p.after.state == data.Asked
  work.received { kind = real.AskAfter, cell = p.ticket } 0 "new"
  assert p.after.state == data.Filled && data.same p.after.text "new"
  data.threads[t].name = home.look.words "Pier"
  assert work.ensure t == root && data.same (home.sources.node root).name "Pier"
  files.travel a (-1)
  assert a.place.id == root - 1 && b.place.id == other - 1
  let kept = work.composer a
  assert data.same kept.text[0..kept.field.len] "Keep UTC"
  editing ()
  overtaken ()
  preview ()
  print "home_source: branch drafts and late comparisons stay separate\n"
  promotion ()
}

-- A ref can move while one browser is waiting for a definition.
-- A visit or a late gateway answer must never switch to the other tip.
-- Run uses the selected snapshot even after main moved.
-- Upstream shares main's new tip and stable holds the previous one.
-- Neither history visit can borrow the edit target of a named ref.
fn sourcebrowser = {
  use sys.home.sources sys.home sys.home.real sys.home.data sys.home.files sys.home.work std.gateway
  real.cut = false
  real.nasks = 0
  real.nsent = 0
  let head = "1020304050607080900010203040506070809000102030405060708090000000\n"
  sources.head 0 0 head
  assert real.nasks == 1 && real.asks[0].kind == real.AskRefName
  real.nsent = 1
  real.finish gateway.SOURCE_CHANGED
  let root = sources.tips[0].id
  assert sources.dynamic root
  sources.listed root 0 "-- top\nnamespace tide_clock  -- Sample tides\n"
  let space = sources.key (sources.node root).first - 1
  sources.listed space 0 "1020304050607080900010203040506070809000102030405060708090000000 fn caption -> str\n3020304050607080900010203040506070809000102030405060708090000000 fn main startup std.start.Grants  -- clock\n"
  let item = sources.key (sources.node space).first
  assert data.same (sources.path item) "tide_clock.caption"
  let a = files.bywindow home.frame.FILES
  let b = files.bywindow (home.frame.FILES - 1)
  files.visit a root item
  files.visit b files.SOURCES files.REFS
  var outline = buffer int
  assert files.makeoutline a (ref outline) == 3
  assert outline.len == 5
  assert sources.editable root == data.MAIN && sources.editable item == data.MAIN
  sources.checked 0 gateway.SOURCE_CHANGED (home.look.words "2020304050607080900010203040506070809000102030405060708090000000")
  assert sources.tips[0].id != root
  assert sources.editable root == -1 && sources.editable item == -1
  assert data.same (sources.node (sources.node item).root).tag head[0..64]
  assert a.place.id == item && b.place.id == files.REFS
  assert sources.runnable space == space && sources.runnable (item - 1) == space
  assert sources.runnable item == 0
  assert data.same (sources.node space).tag "3020304050607080900010203040506070809000102030405060708090000000"
  files.travel a (-1)
  files.travel a 1
  assert a.place.root == root && a.place.id == item
  real.nasks = 0
  sources.press item
  sources.preview (ref sources.previews[0]) item
  assert real.nasks == 1 && real.asks[0].cell == item
  real.nasks = 0
  sources.received item 0 "fn caption -> str = \"Pier\""
  assert sources.previews[0].state == data.Filled && sources.previews[1].state == data.Unasked
  sources.previews[0].first = 24
  sources.preview (ref sources.previews[1]) item
  assert real.nasks == 0 && sources.previews[1].state == data.Filled
  assert data.same sources.previews[1].code sources.previews[0].code
  assert sources.previews[1].first == 0 && sources.previews[0].first == 24
  let latest = sources.tips[0].id
  real.nasks = 0
  assert real.queue real.AskTree latest "" "" ""
  real.nsent = 1
  let tx, rx = channel std.scene.Msg 1
  var g = gateway.Gateway { out = tx, inbox = rx }
  var part = arr 1024 byte
  store part 0 (u32 gateway.MsgSourceOut)
  store part 4 (u32 1016)
  part[8] = 45
  part[9] = 45
  part[1023] = 10
  for _ in 0..66 { real.take (ref g) part }
  assert !real.cut && sources.listing.len > 65536
  for c in "namespace tide_clock\nbinary c.accountstore\n1020304050607080900010203040506070809000102030405060708090000000 scrub raw fn readkey a int\n" {
    push sources.listing c
  }
  real.finish 0
  assert sources.listing.len == 0
  let binary = sources.key (sources.node latest).first - 2
  assert (sources.node binary).kind == sources.Binary
  assert data.same (sources.path (binary - 1)) "readkey"
  assert data.same (sources.node (binary - 1)).tag "fn"
  let newer = sources.key (sources.node latest).first - 1
  sources.listed newer 0 "1020304050607080900010203040506070809000102030405060708090000000 fn caption -> str\n2020304050607080900010203040506070809000102030405060708090000000 fn main file std.open_file.OpenFile\n"
  let caption = sources.key (sources.node newer).first
  assert sources.runnable newer == 0 && sources.runnable (caption - 1) == 0
  sources.preview (ref sources.previews[1]) caption
  assert real.nasks == 1 && data.same real.asks[0].where (sources.node latest).tag
  real.nasks = 0
  sources.checked 2 gateway.SOURCE_CHANGED (sources.node latest).tag
  sources.checked 1 0 (sources.node latest).tag
  assert sources.tips[1].id == 0 && sources.tips[1].state == data.Refused
  sources.checked 1 gateway.SOURCE_CHANGED (sources.node root).tag
  work.opencommit b (sources.node latest).tag
  let detached = b.place.root
  assert sources.editable detached == -1 && sources.latest (sources.node detached) == 0
  work.opencommit b head[0..64]
  assert b.place.root != detached && b.place.root != root && sources.editable b.place.root == -1
  work.opencommit b (sources.node latest).tag
  assert b.place.root == detached && sources.editable latest == data.MAIN
  print "home_source: independent source visits keep their commits\n"
}

-- The editor writes only what was read. A reviewed merge is addressed
-- by commit, and a new draft after the merge keeps the thread open.
-- Another session committed the same tree from a different base.
-- A new branch waits in the queue while another conversation takes its
-- number. The request still goes out, and its answer starts nothing.
fn overtaken = {
  use sys.home.branch sys.home sys.home.data
  let a = home.files.bywindow home.frame.FILES
  let p = branch.page a.window
  p.window = a.window
  p.action = branch.New
  p.step = branch.Naming
  let _ = std.ui.set (ref p.field) p.input "West Pier"
  branch.confirm p
  let t = p.thread
  assert p.step == branch.Probe && data.discuss (arr 16 byte) 2 "Cove" "Draft" "make the sky grey"
  assert data.threads[t].state == data.Project
  let tx, sent = channel std.scene.Msg 2
  let other, rx = channel std.scene.Msg 2
  var g = std.gateway.Gateway { out = tx, inbox = rx }
  assert branch.sendone (ref g) a.window
  branch.answer a.window 1 "" ""
  assert p.step == branch.Failed && data.threads.len == t + 1
  p.step = branch.Idle
  drop sent
  drop other
}

fn editing = {
  use sys.home.branch sys.home sys.home.data std.gateway sys.home.real
  let a = home.files.bywindow home.frame.FILES
  let p = branch.page a.window
  let t = data.start "Pier label" "main"
  real.nasks = 0
  real.nsent = 0
  branch.begin a branch.Edit t "tide_clock.caption"
  let tx, rx = channel std.scene.Msg 2
  var g = gateway.Gateway { out = tx, inbox = rx }
  assert p.step == branch.Opening && branch.sendone (ref g) a.window
  let resume = try recv g.inbox
  assert load u32 resume 8 == u32 gateway.SourceOpen && load u32 resume 12 == gateway.SOURCE_RESUME
  branch.answer a.window 0 "" ""
  assert p.step == branch.Session
  let pin = "1020304050607080900010203040506070809000102030405060708090000000"
  var info = buffer 512 byte
  data.addtext (ref info) (data.refname t)
  push info 32
  data.addtext (ref info) pin
  push info 32
  data.addtext (ref info) pin
  push info 32
  data.addtext (ref info) real.ZERO_HASH
  push info 10
  branch.answer a.window 0 info ""
  assert p.step == branch.Read
  branch.answer a.window 0 "fn caption -> str = \"Pier\"" ""
  assert p.step == branch.Editing && !branch.leave a
  let code = "fn caption -> str = \"East Pier\""
  assert std.ui.set (ref p.field) p.code code
  branch.confirm p
  assert branch.sendone (ref g) a.window
  let put = try recv g.inbox
  assert load u32 put 8 == u32 gateway.SourcePut
  assert load u32 put 12 == gateway.SOURCE_IF_SESSION | gateway.SOURCE_DEFINITION
  assert data.same put[24..56] (sha256 (encode p.draft))
  assert data.same put[200..218] "tide_clock.caption"
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  assert p.step == branch.Editing && data.same p.code[0..p.field.len] code
  p.step = branch.Idle
  branch.begin a branch.Commit t ""
  assert p.step == branch.Opening
  branch.answer a.window 0 "" ""
  branch.answer a.window 0 info ""
  branch.answer a.window 0 "" ""
  assert p.step == branch.Failed && data.diffs[t] == data.Unasked && branch.leave a
  p.step = branch.Publish
  data.diffs[t] = data.Filled
  branch.answer a.window 3 "" ""
  assert p.step == branch.Failed && data.diffs[t] == data.Unasked && real.has p.note "garden src conflicts" && branch.leave a
  let head = "1020304050607080900010203040506070809000102030405060708090000000\n"
  branch.begin a branch.Merge t ""
  branch.answer a.window 0 head ""
  branch.answer a.window 0 "~ tide_clock.caption\n" ""
  assert p.step == branch.Review
  branch.confirm p
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  branch.answer a.window 0 "2020304050607080900010203040506070809000102030405060708090000000\n" ""
  assert p.step == branch.Failed && !data.concluded t
  p.step = branch.Review
  branch.confirm p
  let other = info.len - 2
  info[other] = 49
  branch.answer a.window 0 info ""
  assert p.step == branch.Failed && !data.concluded t
  info[other] = 48
  p.step = branch.Review
  branch.confirm p
  branch.answer a.window 0 info ""
  assert p.step == branch.CleanTree && branch.sendone (ref g) a.window
  let tree = try recv g.inbox
  assert load u32 tree 8 == u32 gateway.SourceHash && data.same tree[128..192] pin
  let changed = "2020304050607080900010203040506070809000102030405060708090000000\n"
  branch.answer a.window 0 changed ""
  assert p.step == branch.Failed && !data.concluded t
  info[(data.refname t).len + 1] = 50
  p.step = branch.Review
  branch.confirm p
  branch.answer a.window 0 info ""
  branch.answer a.window 0 head ""
  branch.answer a.window 0 head ""
  assert p.step == branch.Integrate && branch.sendone (ref g) a.window
  let merge = try recv g.inbox
  assert load u32 merge 8 == u32 gateway.SourceMerge
  assert data.same merge[128..132] "main" && data.same merge[792..856] pin
  branch.answer a.window 0 "" ""
  branch.answer a.window 0 info ""
  branch.answer a.window 0 changed ""
  assert p.step == branch.Failed && !data.concluded t
  p.step = branch.VerifyDraft
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  assert p.step == branch.Verify
  data.touched (data.refname t)
  branch.answer a.window 0 head ""
  assert p.step == branch.Failed && !data.concluded t
  print "home_branches: stale draft, exact merge and concurrent changes\n"
}

-- Run Draft uses this session revision, never the snapshot or a later
-- edit. Cancelling a request also retires its queued gateway replies.
-- With no session open, the branch's head is what was saved last.
fn preview = {
  use sys.home sys.home.real sys.home.data sys.home.sharing sys.home.sources sys.home.frame
  use sys.home.files sys.home.finder sys.home.branch std.gateway
  let t = data.start "North pier" "main"
  let code = home.work.ensure t - 3
  let pin = "1020304050607080900010203040506070809000102030405060708090000000"
  let tree = "2020304050607080900010203040506070809000102030405060708090000000"
  let entry = "3020304050607080900010203040506070809000102030405060708090000000"
  sources.listed code 0 "namespace tide_clock\n"
  let space = sources.key (sources.node code).first
  sources.listed space 0 "1020304050607080900010203040506070809000102030405060708090000000 fn main startup std.start.Grants\n1020304050607080900010203040506070809000102030405060708090000000 fn caption -> str\n"
  assert sources.runnable (sources.key (sources.node space).first - 1) == space
  let window = frame.FILES
  let tx, rx = channel std.scene.Msg 2
  var g = gateway.Gateway { out = tx, inbox = rx }
  real.nasks = 0
  real.nsent = 0
  sharing.rundraft window space ""
  sharing.answer real.asks[0] gateway.SOURCE_CHANGED "" "No source session is named thread-2-work."
  assert real.asks[1].kind == real.AskDraftHash && real.sendone (ref g) 1
  let head = try recv g.inbox
  assert load u32 head 8 == u32 gateway.SourceHash && load u32 head 12 == 0
  let branchname = data.refname t
  assert data.same head[128..128 + branchname.len] branchname
  sharing.answer real.asks[1] 0 "3020304050607080900010203040506070809000102030405060708090000000 - tide_clock.main" ""
  assert real.asks[2].kind == real.AskStatus && data.same real.asks[2].where entry
  finder.leave window
  real.nasks = 0
  sharing.rundraft window space ""
  assert real.asks[0].kind == real.AskDraft && sharing.receiving ()
  var state = buffer 512 byte
  data.addtext (ref state) (data.refname t)
  push state 32
  data.addtext (ref state) pin
  push state 32
  data.addtext (ref state) tree
  push state 32
  data.addtext (ref state) real.ZERO_HASH
  push state 10
  sharing.answer real.asks[0] 0 state ""
  let lookup = real.asks[1]
  assert lookup.kind == real.AskDraftHash && data.same lookup.name "tide_clock.main"
  assert real.sendone (ref g) 1
  let msg = try recv g.inbox
  let draft = real.Draft { home.look.unhex pin, home.look.unhex tree }
  assert load u32 msg 8 == u32 gateway.SourceHash && load u32 msg 12 == gateway.SOURCE_IF_SESSION
  assert data.same msg[24..56] (sha256 (encode draft))
  let session = data.sessionname t
  assert data.same msg[56..56 + session.len] session
  finder.leave window
  let answer = "3020304050607080900010203040506070809000102030405060708090000000 - tide_clock.main"
  sharing.rundraft window space lookup.other
  sharing.answer lookup 0 answer ""
  assert real.nasks == 3 && sharing.root.len == 0
  sharing.answer real.asks[2] gateway.SOURCE_CHANGED "" ""
  assert sharing.phase == sharing.Closed && real.has (finder.page window).message "changed"
  sharing.rundraft window space lookup.other
  sharing.answer real.asks[3] 0 answer ""
  assert real.asks[4].kind == real.AskStatus && data.same real.asks[4].where entry
  assert data.same (sources.node space).tag pin
  finder.leave window
  let editor = window - 1
  let root = (sources.node code).parent
  (files.bywindow window).place = files.Place { root = root, id = root - 1 }
  (files.bywindow editor).place = files.Place { root = root, id = space }
  frame.count = 2
  frame.stack[0].id = editor
  frame.stack[1].id = window
  home.rail.active = window
  sources.returnto space
  assert frame.opening == editor
  (files.bywindow window).place.id = space
  sources.returnto space
  assert frame.opening == window
  (branch.page editor).step = branch.Editing
  sources.returnto space
  assert frame.opening == editor && (branch.page editor).step == branch.Editing
}

-- Promotion uses the commit that was displayed, even when main moves.
-- Changing the destination requires another review.
-- A session named stable can disappear after HEAD returned its base.
fn promotion = {
  use sys.home.branch sys.home sys.home.data sys.home.real std.gateway
  let a = home.files.bywindow home.frame.FILES
  let p = branch.page a.window
  let old = "1020304050607080900010203040506070809000102030405060708090000000\n"
  let head = "2020304050607080900010203040506070809000102030405060708090000000\n"
  assert branch.leave a
  real.nasks = 0
  real.nsent = 0
  home.sources.tips[1].state = data.Asked
  home.sources.head 1 0 head
  assert real.nasks == 1 && real.asks[0].kind == real.AskRefName
  real.nsent = 1
  data.touched "stable"
  real.finish gateway.SOURCE_CHANGED
  assert home.sources.tips[1].state == data.Unasked
  branch.begin a branch.Promote data.STABLE head[0..64]
  branch.answer a.window 0 head ""
  data.touched "stable"
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  assert p.step == branch.Failed && branch.leave a
  branch.begin a branch.Promote data.STABLE head[0..64]
  branch.answer a.window 0 head ""
  assert p.step == branch.Session
  branch.answer a.window 0 "main ..." ""
  assert p.step == branch.Failed && branch.leave a
  branch.begin a branch.Promote data.STABLE head[0..64]
  branch.answer a.window 0 old ""
  assert p.step == branch.Session
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  assert p.step == branch.Compare
  branch.answer a.window 0 "~ tide_clock.caption\n" ""
  assert p.step == branch.Review
  branch.confirm p
  branch.answer a.window 0 head ""
  assert p.step == branch.Failed && branch.leave a
  branch.begin a branch.Promote data.STABLE head[0..64]
  branch.answer a.window 0 old ""
  assert p.step == branch.Session
  branch.answer a.window gateway.SOURCE_CHANGED "" ""
  branch.answer a.window 0 "~ tide_clock.caption\n" ""
  data.touched "main"
  branch.confirm p
  branch.answer a.window 0 old ""
  let tx, rx = channel std.scene.Msg 1
  var g = gateway.Gateway { out = tx, inbox = rx }
  assert p.step == branch.Integrate && branch.sendone (ref g) a.window
  let merge = try recv g.inbox
  assert load u32 merge 8 == u32 gateway.SourceMerge
  assert data.same merge[128..134] "stable" && data.same merge[792..856] head[0..64]
  print "home_branches: stable promotion checks its destination and keeps the reviewed commit\n"
}
