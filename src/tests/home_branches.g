-- run: home_source: independent source visits keep their commits
-- run: home_source: branch drafts and late comparisons stay separate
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
  assert files.makeoutline a == 1 && files.outline.len == 5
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
  print "home_source: branch drafts and late comparisons stay separate\n"
}

-- A ref can move while one browser is waiting for a definition.
-- A visit or a late gateway answer must never switch to the other tip.
fn sourcebrowser = {
  use sys.home.sources sys.home sys.home.files sys.home.real sys.home.data
  real.cut = false
  real.nasks = 0
  real.nsent = 0
  let head = "1020304050607080900010203040506070809000102030405060708090000000\n"
  sources.resolved 0 0 head
  let root = sources.tips[0].id
  assert sources.dynamic root
  sources.listed root 0 "-- top\nnamespace tide_clock  -- Sample tides\n"
  let space = sources.key (sources.node root).first - 1
  sources.listed space 0 "1020304050607080900010203040506070809000102030405060708090000000 fn caption -> str\n"
  let item = sources.key (sources.node space).first
  assert data.same (sources.path item) "tide_clock.caption"
  let a = files.bywindow home.frame.FILES
  let b = files.bywindow (home.frame.FILES - 1)
  files.visit a root item
  files.visit b files.SOURCES files.REFS
  assert files.makeoutline a == 3
  assert files.outline.len == 4
  sources.resolved 0 0 "2020304050607080900010203040506070809000102030405060708090000000\n"
  assert sources.tips[0].id != root
  assert data.same (sources.node (sources.node item).root).tag head[0..64]
  assert a.place.id == item && b.place.id == files.REFS
  files.travel a (-1)
  files.travel a 1
  assert a.place.root == root && a.place.id == item
  sources.previews[0].id = item
  sources.previews[0].state = data.Asked
  sources.received item 0 "fn caption -> str = \"Pier\""
  assert sources.previews[0].state == data.Filled && sources.previews[1].state == data.Unasked
  let latest = sources.tips[0].id
  real.nasks = 0
  assert real.queue real.AskTree latest "" "" ""
  real.nsent = 1
  let tx, rx = channel std.scene.Msg 1
  var g = std.gateway.Gateway { out = tx, inbox = rx }
  var part = arr 1024 byte
  store part 0 (u32 std.gateway.MsgSourceOut)
  store part 4 (u32 1016)
  part[8] = 45
  part[9] = 45
  part[1023] = 10
  for _ in 0..66 { real.take (ref g) part }
  assert !real.cut && sources.listing.len > 65536
  for c in "binary c.accountstore\n1020304050607080900010203040506070809000102030405060708090000000 scrub raw fn readkey a int\n" {
    push sources.listing c
  }
  real.finish 0
  assert sources.listing.len == 0
  let binary = sources.key (sources.node latest).first - 1
  assert (sources.node binary).kind == sources.Binary
  assert data.same (sources.path (binary - 1)) "readkey"
  assert data.same (sources.node (binary - 1)).tag "fn"
  print "home_source: independent source visits keep their commits\n"
}
