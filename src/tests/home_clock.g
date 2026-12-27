-- Two desktops and another editor share one real filesystem service.
-- Each desktop is a named cell with its own choice of Clock document.
-- The second must neither see nor take the first one's file.
type Step = rec what Kind, value int, reply wchan Shown

type Desk = rec steps wchan Step
type Kind = enum#u32 Look#0 | Change#1 | Save#2 | Replace#3 | Discard#4 | Recreate#5 | Twice#6 | Hears#7 | Breaks#8 | Vanishes#9 | Rests#10 | Beside#11

type Shown = rec
  offset int,
  file int,
  draft bool,
  failure std.fs.Status,
  status std.fs.Status,
  problem sys.home.clock.Problem

fn hear = select {
  recv sys.home.document.volume.answers answer => sys.home.clock.answered (try answer)
}

-- Longer than a document rests before it is looked at again.
fn nap woke wchan bool = {
  std.time.sleep 3sec
  let _ = send woke true
}

-- This test has no source to build the program that reads an earlier
-- store. Every desktop here starts without one.
fn fresh = {
  for which in 0..sys.home.document.COUNT { sys.home.document.choices[which].read = true }
}

-- Run the page's state and the production document, without a window. An
-- early press comes before the first read has answered. It hears of other
-- editors only where a step waits for that, so every other press is made
-- from the text it last showed.
fn desktop root wchan std.fs.Attach, steps rchan Step, early int = {
  use sys.home.clock sys.home sys.home.document std.fs
  fresh ()
  document.start fs.Root { root }
  document.begin (ref clock.link) document.CLOCK
  if early != 0 then clock.change early
  while clock.link.busy { hear () }
  for step in steps {
    match step.what {
      Look => document.reread (ref clock.link)
      Hears => while clock.offset != step.value || clock.problem != clock.Fine { hear () }
      Beside => while clock.offset != step.value {
        select {
          recv document.volume.answers answer => clock.answered (try answer)
          until (monotime () + 100ms) => document.wake ()
        }
      }
      Breaks => while clock.problem == clock.Fine { hear () }
      Vanishes => while clock.link.now.status != fs.Missing { hear () }
      Rests => {
        let woke, wakes = channel bool 1
        let napping = spawn coro nap woke
        loop {
          select {
            recv document.volume.answers answer => clock.answered (try answer)
            recv wakes _ => break
          }
        }
        drop napping
      }
      Change => clock.change step.value
      Save => clock.save ()
      Replace => clock.replace ()
      Discard => clock.discard ()
      Recreate => clock.recreate ()
      Twice => {
        clock.change step.value
        clock.change step.value
      }
    }
    while clock.link.busy { hear () }
    try send step.reply Shown { clock.offset, clock.link.now.file.file, (if clock.draft then true else false), clock.link.failure, clock.link.now.status, clock.problem }
  }
}

-- A desktop that stopped after it asked for a new file and before it
-- heard back. All that is left is the request.
fn stopped root wchan std.fs.Attach, client int, number int, out wchan sys.home.document.State = {
  use sys.home.document sys.home std.fs
  document.choices[document.CLOCK] = document.Kept { true, document.Choice { request = fs.RequestId { u64 client, u64 number } } }
  fresh ()
  document.start fs.Root { root }
  document.begin (ref home.clock.link) document.CLOCK
  while home.clock.link.busy { hear () }
  try send out home.clock.link.now
}

-- A desktop whose earlier choice cannot be read uses no document, rather
-- than taking it that there was none and making a second.
fn unread root wchan std.fs.Attach, out wchan bool = {
  use sys.home.document sys.home
  document.start std.fs.Root { root }
  document.begin (ref home.clock.link) document.CLOCK
  while home.clock.link.busy { hear () }
  try send out (home.clock.link.lost && !document.choices[document.CLOCK].read)
}

fn tell desk ref Desk, what Kind, value int -> Shown = {
  let reply, shown = channel Shown 1
  assert send desk.steps Step { what, value, reply }
  try recv shown
}

fn refuses text str, problem sys.home.clock.Problem = {
  assert (sys.home.clock.parse text).problem == problem
}

fn formats = {
  use sys.home.clock sys.home std.ap
  assert (clock.parse "offset_minutes = 60\n").offset == 60
  let p = clock.parse "# Kiritimati\n\n\toffset_minutes=+840 "
  assert p.problem == clock.Fine && p.line == 3 && p.offset == 840
  assert (clock.parse "offset_minutes = -720").offset == -720
  assert (clock.parse "").problem == clock.Absent
  assert (clock.parse "# only a note\n").problem == clock.Absent
  assert (clock.parse "offset_minutes = 841\n").problem == clock.Range
  assert (clock.parse "offset_minutes = -721\n").problem == clock.Range
  assert (clock.parse "offset_minutes = 99999999999999999999\n").problem == clock.Range
  assert (clock.parse "offset_minutes = 00060\n").offset == 60
  refuses "offset_minutes =\n" clock.Number
  refuses "offset_minutes = -\n" clock.Number
  refuses "offset_minutes = 6x\n" clock.Number
  refuses "offset_minutes = 60 # late\n" clock.Number
  refuses "offset_minutes\n" clock.Unknown
  refuses "offset_minutes 60\n" clock.Unknown
  refuses "offset_minutess = 60\n" clock.Unknown
  refuses "{\"offset\": 60}\n" clock.Unknown
  let twice = clock.parse "offset_minutes = 0\noffset_minutes = 0\n"
  assert twice.problem == clock.Repeated && twice.line == 2
  assert ap.equal (clock.compose "" (-480)) "offset_minutes = -480\n"
  assert ap.equal (clock.compose "# home\n offset_minutes = 5 \n# end" (-480)) "# home\n offset_minutes = -480 \n# end"
  var full = buffer home.document.LIMIT byte
  for c in "offset_minutes = 5\n#" { push full c }
  while full.len < home.document.LIMIT { push full 45 }
  assert (clock.compose full 7).len == home.document.LIMIT && (clock.compose full 60).len == 0
}

fn put s ref std.fs.Session, id int, text str = {
  use std.fs
  let old = fs.lookup s id
  assert old.status == fs.Ok
  let w = fs.replace s fs.FileRef { old.info.filesystem, id } old.info.revision
  assert w.status == fs.Ok
  let _ = fs.close s old.file 0 { }
  fs_client.put s w.file 0 text
  assert (fs.close s w.file fs.SYNC (std.session.request ())).status == fs.Ok
}

fn holds s ref std.fs.Session, id int, text str = {
  let file = std.fs.lookup s id
  assert file.status == std.fs.Ok
  fs_client.reads s file.file text
  fs_namespace.release s file.file
}

fn rename s ref std.fs.Session, id int, name str = {
  use std.fs
  let source = fs.lookup s id
  let folder = fs_moves.reader s "Settings"
  assert (fs.move s source folder name fs.EXCLUSIVE (std.session.request ())).status == fs.Ok
  fs_namespace.release s source.file
  fs_namespace.release s folder.file
}

-- Beside the test's own session and a waiting one for each desktop, take
-- all the rest. A save has only the session its wait gives back.
-- When that one is taken too, the file is followed once it is free.
const LEFT int = sys.fs.SESSIONS - 2

-- The short sleep lets the document find no session to wait with, which it
-- does after it has answered.
fn crowded root ref std.fs.Root, s ref std.fs.Session, desk ref Desk = {
  use std.fs
  var held = buffer LEFT fs.Session
  for _ in 1..LEFT {
    let status, session = fs.session root
    assert status == fs.Ok
    push held (try session)
  }
  for i in 0..100 {
    let step = tell desk Change (if i % 2 == 0 then 15 else -15)
    assert step.failure == fs.Ok && step.status == fs.Ok && !step.draft
  }
  print "home_clock: 100 saves beside a desktop's worth of open drawings\n"
  let got, took = channel fs.Session 1
  let grab = spawn coro take fs.Root { clone root.tx } got
  for i in 0..1000 {
    if held.len == LEFT then break
    let _ = tell desk Change (if i % 2 == 0 then 15 else -15)
    let _ = tell desk Discard 0
    select {
      recv took session => push held (try session)
      default => { }
    }
  }
  drop grab
  assert held.len == LEFT
  let kept = tell desk Rests 0
  assert kept.status == fs.Ok && kept.problem == sys.home.clock.Fine
  let pressed = tell desk Change 15
  assert pressed.failure == fs.Full && pressed.status == fs.Ok && pressed.draft
  print "home_clock: the last reading stood while every session was taken\n"
  std.time.sleep 500ms
  put s kept.file "offset_minutes = 90\n"
  trim held
  assert (tell desk Beside 90).draft
  print "home_clock: a busy desktop looked again on time\n"
  let late = tell desk Save 0
  assert late.failure == fs.Conflict && late.draft && late.offset == 90
  holds s kept.file "offset_minutes = 90\n"
  let _ = tell desk Discard 0
  print "home_clock: a save that failed did not go over a later one\n"
  assert (tell desk Change 255).offset == 345
  print "home_clock: the file was followed again once a session was free\n"
}

fn take given std.fs.Root, got wchan std.fs.Session = {
  var root = given
  loop {
    let status, session = std.fs.session (ref root)
    if status == std.fs.Ok then {
      try send got (try session)
      return
    }
    yield ()
  }
}

fn main tx wchan std.fs.Attach = {
  use std.fs sys.home.clock
  formats ()
  print "home_clock: format accepts notes, refuses the rest, keeps other bytes\n"
  var root = fs.Root { tx = clone tx }
  var s = fs_client.connected (ref root)
  let first, a = channel Step
  let second, b = channel Step
  let desk1 = try spawn cell desktop "first" (clone tx) a 0
  let _ = try spawn cell desktop "second" (clone tx) b 0
  var one = Desk { first }
  var two = Desk { second }
  let fresh = tell (ref one) Look 0
  if fresh.file == 0 then {
    assert fresh.offset == 0 && fresh.status == fs.Ok
    let made = tell (ref one) Change (-480)
    assert made.offset == -480 && made.file > 0 && !made.draft && made.failure == fs.Ok
    holds (ref s) made.file "offset_minutes = -480\n"
    assert (tell (ref two) Look 0).offset == 0
    let other = tell (ref two) Change 60
    assert other.offset == 60 && other.file != made.file
    assert (tell (ref one) Look 0).offset == -480
    print "home_clock: two desktops keep separate documents\n"
    put (ref s) made.file "# mine\noffset_minutes = 45\n"
    assert (tell (ref one) Hears 45).status == fs.Ok
    print "home_clock: another editor's save showed without being asked for\n"
    put (ref s) made.file "# mine\noffset_minutes = 120\n"
    let stale = tell (ref one) Change 15
    assert stale.failure == fs.Conflict && stale.draft && stale.offset == 120
    assert (tell (ref one) Save 0).offset == 60
    put (ref s) made.file "# mine\noffset_minutes = 90\n"
    let twice = tell (ref one) Twice (-60)
    assert twice.failure == fs.Conflict && twice.draft && twice.offset == 90
    holds (ref s) made.file "# mine\noffset_minutes = 90\n"
    let _ = tell (ref one) Discard 0
    assert (tell (ref one) Change (-555)).offset == -465
    holds (ref s) made.file "# mine\noffset_minutes = -465\n"
    rename (ref s) made.file "Los Angeles"
    let moved = tell (ref one) Change 15
    assert moved.offset == -450 && !moved.draft && moved.file == made.file
    assert (tell (ref one) Change (-15)).offset == -465
    print "home_clock: stale save refused, kept as a draft, rename followed\n"
    put (ref s) made.file "offset_minutes = noon\n"
    let bad = tell (ref one) Breaks 0
    assert bad.problem == clock.Number && bad.offset == -465 && bad.status == fs.Ok
    holds (ref s) made.file "offset_minutes = noon\n"
    put (ref s) made.file "offset_minutes = 330\n"
    let repaired = tell (ref one) Hears 330
    assert repaired.problem == clock.Fine && repaired.offset == 330
    put (ref s) made.file "?"
    assert (tell (ref one) Breaks 0).problem == clock.Unknown
    assert (tell (ref one) Replace 0).problem == clock.Fine
    holds (ref s) made.file "offset_minutes = 330\n"
    let kept = "# mine\noffset_minutes = noon\n"
    put (ref s) made.file kept
    let lost = tell (ref one) Change 15
    assert lost.failure == fs.Conflict && lost.draft && lost.problem == clock.Number
    assert (tell (ref one) Save 0).failure == fs.Conflict
    holds (ref s) made.file kept
    let _ = tell (ref one) Discard 0
    assert (tell (ref one) Replace 0).offset == 330
    print "home_clock: malformed text kept the last offset until repaired or replaced\n"
    let shared = fs_client.save (ref s) "Settings/Shared" "offset_minutes = 30\n" 900
    fs_aliases.metadata (ref s) "Settings/Los Angeles" fs.EDIT_INFO (fs_aliases.target shared) 902
    let away = tell (ref one) Change 15
    assert away.status == fs.CrossFilesystem && away.offset == 330
    let _ = tell (ref one) Discard 0
    fs_aliases.metadata (ref s) "Settings/Los Angeles" fs.EDIT_INFO fs.Alias { None } 903
    put (ref s) made.file "offset_minutes = 315\n"
    assert (tell (ref one) Hears 315).status == fs.Ok
    put (ref s) made.file "offset_minutes = 330\n"
    assert (tell (ref one) Hears 330).status == fs.Ok
    print "home_clock: a document that could not be read was followed again once it could\n"
    fs_aliases.metadata (ref s) "Settings/Los Angeles" fs.EDIT_INFO (fs_aliases.target shared) 901
    let aliased = tell (ref one) Change 15
    assert aliased.status == fs.CrossFilesystem && aliased.failure == aliased.status && aliased.draft && aliased.offset == 330
    let _ = tell (ref one) Discard 0
    let instead = tell (ref one) Recreate 0
    assert instead.status == fs.Ok && instead.offset == 330 && instead.file != made.file && instead.file != shared.file
    print "home_clock: a document out of reach was left alone and another created\n"
    let file = fs.lookup (ref s) instead.file
    assert (fs.delete (ref s) file.file (std.session.request ())).status == fs.Ok
    fs_namespace.release (ref s) file.file
    assert (tell (ref one) Vanishes 0).offset == 330
    let gone = tell (ref one) Change 15
    assert gone.status == fs.Missing && gone.failure == fs.Missing && gone.offset == 330
    let _ = tell (ref one) Discard 0
    let again = tell (ref one) Recreate 0
    assert again.status == fs.Ok && again.offset == 330 && again.file != instead.file
    let latest = tell (ref one) Change 15
    assert latest.offset == 345
    print "home_clock: a removed document kept its offset and was created again\n"
    crowded (ref root) (ref s) (ref one)
  }
  drop one
  assert try await desk1 == 0
  let retry, c = channel Step
  let _ = try spawn cell desktop "first" (clone tx) c 60
  var three = Desk { retry }
  let early = tell (ref three) Look 0
  assert early.draft && early.failure == fs.Conflict
  let restarted = tell (ref three) Discard 0
  assert restarted.offset == 345 && restarted.file > 0 && restarted.problem == clock.Fine
  assert (tell (ref two) Look 0).offset == 60
  let any = std.session.request ()
  let lost = fs.RequestId { any.client >> 1 | 1, any.number >> 1 | 1 }
  let w = fs.open (ref s) "Settings/Lost" fs.WRITE (fs.any ())
  fs_client.put (ref s) w.file 0 "offset_minutes = 45\n"
  let made = fs.close (ref s) w.file fs.SYNC lost
  let found, settled = channel sys.home.document.State 1
  let _ = try spawn cell stopped "third" (clone tx) (int lost.client) (int lost.number) found
  let whole = try recv settled
  assert whole.file.file == made.info.file && std.ap.equal whole.text "offset_minutes = 45\n"
  let none, unmade = channel sys.home.document.State 1
  let _ = try spawn cell stopped "fourth" (clone tx) 1 1 none
  let empty = try recv unmade
  assert empty.file.file == 0 && empty.request.client == 0 && empty.text.len == 0 && empty.status == fs.Ok
  print "home_clock: a creation without its reply was found by receipt\n"
  let missing, unknown = channel bool 1
  let _ = try spawn cell unread "fifth" tx missing
  assert try recv unknown
  print "home_clock: an earlier choice that could not be read was not replaced\n"
  print "home_clock: both desktops reopened their own documents\n"
  print "home_clock: ok\n"
}
