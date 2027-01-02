-- A person changes a small program's font size with a control and in its
-- source, tries the exact draft, takes a fix from its original and
-- restores what it had. tests/source-controls.py boots this in Home's
-- place, with the gateway, Source and init that Garden ships.
type Job = enum Try | Update

const LIMIT int = 4096

global jobs opt wchan Job

-- The draft that the job is for. It stays while working.
global given buffer LIMIT byte

-- What Source needs besides the project's own files: the library
-- definitions that the program names.
global bindings buffer byte

global note buffer 512 byte

-- The draft that note is about. It says nothing of any other.
global about buffer LIMIT byte

global working bool

-- The program on screen, from a draft that Source checked.
type Running = rec cell u32, incarnation u64

global running Running
global tried buffer LIMIT byte

fn say text str, draft str = {
  trim note
  for b in text { if note.len < 512 && b != 10 then push note b }
  trim about
  for b in draft { push about b }
  std.ui.again ()
}

-- ---- The gateway ----

type Answer = rec status int, cell u32, incarnation u64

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
      a.status = -1000
      return a
    }
  }
  panic "the gateway closed"
}

-- Once one name is there the Mac has imported them all.
fn bind g ref std.gateway.Gateway, name str = {
  loop {
    assert std.gateway.source g std.gateway.SourceHash 0 "" "main" name "" ""
    if (answer g).status == 0 then break
    if bindings.len > 3 then {
      print "controls: no definition " name "\n"
      panic "bindings"
    }
    std.time.sleep 200000000
  }
  sys.review.put (ref bindings) name
  push bindings 32
  sys.review.put (ref bindings) sys.review.answer[0..64]
  push bindings 10
}

-- Bindings come before reader.g, as the paths of a set are in order.
fn project text str -> buffer byte = {
  var set = buffer byte
  sys.review.add (ref set) "bindings" bindings
  sys.review.add (ref set) "reader.g" text
  set
}

-- Source checks and builds exactly these bytes. The program that runs
-- now stays until the next one has started.
fn trial g ref std.gateway.Gateway, text str = {
  let set = project text
  let digest = sha256 set
  let begin = monotime ()
  var sent = 0
  loop {
    assert std.gateway.forward g (std.gateway.preview "reader.main" set digest sent false)
    let r = answer g
    sent = std.gateway.next sent set.len
    if r.status < 0 || sent == set.len && r.incarnation == 0 then {
      say (if sys.review.said.len == 0 then "The draft did not start." else sys.review.said) text
      print "controls: refused " sys.review.said "\n"
      return
    }
    if sent < set.len then continue
    let old = running
    running = Running { r.cell, r.incarnation }
    trim tried
    for b in text { push tried b }
    if old.incarnation != 0 then {
      assert std.gateway.stop g old.cell old.incarnation
      let _ = answer g
    }
    trim note
    print "controls: started a draft in " ((monotime () - begin) / 1us) " us\n"
    return
  }
}

-- ---- An update from the original ----

-- The project's own file, which a person did not write. It is read-only
-- here. The button that publishes the fix stands for its author.
global upstream buffer LIMIT byte

global arrived bool

type Mine = rec key arr 32 byte, chosen bool, mine bool

-- What a person chose about reviewed, the draft that Source was given.
-- Another draft has other questions.
global answers buffer 8 Mine

global reviewed buffer LIMIT byte

fn asking -> bool = answers.len > 0 && sys.text_editor.controls.same reviewed (sys.text_editor.controls.draft ())

-- A plan with nothing left to ask, until the window takes it.
type Plan = rec text buffer LIMIT byte, original sys.text_editor.controls.Checked

global plan opt Plan

fn planned -> bool = if let _ = plan then true else false

-- A plan that waits is of reviewed, so nothing else is reviewed then.
fn idle -> bool = !working && !planned ()

-- Compare the text this draft came from, the new original and the draft
-- by definition. A conflict waits for a person's choice.
fn update g ref std.gateway.Gateway, draft str = {
  use sys.review
  var picks = review.Picks { }
  for a in answers {
    if a.chosen && a.mine then {
      review.put (ref picks.keys) a.key
      picks.names = picks.names + 1
    }
  }
  review.reset ()
  review.give review.BASE (project (sys.text_editor.document.of (ref sys.text_editor.controls.original)))
  review.give review.TARGET (project upstream)
  review.give review.SOURCE (project draft)
  let text = review.request picks
  let digest = sha256 text
  var sent = 0
  loop {
    assert std.gateway.forward g (std.gateway.review text digest sent)
    let r = answer g
    sent = std.gateway.next sent text.len
    if sent < text.len then {
      assert r.status == std.gateway.SOURCE_CONTINUE
      continue
    }
    review.compared digest r.status
    break
  }
}

-- Source compares files whole when it cannot read one. Then there is no
-- choice by definition to offer, and a plan would take one side of it all.
fn settle g ref std.gateway.Gateway, draft str = {
  use sys.review sys.compiler.constants
  update g draft
  var read = review.outcome == review.Planned
  for item in review.items {
    if item.kind == review.Competing || item.kind == review.Rebound || item.kind == review.Whole || item.kind == review.Unread then read = false
  }
  if !read then {
    trim answers
    say "This draft and the update cannot be compared by definition. If the draft has an error, correct it and review the update again." draft
    return
  }
  for item in review.items {
    if item.kind != review.Conflict then continue
    var known = false
    for a in answers { if review.same a.key item.key then known = true }
    if known then continue
    if answers.len == 8 then {
      trim answers
      say "The update and this draft disagree in more places than this example can show." draft
      return
    }
    push answers Mine { key = item.key }
  }
  for a in answers { if !a.chosen then return }
  let f = try review.find review.planned "reader.g"
  if f.bytes.end - f.bytes.start > LIMIT then {
    trim answers
    say "The updated file is larger than this editor's limit." draft
    return
  }
  var text = buffer LIMIT byte
  for b in review.planned[f.bytes.start..f.bytes.end] { push text b }
  let out, answers = channel constants.Constant 4
  let child = spawn prog constants.main (try constants.request "reader.g" upstream out)
  plan = Some Plan { text, sys.text_editor.controls.collect child answers }
}

-- The planned text is a draft like any other until it is saved. A person
-- can type while Source answers, and the plan is not of that draft.
fn land = {
  use sys.text_editor.controls
  let p = try plan
  plan = None
  trim answers
  if !controls.same reviewed (controls.draft ()) || !controls.rebase p.text upstream p.original then {
    say "Your draft changed meanwhile. Review the update again." (controls.draft ())
    return
  }
  arrived = false
  say "Took the update. Try it, then save." (controls.draft ())
  print "controls: took the update\n"
}

-- Done is false for a job here and true for a check (controls.checker).
fn runner connected std.gateway.Gateway, work rchan Job, done wchan bool = {
  var g = connected
  for job in work {
    match job {
      Try => trial (ref g) given
      Update => settle (ref g) given
    }
    working = false
    if !send done false then return
  }
}

fn ask job Job, draft str = {
  if working then return
  working = true
  trim given
  for b in draft { push given b }
  select { send jobs job sent => assert sent }
}

fn compare = {
  trim reviewed
  for b in sys.text_editor.controls.draft () { push reviewed b }
  ask Update reviewed
}

-- ---- The window ----

global save bool
global publish bool

-- Another program saves its own change to the same file.
global elsewhere bool

const FOG u64 = 0x3C003B1A3B1A3B1A

fn shown s sys.review.Span -> str = if s.present then sys.review.texts[s.start..s.end] else "(removed)"

fn choices = {
  if !idle () || !asking () then return
  for i in 0..answers.len {
    use sys.review
    if answers[i].chosen then continue
    for item in review.items {
      use std.ui
      if item.kind != review.Conflict || !review.same item.key answers[i].key then continue
      ui.key (2000 + i)
      ui.box { w = ui.FILL, gap = 6 } {
        ui.text "Both you and the original changed this." sys.text_editor.INK
        ui.text "Mine" sys.text_editor.DIM
        ui.para (shown item.pieces[review.SOURCE]) sys.text_editor.INK
        ui.text "The original's" sys.text_editor.DIM
        ui.para (shown item.pieces[review.TARGET]) sys.text_editor.INK
        ui.box { row = true, gap = 8 } {
          if sys.text_editor.button 1 "Keep Mine" false then choose i true
          if sys.text_editor.button 2 "Use the Original's" false then choose i false
        }
      }
    }
  }
}

fn choose i int, mine bool = {
  answers[i].chosen = true
  answers[i].mine = mine
  for a in answers { if !a.chosen then return }
  compare ()
}

fn left = {
  use sys.text_editor.controls sys.text_editor sys.text_editor.document std.ui
  ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    ui.box { w = ui.FILL } { ui.title "Reader" text_editor.INK }
    if text_editor.button 1 (if controls.source then "Hide Source" else "Source") false then {
      controls.source = !controls.source
      ui.again ()
    }
    if document.dirty () && !document.changed && text_editor.button 2 "Save" false then save = true
    if text_editor.button 3 "Try" true && !working then {
      var text = buffer LIMIT byte
      for b in controls.draft () { push text b }
      say "Building..." text
      ask Try text
    }
  }
  controls.controls ()
  if arrived then ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    ui.box { w = ui.FILL } { ui.text "The original has an update." text_editor.INK }
    if controls.any && idle () && !asking () && text_editor.button 4 "Review Update" false then {
      trim answers
      compare ()
    }
  }
  choices ()
  controls.code ()
  if document.changed then text_editor.compare ()
  if note.len > 0 && controls.same about (controls.draft ()) && !controls.same note controls.now.fault then ui.para note text_editor.INK
  ui.text (if document.dirty () then "Unsaved changes" else "Saved") text_editor.DIM
}

fn right = {
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, gap = 8 } {
    ui.box { row = true, w = ui.FILL, gap = 8, h = 28, across = ui.Center } {
      ui.box { w = ui.FILL } {
        ui.text (if running.incarnation == 0 then "Not running" else if sys.text_editor.controls.same tried (sys.text_editor.controls.draft ()) then "Running this draft" else "Running an earlier draft") sys.text_editor.INK
      }
      if !publish && sys.text_editor.button 9 "Publish a Fix" false then publish = true
      if !elsewhere && sys.text_editor.button 10 "Edit Elsewhere" false then elsewhere = true
    }
    if running.incarnation != 0 then ui.show running.cell false { w = ui.FILL, h = ui.FILL }
  }
}

fn screen = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = ui.FILL, pad = 16, gap = 16, color = FOG } {
    ui.box { w = 560, h = ui.FILL, gap = 10 } { left () }
    right ()
  }
}

-- ---- Its files ----

fn mounted -> std.fs.Root = {
  use sys.home.drawings.volume std.fs
  var id = arr 16 byte
  var epoch = arr 16 byte
  assert randombytes id && randombytes epoch
  let tx, rx = channel fs.Attach 1
  let _, requests = channel volume.Request 1
  let _, links = channel sys.fs.peer.Ends 1
  service = spawn prog volume.main "files" volume.Start { rx, id, 2, try decode fs.Epoch epoch, false, requests, links }
  fs.Root { tx }
}

global service opt cell

fn write s ref std.fs.Session, path str, text str -> std.fs.FileInfo = {
  use std.fs
  let f = fs.open s path fs.WRITE (fs.any ())
  assert f.status == fs.Ok
  var offset = 0
  while offset < text.len {
    let status, n = fs.write s f.file offset text[offset..text.len]
    assert status == fs.Ok && n > 0
    offset = offset + n
  }
  let closed = fs.close s f.file fs.SYNC (std.session.request ())
  assert closed.status == fs.Ok
  closed.info
}

-- An ordinary program. Its size is a number and its line height follows.
const PROGRAM str = "-- A page to read. Its look is these constants and nothing else.\n\n-- The text's size, in points.\nconst FONT_SIZE int = 14 -- try 20\n\nconst LINE_HEIGHT int = FONT_SIZE * 3 / 2\n\nconst MARGIN int = 32\n\nconst INK u64 = 0x3C00000000000000\nconst PAPER u64 = 0x3C003C003C003C00\n\nfn line text str = {\n  use std.ui\n  ui.box { w = ui.FILL, h = LINE_HEIGHT, along = ui.Center } { ui.label text INK FONT_SIZE false }\n}\n\nfn page = {\n  use std.ui\n  ui.box { w = ui.FILL, h = ui.FILL, pad = MARGIN, color = PAPER } {\n    line \"In the gardn\"\n    line \"\"\n    line \"The rain had stopped before dawn.\"\n    line \"Water still ran along the stones.\"\n    line \"She set the kettle down and went\"\n    line \"out to see what had come up.\"\n  }\n}\n\nfn main startup std.start.Grants = {\n  use std.ui\n  var grants = startup\n  var w = ui.window (ref grants)\n  loop {\n    if ui.due () then ui.frame (ref w) { page () } else ui.handle (try recv w.inbox)\n  }\n}\n"

fn swapped text str, old str, new str -> buffer LIMIT byte = {
  var out = buffer LIMIT byte
  var i = 0
  while i < text.len {
    if text.len - i >= old.len && std.ap.equal text[i..i + old.len] old then {
      for b in new { push out b }
      i = i + old.len
    } else {
      push out text[i]
      i = i + 1
    }
  }
  out
}

-- The author's next version corrects a word and draws larger text.
fn fixed -> buffer LIMIT byte = swapped (swapped PROGRAM "gardn" "garden") "= 14 " "= 16 "

fn main startup rchan std.gateway.Boot = {
  use sys.text_editor.document sys.text_editor.controls std.ui std.fs
  let opened = std.gateway.open startup
  var home = try opened
  let link = home.gateway
  var g = try link
  sys.review.put (ref bindings) "G1\n"
  for i in 0..10 { bind (ref g) (needs i) }
  var root = mounted ()
  let _, all = fs.session (ref root)
  var owner = try all
  let file = write (ref owner) "Reader/reader.g" PROGRAM
  let status, grant = fs.subtree (ref root) file.file
  assert status == fs.Ok
  var s = try grant
  document.target = fs.FileRef { file.filesystem, file.file }
  sys.text_editor.status = document.refresh (ref s)
  assert sys.text_editor.status == fs.Ok
  controls.reopen ()
  let tx, work = channel Job 1
  let done, finished = channel bool 2
  let asks, checks = channel bool 1
  jobs = Some tx
  var path = buffer 255 byte
  for b in "reader.g" { push path b }
  let _ = spawn coro runner g work (clone done)
  let _ = spawn coro controls.checker (prog sys.compiler.constants.main) path checks done
  var w = ui.windowon (clone home.out) (clone home.inbox)
  var other = false
  var asked = monotime ()
  loop {
    if controls.ask () then {
      asked = monotime ()
      try send asks true
    }
    if save && !ui.inflight then {
      save = false
      let wrote = document.save (ref s)
      sys.text_editor.status = if wrote == fs.Ok || wrote == fs.Conflict then document.refresh (ref s) else wrote
      if wrote == fs.Ok && sys.text_editor.status == fs.Ok && !document.changed then assert controls.same (document.of (ref document.incoming)) (controls.draft ())
      print "controls: saved " (u32 wrote) "\n"
      ui.again ()
    }
    if publish && !arrived && upstream.len == 0 then {
      upstream = fixed ()
      arrived = true
      ui.again ()
    }
    if elsewhere && !other then {
      other = true
      write (ref owner) "Reader/reader.g" (swapped PROGRAM "= 32" "= 48")
      print "controls: edited elsewhere\n"
      ui.again ()
    }
    if ui.due () then ui.frame (ref w) {
      screen ()
    } else if !ui.inflight && !controls.busy && planned () then select {
      recv w.inbox m => ui.handle (try m)
      default => land ()
    } else select {
      recv w.inbox m => ui.handle (try m)
      recv finished more => {
        if try more then {
          controls.take ()
          print "controls: checked in " ((monotime () - asked) / 1us) " us\n"
        }
        ui.again ()
      }
    }
  }
}

fn needs i int -> str = match i {
  0 => "std.start.Grants"
  1 => "std.ui.Alignment"
  2 => "std.ui.Box"
  3 => "std.ui.FILL"
  4 => "std.ui.box"
  5 => "std.ui.due"
  6 => "std.ui.frame"
  7 => "std.ui.handle"
  8 => "std.ui.label"
  _ => "std.ui.window"
}
