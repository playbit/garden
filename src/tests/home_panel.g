-- Multiline history must leave room for the chip and
-- the two actions in Home's signed-out dialog.
-- Fewer lines fit beside the installed-program rows of the sharing dialog.
-- Line-heavy and face-switch-heavy bubbles draw on different budgets.
-- A text of both faces in a shimmer's block (std.ui.shimmer) shimmers
-- in Inter's runs alone: the scene refuses an effect on a run of the
-- color font.
-- Of a thread's notes, what an agent does shimmers and so does the
-- note that it waits while an agent is named in a live Home; no other.
-- A single wrapped literal must leave room for the browsers in front.
-- The mixed cases need the color font, whose range a filesystem with
-- an origin serves (docs/running.md).
fn main = {
  use sys.home.data sys.home std.ui sys.home.editor sys.home.panel std.ui.latin sys.home.sharing
  use sys.home.sign_in sys.home.source std.scene std.text
  if (latin.shaperun "⌚" (latin.medium ())).glyphs[0].font != text.ColorEmoji then panic "no color font: boot with the offline font origin (docs/running.md)"
  ui.start { kind = scene.MsgInfo, w = 1280, h = 800 }
  data.management = true
  data.begin ()
  push data.threads data.Thread { state = data.Open }
  home.selected = home.PageCell
  data.ncells = 1
  data.add (ref data.cells[0].label) "replacement"
  data.add (ref data.machines[0].name) "here"
  data.cells[0].incarnation = 2
  for inc in 1..3 {
    home.selinc = u64 inc
    ui.describe { panel.composer () }
    var chip = false
    for i in 0..ui.count {
      let e = ref ui.els[i]
      if e.kind == ui.TextElement && data.same latin.lines[e.off].run.source "replacement on here" then chip = true
    }
    assert chip == (inc == 2)
  }
  print "home_panel: a reused cell slot supplied no context chip for its old page\n"
  sign_in.dialog = true
  sign_in.error = sign_in.Missing
  assert data.post 0 data.Agent 0 "Agent" "Earlier"
  var message = buffer byte
  for _ in 0..2029 { push message 10 }
  assert data.post 0 data.Agent 0 "Agent" message
  assert data.post 0 data.Agent 0 "Agent" message[0..2026]
  ui.describe {
    panel.view 280
    sign_in.view ()
  }
  assert ui.lost == 0
  var cancel = false
  var submit = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    let label = latin.lines[e.off].run.source
    if data.same label "Cancel" then cancel = true
    if data.same label "Sign in" then submit = true
  }
  assert cancel && submit
  print "home_panel: full history preserved both sign-in actions\n"
  sign_in.dialog = false
  sharing.phase = sharing.Entry
  data.retext 1 message[0..2010]
  for _ in 0..32 {
    for _ in 0..64 { push sharing.pins 97 }
    for b in " App\n" { push sharing.pins b }
  }
  ui.describe {
    panel.view 280
    sharing.view ()
  }
  assert ui.lost == 0
  print "home_panel: full history preserved all 32 installed-program rows\n"
  sharing.phase = sharing.Closed
  editor.viewing = true
  editor.length = 2000
  for i in 0..1000 {
    editor.document[i * 2] = 120
    editor.document[i * 2 + 1] = 10
  }
  editor.loaded ()
  ui.describe {
    panel.view 280
    editor.view ()
  }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0
  print "home_panel: full history preserved the source page and actions\n"
  editor.close ()
  editor.viewing = false
  for b in "app" { push editor.namespace b }
  editor.loaded ()
  editor.note "E008 app.main"
  ui.describe {
    panel.view 280
    editor.view ()
  }
  ui.changes { _ _ _ _ => }
  var run = false
  var diagnostic = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    let label = latin.lines[e.off].run.source
    if data.same label "Run" then run = true
    if data.same label "E008 app.main" then diagnostic = true
  }
  assert run && diagnostic && ui.lost == 0 && ui.dropped == 0
  print "home_panel: full history preserved Run and the diagnostic\n"
  editor.close ()
  var mixed = buffer byte
  for _ in 0..950 { for b in "A⌚" { push mixed b } }
  data.retext 1 mixed
  data.retext 2 mixed
  editor.length = 0
  for _ in 0..20 {
    for b in "-- A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚A⌚\n" {
      editor.document[editor.length] = b
      editor.length = editor.length + 1
    }
  }
  editor.loaded ()
  editor.note "E008 app.main"
  ui.describe {
    panel.view 280
    editor.view ()
  }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0 && ui.nout > 2400
  editor.keyboard = true
  editor.symbols = true
  ui.describe {
    panel.view 280
    editor.view ()
  }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0
  print "home_panel: a mixed-font draft and history fit with the diagnostic\n"
  editor.close ()
  var wide = buffer byte
  for b in "-- ⌚\n" { push wide b }
  for _ in 0..34 {
    for b in "-- " { push wide b }
    for _ in 0..170 { push wide 32 }
    for b in "x\n" { push wide b }
  }
  editor.length = wide.len
  std.blit editor.document[0..wide.len] wide
  editor.loaded ()
  editor.note "E008 app.main"
  ui.describe {
    panel.view 280
    editor.view ()
  }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0 && ui.nout > 2100
  print "home_panel: long ASCII rows fit beside mixed-font history\n"
  editor.close ()
  assert (panel.textcost "😀😀😀😀😀😀😀😀😀" 245).nodes == 1
  push data.threads data.Thread { state = data.Open }
  assert data.post 1 data.Agent 0 "Agent" message[0..1900]
  assert data.post 1 data.Agent 0 "Agent" mixed
  assert data.post 1 data.Agent 0 "Agent" mixed[0..2000]
  home.current = 1
  ui.describe {
    assert panel.shownfrom 1 248 == 0
    panel.view 280
  }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0 && ui.nout > 2800
  print "home_panel: all three mixed-budget bubbles and the composer fit\n"
  push data.threads data.Thread { state = data.Open }
  var note = buffer byte
  for _ in 0..980 {
    push note 120
    push note 10
  }
  for _ in 0..4 { assert data.post 2 data.Note 0 "" note }
  home.current = 2
  var filled = buffer home.DRAFT byte
  for _ in 0..home.DRAFT { push filled 97 }
  assert ui.set (ref home.draft) home.drafttext filled
  ui.describe { panel.view 280 }
  ui.changes { _ _ _ _ => }
  let cost = panel.draftcost 224
  let rows = (cost.elements - 2) / 2
  assert rows > 1 && ui.nout > 3920 && ui.lost == 0 && ui.dropped == 0
  print "home_panel: four 980-line notes and the filled composer fit\n"
  for _ in 0..20 {
    push note 120
    push note 10
  }
  for m in data.messages.len - 4..data.messages.len { data.retext m note }
  data.entries[0] = data.Entry { parent = data.ROOT, kind = data.Program }
  data.add (ref data.entries[0].name) "app"
  data.add128 (ref data.runprogram) "app.main"
  for _ in 0..100 { for b in "error\n" { push data.runtext b } }
  ui.describe {
    ui.box { row = true, w = ui.FILL, h = ui.FILL } {
      ui.box { w = 319, h = ui.FILL, scroll = true } { source.running 0 }
      panel.view 280
    }
  }
  ui.changes { _ _ _ _ => }
  let a = u32 (text.shape "a" (latin.medium ())).glyphs[0].id
  var packets = 0
  var glyphs = 0
  for i in 0..ui.nout {
    let out = ref ui.outs[i]
    if out.n.kind != scene.GlyphRun then continue
    var draft = true
    let placed = (out.len - int out.n.saidsize) / scene.PLACEMENT
    for p in 0..placed {
      if load u32 latin.placements (out.off + p * scene.PLACEMENT) != a then draft = false
    }
    if draft then {
      packets = packets + 1
      glyphs = glyphs + placed
    }
  }
  print "home_panel: diagnostic frame used " ui.nout " nodes, dropped " ui.dropped " and emitted " packets " draft packets\n"
  assert ui.nout > 3100 && ui.lost == 0 && ui.dropped == 0 && packets == cost.nodes - rows && glyphs == home.DRAFT
  print "home_panel: 100 diagnostic lines, three 1000-line notes and all " packets " composer packets fit\n"
  trim note
  for _ in 0..890 {
    push note 120
    push note 10
  }
  for m in data.messages.len - 4..data.messages.len { data.retext m note }
  for i in 1..101 {
    data.entries[i] = data.Entry { parent = data.ROOT, kind = data.Function }
    data.add (ref data.entries[i].name) "fun"
    data.add (ref data.entries[i].sig) "int"
  }
  trim data.runtext
  for _ in 0..10 { for b in "diagnostic\n" { push data.runtext b } }
  ui.describe {
    ui.box { row = true, w = ui.FILL, h = ui.FILL } {
      ui.box { w = 319, h = ui.FILL, scroll = true } {
        for i in 1..101 { source.entryrow 0 i }
        source.running 0
      }
      panel.view 280
    }
  }
  ui.changes { _ _ _ _ => }
  let x = u32 (text.shape "x" (latin.medium ())).glyphs[0].id
  var lines = 0
  for i in 0..ui.nout {
    let out = ref ui.outs[i]
    if out.n.kind == scene.GlyphRun && out.len - int out.n.saidsize == scene.PLACEMENT && load u32 latin.placements out.off == x then lines = lines + 1
  }
  assert lines == 3560 && ui.dropped == 0 && ui.lost == 0
  print "home_panel: 100 fitting signatures and all four 890-line notes fit in " ui.nout " nodes\n"
  ui.describe { ui.shimmer { ui.text "waits 😀 here" 0x3C00000000000000 } }
  ui.changes { _ _ _ _ => }
  var waves = 0
  var faces = 0
  for i in 0..ui.nout {
    let n = ui.outs[i].n
    if n.kind != scene.GlyphRun then continue
    if n.weight == 0 then {
      assert n.paint == scene.ColorPaint && n.effect == 0 && n.seed == 0 && n.source[0] == 0
      faces = faces + 1
    } else {
      assert n.paint == scene.EffectPaint && n.effect == scene.EFFECT_SHIMMER
      waves = waves + 1
    }
  }
  assert faces == 1 && waves == 2
  print "home_panel: in a shimmer's block a text's runs of Inter shimmered and its run of the color font, which the scene takes no effect on, did not\n"
  var literal = buffer 16384 byte
  push literal 34
  for _ in 0..1000 { for c in "WWWWWWWWWWWWWW " { push literal c } }
  push literal 34
  ui.describe {
    source.code literal 268 "" 64
    assert ui.count >= 64 && ui.count <= 68
  }
  ui.changes { _ _ _ _ => }
  trim literal
  push literal 34
  for _ in 0..2300 { for c in "A😀" { push literal c } }
  push literal 34
  ui.describe { source.code literal 268 "" 512 }
  ui.changes { _ _ _ _ => }
  assert ui.nout > 100 && ui.nout <= 520 && ui.dropped == 0 && ui.lost == 0
  waits ()
  separators ()
  filenames "i⌚" 7 1600
  filenames "a" 248 3200
  filenames "i⌚" 2 3200
  filenames "i⌚" 2 1200
  settingsvisit ()
  pixels ()
  defaults ()
  nestedtrial ()
  keybeforepage ()
  fullstop ()
}

-- A trial's running revision can itself be customized. Even an
-- unchanged copy must compare against the other window, never itself.
fn nestedtrial = {
  use sys.home sys.home.launch std.ui
  ui.winw = 1280
  ui.winh = 800
  let long = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl"
  let a1 = launch.drafttitle long (sha256 "First") "Pier"
  let a2 = launch.drafttitle long (sha256 "Second") "Pier"
  assert !home.data.same a1[0..12] a2[0..12]
  let base = sha256 "South Pier"
  launch.windows[1].scene = 2
  launch.windows[1].hash = base
  launch.windows[1].branch = home.look.words "private-south"
  launch.windows[0].scene = 3
  launch.windows[0].branch = home.look.words "private-harbor"
  for i in 0..2 {
    use sys.home.frame sys.home.rail
    frame.count = 0
    frame.bring (frame.APP - 1)
    launch.windows[0].hash = if i == 0 then sha256 "Harbor" else base
    rail.after = launch.beside base 0 frame.NONE
    assert rail.after == frame.APP - 1
    frame.bring frame.APP
    assert frame.front () == frame.APP && frame.index frame.APP == 1
    assert rail.left 1 + rail.width 1 <= ui.winw
  }
  print "home_panel: a trial and its private base are both visible\n"
}

-- An upgrade can make the launcher and the pin identical while the
-- latest successful trial is a different, locally installed revision.
-- A browser owns its selection. A reordered listing cannot move the
-- checkmark to another file. A new save invalidates the checked row.
fn defaults = {
  use sys.home sys.home.files sys.home.programs sys.home.updates sys.home.trial std.ui
  trim files.rows
  files.source[0] = 1
  programs.preferred = programs.Version { files.source, home.look.words "private-wide" }
  trial.hash[0] = 2
  trial.branch = home.look.words "private-fine"
  programs.remember ()
  programs.listed = true
  push programs.installed trial.hash
  var pane = files.Browser { window = home.frame.FILES }
  ui.describe { programs.sketch (ref pane) }
  var revert = false
  var installed = 0
  var original = 0
  let hash = std.base58.encode files.source
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    let text = ui.latin.lines[e.off].run.source
    if said text "Revert Default..." then revert = true
    if said text "Installed" then installed = installed + 1
    if said text hash then original = original + 1
  }
  assert revert && installed == 1 && original == 1
  share (ref pane)
  push files.rows files.Entry { id = 9, program = files.source }
  push files.rows files.Entry { id = 10, program = files.source }
  push files.rows files.Entry { id = 11, desktop = true, target = 9 }
  let plan = updates.get (ref pane)
  plan.phase = updates.Reading
  plan.target = programs.tested
  updates.finished (ref pane) std.fs.Ok
  assert plan.items.len == 2
  plan.items[0].checked = true
  let other = updates.get (files.bywindow (home.frame.FILES - 1))
  assert updates.count other == 0
  files.rows[0].id = 10
  files.rows[1].id = 9
  assert (updates.reason plan (ref plan.items[0])).len == 0
  files.rows[1].revision.serial = 1
  assert (updates.reason plan (ref plan.items[0])).len > 0
  assert (updates.reason plan (ref plan.items[1])).len == 0
  home.pictures.pending = true
  ui.changed = false
  files.answer (Some files.Answer { thumbnails = true, loaded = false })
  assert !home.pictures.pending && !files.replaceimage && !ui.changed
  print "home_panel: drawing review tracks identities and skips aliases and changed saves\n"
  trial.hash = files.source
  programs.remember ()
  assert !programs.candidate () && programs.custom ()
  print "home_panel: a pin matching Original can be reverted and an installed trial stays marked\n"
}

-- At full height these names would take more than the entire scene
-- if each row used all its font changes or its complete source text.
fn filenames token str, repetitions int, height int = {
  use sys.home.files sys.home sys.home.frame std.ui
  trim files.catalog
  ui.winw = height * 8 / 5
  ui.winh = height
  for i in 0..files.LIMIT {
    var row = files.Entry { id = i + 1 }
    for _ in 0..repetitions { for b in token { push row.name b } }
    for b in home.look.num " " i { push row.name b }
    push files.catalog row
  }
  files.done (Some std.fs.Ok)
  frame.count = files.BROWSERS
  for i in 0..files.BROWSERS {
    let id = frame.FILES - i
    frame.stack[i] = frame.Window { id = id, width = 771 }
    files.reveal (files.bywindow id) files.DRAWINGS
  }
  let first = files.bywindow frame.FILES
  let second = files.bywindow (frame.FILES - 1)
  files.visit second files.DRAWINGS 2
  files.up second
  assert second.place.root == files.PERSONAL && second.place.id == 2
  files.travel second (-1)
  assert second.place.root == files.DRAWINGS && second.place.id == 2
  assert first.place.root == files.GARDEN && first.place.id == files.DRAWINGS && first.cursor == 1
  files.travel second (-1)
  home.rail.active = frame.FILES
  ui.describe { home.rail.desktop () }
  ui.changes { _ _ _ _ => }
  assert ui.lost == 0 && ui.dropped == 0 && ui.nout > 60
  assert !ui.latin.textcut && files.rows[0].name.len == token.len * repetitions + 2
  assert files.shorten[0] == (repetitions > 2)
  print "home_panel: independent browser histories and a full catalog fit in all three windows\n"
}

-- Which of a thread's lines shimmer (sys.home.panel, doing and
-- waiting), in a thread of its own after the others.
fn waits = {
  use sys.home.data
  let t = data.threads.len
  push data.threads data.Thread { state = data.Open }
  sys.home.current = t
  sys.home.sign_in.dialog = false
  assert data.post t data.Person 0 "Anne" "Why does it grow?"
  assert data.post t data.Note 0 "Home" "Started thread from main"
  data.agent = buffer 64 byte
  data.live = true
  assert shimmers () == 0 && notes == 1
  data.add (ref data.agent) "Claude"
  assert shimmers () == 1 && samestr waited "Waiting for agent..." && notes == 0
  data.live = false
  assert shimmers () == 0 && notes == 1
  data.live = true
  data.add128 (ref data.activity[t]) "reading files"
  assert shimmers () == 1 && samestr waited "Claude: reading files"
  data.agent = buffer 64 byte
  assert shimmers () == 1 && samestr waited "The agent: reading files"
  data.live = false
  assert shimmers () == 1
  data.live = true
  data.activity[t] = buffer 128 byte
  data.add (ref data.agent) "Claude"
  assert data.post t data.Agent 0 "Claude" "It keeps every stroke."
  assert shimmers () == 0
  assert data.post t data.Person 0 "Anne" "Fix it"
  assert shimmers () == 1 && samestr waited "Waiting for agent..."
  assert data.post t data.Note 0 "G model" "8096 tokens of G written"
  assert data.waiting t == 1
  let failure = "The G model did not answer: the conversation has more tokens than the context's 8192"
  assert data.post t data.Note 0 "Home" failure
  assert data.waiting t == 1
  assert data.post t data.Note 0 "G model" failure
  assert data.waiting t == 0 && shimmers () == 0
  assert data.post t data.Person 0 "Anne" "Try again"
  assert data.waiting t == 1 && shimmers () == 1
  data.agent = buffer 64 byte
  assert shimmers () == 0
  data.live = false
  print "home_panel: what an agent does shimmered, named or not, live or in the sample, and the note that a thread waits while an agent was named and Home was live: white, the notes' grey between bands; with no agent named or in the sample the note was still and the notes' grey, and once the agent answered nothing shimmered\n"
}

-- A store that takes no more messages still takes the person's Stop, once.
fn fullstop = {
  use sys.home.data
  let t = data.threads.len
  push data.threads data.Thread { state = data.Open }
  assert data.post t data.Person 0 "Anne" "Rewrite it"
  while data.messages.len < data.MESSAGES_MAX { assert data.post t data.Note 0 "Home" "." }
  data.add128 (ref data.activity[t]) "saving app.g"
  assert !data.post t data.Agent 0 "Claude" "Done" && data.waiting t == 1 && !data.stopped t
  data.stopagent t
  data.stopagent t
  assert data.stopped t && data.waiting t == 0 && data.activity[t].len == 0
  assert data.messages.len == data.MESSAGES_MAX + 1
  sys.home.current = t
  let _ = shimmers ()
  print "home_panel: a full store took one Stop\n"
}

-- The text of the one line that shimmered in the panel described last.
global waited buffer 512 byte = buffer 512 byte

-- How many texts of the panel described last say that the thread
-- waits, or that no agent is there, and do not shimmer: each is the
-- notes' grey.
global notes int = 0

-- The panel described: how many texts of it shimmer. Each of their runs
-- is the scene's shimmer of white and no other node is an effect's.
fn shimmers -> int = {
  use std.ui sys.home.look
  ui.describe { sys.home.panel.view 280 }
  ui.changes { _ _ _ _ => }
  var n = 0
  notes = 0
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    if !e.lit then {
      if said ui.latin.lines[e.off].run.source "Waiting for agent..." || said ui.latin.lines[e.off].run.source "No agent connected" then {
        assert e.color == look.colors.quiet
        notes = notes + 1
      }
      continue
    }
    n = n + 1
    waited = buffer 512 byte
    for c in ui.latin.lines[e.off].run.source { push waited c }
  }
  var runs = 0
  for i in 0..ui.nout {
    let o = ui.outs[i].n
    if o.paint != std.scene.EffectPaint then continue
    assert o.kind == std.scene.GlyphRun && o.effect == std.scene.EFFECT_SHIMMER && o.color == look.colors.text
    runs = runs + 1
  }
  assert runs == 0 == (n == 0)
  n
}

fn said a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..b.len { if a[i] != b[i] then return false }
  true
}

fn samestr a buffer 512 byte, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..b.len { if a[i] != b[i] then return false }
  true
}

-- The predictor and the actual text call count physical paragraphs
-- alike, including the empty one after a final separator. In the full
-- history, dropping an older message preserves room for the composer.
fn separators = {
  use sys.home sys.home.data std.ui sys.home.answers
  assert answers.oneline "日本語"
  assert !answers.oneline "ab"
  assert !answers.oneline "a b"
  assert !answers.oneline "a b"
  var note = buffer byte
  for _ in 0..1200 { for b in " " { push note b } }
  let predicted = home.panel.textcost note 240
  assert predicted.elements == 1201 && predicted.nodes == 0
  ui.describe {
    let start = ui.count
    ui.latin.paragraph note 0 240 (ui.latin.medium ())
    assert ui.count - start == predicted.elements
  }
  let thread = data.threads.len
  push data.threads data.Thread { state = data.Open }
  for _ in 0..4 { assert data.post thread data.Note 0 "" note }
  home.current = thread
  assert ui.set (ref home.draft) home.drafttext "A\nB\r\ńC ́Dcomposer"
  let cost = home.panel.draftcost 240
  assert cost.elements == 12
  ui.describe { home.panel.view 280 }
  var found = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind == ui.TextElement && ui.latin.identical ui.latin.lines[e.off].run.source "composer" then found = true
  }
  assert found && ui.lost == 0
}

-- Settings are ordinary browser visits. Pressing a child selects it
-- immediately and only in the browser that received the press.
fn settingsvisit = {
  use sys.home.files sys.home std.ui
  let pane = files.bywindow home.frame.FILES
  files.visit pane files.SETTINGS files.SETTINGS
  let _ = files.makeoutline pane
  assert files.outline.len == 6 && files.outline[1] == files.NETWORK && files.outline[5] == files.ACCOUNT
  ui.describe { files.browser pane 771 800 }
  var storage = u64 0
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind == ui.TextElement && said ui.latin.lines[e.off].run.source "Storage" && ui.els[e.parent].press then storage = ui.els[e.parent].key
  }
  assert storage != 0
  ui.enqueue { kind = ui.PressInput, owner = storage } 2
  ui.describe { files.browser pane 771 800 }
  var highlighted = false
  var details = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.key == storage then highlighted = e.b.color == home.look.colors.accent
    if e.kind == ui.TextElement && said ui.latin.lines[e.off].run.source "Volume" then details = true
  }
  assert highlighted && details
  assert pane.place.id == files.STORAGE && files.makeoutline pane == 2
  assert (files.bywindow (home.frame.FILES - 1)).place.id == files.DRAWINGS
  ui.enqueue { kind = ui.ReleaseInput, owner = storage } 1
  ui.describe { files.browser pane 771 800 }
  files.travel pane (-1)
  assert pane.place.id == files.SETTINGS
  files.travel pane 1
  assert pane.place.id == files.STORAGE
  files.disclose pane files.SETTINGS
  assert pane.place.id == files.SETTINGS && !files.expanded pane files.SETTINGS
}

-- The Mac's 0..32767 axes cover the surface, even when the Display is
-- smaller. Neighbouring pixels must remain distinct in both directions.
-- An ordinary client at cell zero cannot restore another client's space.
-- The same horizontal position targets a tile on a rail, or a
-- fullscreen insertion in the gap immediately above it.
-- Zoom the second tile, even when the first takes up most of the view.
fn pixels = {
  use sys.home.rail sys.home sys.home.frame std.ui sys.home.trial sys.desktop
  for pixel in 0..3072 {
    let axis = (pixel * 32767 + 1536) / 3072
    let pos = f32 (axis * 1280 * 65536 / 32767) / 65536
    assert desktop.coordinate pos 1.2 2 1280 == f32 pixel / 2
  }
  assert desktop.coordinate 1279.99998 1.2 2 1280 == 1535.5
  ui.winw = 1280
  ui.winh = 800
  frame.count = 2
  frame.stack[0] = frame.Window { id = frame.FILES, width = 650 }
  frame.stack[1] = frame.Window { id = frame.HOME, width = 470 }
  rail.active = frame.HOME
  rail.rails[0].last = rail.active
  rail.scroll = Some 120
  for step in 0..2 {
    ui.enqueue { kind = ui.PressInput, owner = 1, clicks = 2 } 2
    ui.describe { rail.drag 1 true }
    assert !rail.fullscreen && rail.nspaces == 0 && rail.width 0 == 650
    assert rail.fitting && rail.width 1 == (if step == 0 then 470 else 1216)
    let start = rail.fit.start
    rail.advancefit (start + 90ms)
    assert rail.fit.amount > 0.83 && rail.fit.amount < 0.84
    assert rail.width 1 == (if step == 0 then 1091 else 595)
    let target = if step == 0 then f32 682 else 288
    assert rail.viewport () == rail.fit.initial + (target - rail.fit.initial) * rail.fit.amount
    rail.advancefit (start + 180ms)
    if step == 0 then {
      assert rail.width 1 == 1216 && rail.viewport () == 682
      ui.winw = 1024
      assert rail.width 1 == 960
      ui.winw = 1280
    } else assert rail.width 1 == 470 && rail.viewport () == 288
    rail.advancefit (start + 180ms)
    assert !rail.fitting
    ui.enqueue { kind = ui.ReleaseInput, owner = 1 } 1
    ui.describe { rail.drag 1 true }
  }
  rail.scroll = None
  ui.enqueue { kind = ui.PressInput, owner = 1, clicks = 1 } 2
  ui.describe { rail.drag 1 true }
  ui.enqueue { kind = ui.MoveInput, owner = 1, x = 50 } 1
  ui.enqueue { kind = ui.ReleaseInput, owner = 1 } 1
  ui.describe {
    rail.sync ()
    rail.drag 1 true
  }
  assert rail.width 1 == 520
  frame.stack[0].zoomed = true
  rail.fitwindow 1
  ui.winw = 1600
  rail.advancefit (rail.fit.start + 180ms)
  assert rail.width 1 == 1536 && rail.viewport () == 1568
  rail.advancefit (rail.fit.start + 180ms)
  ui.winw = 1024
  rail.realign 1600 1568
  assert rail.width 1 == 960 && rail.viewport () == 992
  ui.winw = 1280
  rail.realign 1024 992
  assert rail.viewport () == 1248
  rail.scroll = None
  rail.realign 1024 900
  if let _ = rail.scroll then assert false
  frame.stack[0].zoomed = false
  frame.stack[1].zoomed = false
  frame.stack[1].width = 470
  rail.carried = frame.HOME
  rail.place { full = true, rank = 1 }
  assert rail.fullscreen && rail.spaceof frame.HOME == 1 && rail.rails[0].last == frame.FILES
  rail.carried = frame.FILES
  rail.place { full = true, rank = 2 }
  assert rail.nspaces == 2 && rail.rails[0].last == frame.NONE
  rail.carried = frame.FILES
  rail.place { full = true, rank = 1 }
  assert rail.spaceof frame.FILES == 1 && rail.spaceof frame.HOME == 2
  rail.carried = frame.HOME
  rail.place { }
  assert !rail.fullscreen && rail.rails[0].last == frame.HOME
  rail.carried = frame.FILES
  rail.place { rank = 1 }
  assert rail.nspaces == 0 && frame.stack[0].id == frame.HOME && rail.width 0 == 470
  rail.carried = frame.HOME
  rail.place { rank = 1 }
  assert frame.stack[1].id == frame.HOME && rail.width 1 == 470 && rail.active == frame.HOME
  frame.stack[0].id = 0
  rail.carried = 0
  rail.place { full = true, rank = 1 }
  rail.carried = frame.HOME
  rail.place { full = true, rank = 1 }
  frame.activate { scene = 0, kind = desktop.Restore }
  assert rail.fullscreen && rail.spaceof frame.HOME == 1 && rail.spaceof 0 == 0
  frame.activate { kind = desktop.RestoreActive }
  assert !rail.fullscreen && rail.nspaces == 0
  rail.advance (rail.expansion.start + 125ms)
  assert rail.phase > 0.16 && rail.phase < 0.17
  rail.advance (rail.expansion.start + 250ms)
  assert !rail.transition && rail.phase == 0
  rail.toggle ()
  rail.advance (rail.expansion.start + 125ms)
  let halfway = rail.phase
  assert halfway > 0.83 && halfway < 0.84
  rail.toggle ()
  rail.advance rail.expansion.start
  assert rail.phase == halfway
  rail.advance (rail.expansion.start + 250ms)
  assert !rail.transition && rail.phase == 0 && rail.nspaces == 0
  rail.carried = frame.HOME
  rail.place { create = true }
  let second = rail.desk
  assert second != 0 && rail.spaceof frame.HOME == 1 && !rail.fullscreen
  assert rail.rails[0].last == 0 && rail.rails[second].last == frame.HOME
  let chord = std.scene.MOD_ALT | std.scene.MOD_META
  assert rail.shortcut ui.KEY_UP chord == rail.ChangeSpace
  assert rail.shortcut ui.KEY_DOWN chord == rail.ChangeSpace
  assert said (home.settings.words 29966296 false) "Tue Dec 22, 22:16"
  assert said (home.settings.words 28486080 false) "Thu Feb 29, 00:00"
  assert said (home.settings.words (-1) false) "Wed Dec 31, 23:59"
  rail.climb ()
  assert rail.shortcut ui.KEY_UP chord == rail.Unbound
  assert rail.shortcut ui.KEY_DOWN chord == rail.Unbound
  assert rail.shortcut ui.KEY_DOWN 0 == rail.Browse
  rail.browse false (-1)
  assert rail.mapchoice == 0
  rail.browse true 1
  assert rail.mapchoice == 0
  let map = rail.Map { step = 864, button = 1800, gap = 32 }
  rail.dragx = 620
  rail.dragy = 832
  let between = rail.gap map
  assert between.full && between.rank == 1
  rail.dragy = 1000
  let target = rail.gap map
  assert !target.full && target.rail == second && target.rank == 1
  rail.carried = 0
  rail.place target
  assert rail.rails[0].last == frame.NONE && frame.stack[0].id == frame.HOME
  rail.browse true (-1)
  assert rail.mapchoice == frame.HOME
  rail.carried = frame.HOME
  rail.place { full = true, rank = 2 }
  assert rail.spaceof frame.HOME == 2 && rail.rails[second].last == 0
  rail.movingrow = 1
  rail.moveplace 0
  assert rail.spaceof 0 == 0 && rail.spaceof frame.HOME == 2
  rail.movingrow = 2
  rail.moveplace 0
  assert rail.expanded frame.HOME == 0 && rail.spaceof 0 == 1
  rail.restore frame.HOME
  rail.transition = false
  assert rail.spaceof frame.HOME == 0 && rail.width 0 == 470
  rail.carried = 0
  rail.place { }
  rail.carried = frame.HOME
  rail.place { rank = 1 }
  assert rail.desk == 0 && rail.rails[second].last == frame.NONE
  rail.discard second
  assert rail.nspaces == 0 && rail.active == frame.HOME
  rail.climb ()
  assert rail.mapping
  rail.advance (rail.flight.start + 90ms)
  assert rail.altitude == halfway
  rail.advance (rail.flight.start + 180ms)
  assert rail.altitude == 1 && !rail.flying ()
  rail.dive rail.active false
  rail.advance (rail.flight.start + 90ms)
  assert rail.altitude > 0.16 && rail.altitude < 0.17
  rail.advance (rail.flight.start + 180ms)
  assert !rail.overview ()
  rail.climb ()
  rail.advance (rail.flight.start + 180ms)
  trial.discard ()
  rail.navigation ()
  assert home.dialog () && !rail.overview ()
  trial.keep ()
  for _ in 0..2 {
    ui.describe {
      home.browser 437
      trial.dialog ()
    }
    assert ui.focus != 0 && !home.panelshown
  }
  trial.dismiss ()
  print "home_panel: 2x cursor, map order, multiple rails and fullscreen return slots\n"
}

-- The offer owns the selected version. A dismissed transfer cannot
-- prepare a drawing, even when the next request names the same hash.
-- A missing view during Keep as Copy is not an interrupted trial.
fn share pane ref sys.home.files.Browser = {
  use sys.home.sharing sys.home sys.home.files std.ui sys.home.programs sys.home.real sys.fs
  sharing.offer (programs.selected pane)
  pane.version = files.source
  assert sharing.phase == sharing.Confirm
  assert home.data.same sharing.root (fs.shared.hex programs.tested.hash)
  assert home.data.same sharing.name "Fine"
  assert std.ap.equal (programs.selected pane).hash files.source
  sharing.phase = sharing.Publishing
  sharing.answer { kind = real.AskShare, cell = sharing.generation, where = sharing.root } 0 "" ""
  assert home.clip.copyhash
  sharing.close ()
  assert !home.clip.copyhash
  sharing.enter sharing.Try
  sharing.root = fs.shared.hex programs.tested.hash
  sharing.phase = sharing.Building
  var entry = real.Ask { kind = real.AskEntry, cell = sharing.generation, where = sharing.root }
  assert sharing.receiving ()
  ui.describe { sharing.hashbuttons () }
  var cancel = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    let label = ui.latin.lines[e.off].run.source
    assert !said label "Run by hash..." && !said label "Add by hash..."
    if said label "Cancel" then cancel = true
  }
  assert cancel
  sharing.cancel ()
  sharing.enter sharing.Try
  sharing.root = entry.where
  sharing.phase = sharing.Building
  sharing.answer entry 0 "sketch.window.main\n" ""
  assert sharing.receiving () && !home.trial.preparing ()
  entry.cell = sharing.generation
  sharing.answer entry 0 "sketch.main\n" ""
  assert sharing.phase == sharing.Entry && sharing.wantkeys && !home.trial.preparing ()
  sharing.close ()
  for saving in 0..2 {
    files.busy = saving == 1
    ui.describe { home.trial.show () }
    var show = false
    for i in 0..ui.count {
      let e = ref ui.els[i]
      if e.kind == ui.TextElement && said ui.latin.lines[e.off].run.source "Show Trial" then show = true
    }
    assert show == !files.busy
  }
  files.busy = false
  print "home_panel: Share holds the selected hash and Try rejects stale or incompatible entries\n"
}

-- Two clicks queued before the next description. The character belongs
-- to the part that was showing when its key was tapped.
fn keybeforepage = {
  use sys.home.editor std.ui
  editor.viewing = false
  editor.keyboard = true
  editor.length = 2
  editor.document[0] = 97
  editor.document[1] = 98
  editor.pages = 2
  editor.offsets[1] = 1
  editor.offsets[2] = 2
  editor.show 0
  ui.describe { editor.edit () }
  for k in 0..2 {
    let label = if k == 0 then "z" else "Next"
    var owner = u64 0
    for i in 0..ui.count {
      let e = ref ui.els[i]
      if e.kind == ui.TextElement && said ui.latin.lines[e.off].run.source label && ui.els[e.parent].press then owner = ui.els[e.parent].key
    }
    assert owner != 0
    ui.enqueue { kind = ui.PressInput, owner = owner } 2
    ui.enqueue { kind = ui.ReleaseInput, owner = owner } 1
  }
  for _ in 0..3 { ui.describe { editor.edit () } }
  assert editor.page == 1 && editor.flush ()
  assert said editor.document[0..editor.length] "zab"
  editor.close ()
}
