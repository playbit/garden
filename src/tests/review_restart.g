-- Anna and Ben's Weather on two computers that exchange their records, over
-- three starts of one disk. The first prepares a candidate and loses power.
-- The other computer reopens the review, settles it and publishes. The
-- first then runs the reviewed program by its hash.
const ICON str = "<svg/>\n"

-- Longer than one read or write of the filesystem.
const EDITED str = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><path d=\"M3 12a9 9 0 1 0 18 0 9 9 0 1 0-18 0M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6l1.4 1.4M17 17l1.4 1.4M5.6 18.4l1.4-1.4M17 7l1.4-1.4\"/><circle cx=\"12\" cy=\"12\" r=\"4\"/><circle cx=\"12\" cy=\"12\" r=\"2\"/><circle cx=\"12\" cy=\"12\" r=\"1\"/></svg>\n"

fn save s ref std.fs.Session, path str, bytes str = {
  use std.fs
  let old = fs.open s path fs.READ (fs.any ())
  let expected = if old.status == fs.Ok then old.info.revision else fs.any ()
  if old.status == fs.Ok then fs_namespace.release s old.file
  assert (sys.review.project.saved s path expected bytes).status == fs.Ok
}

fn base -> buffer byte = source_review.text "fn read -> int = 10\n\n" "const SCALE int = 1\n\nconst POLL int = 60\n\n" "fn display  -> int = read () * SCALE -- shown\n"

fn anna scale str -> buffer byte = {
  var line = buffer byte
  for b in "const SCALE int = " { push line b }
  for b in scale { push line b }
  for b in "\n\nconst POLL int = 60\n\n" { push line b }
  source_review.text line source_review.SHOWN "\nfn trend -> int = 1\n"
}

-- Exits with what the reviewed files hold. Nobody changes this one.
const APP str = "const ICON str = blob \"./weather/icon.svg\"\n\nfn main = exit (weather.display () + ICON.len)\n"

fn ben -> buffer byte = source_review.text "const SCALE int = 3\n\nconst POLL int = 30\n\n" source_review.SHOWN ""
fn settled -> buffer byte = source_review.text "const SCALE int = 4\n\nconst POLL int = 30\n\n" source_review.SHOWN "\nfn trend -> int = 1\n"
fn who i int -> str = if i == 0 then "Main" else if i == 1 then "Anna" else if i == 2 then "Ben" else "Dana"
fn path i int -> str = if i == 0 then "weather.g" else if i == 1 then "weather/icon.svg" else if i == 2 then "notes.txt" else if i == 3 then "bindings" else if i == 4 then "app.g" else "weather/sensor.g"

-- What one person saves on their branch, or nothing.
fn work person int, i int -> buffer byte = {
  var out = buffer byte
  if i == 0 then return if person == 0 then base () else if person == 1 then anna "2" else if person == 2 then ben () else out
  if i == 1 then return text (if person == 0 then ICON else if person == 2 then EDITED else "")
  if i == 2 then return text (if person == 0 then "old\n" else if person == 1 then "Anna\n" else if person == 2 then "Ben\n" else "Dana\n")
  if i == 5 then return text (if person == 1 || person == 2 then source_review.SENSOR else "")
  text (if person > 0 then "" else if i == 3 then "G1\n" else APP)
}

fn text s str -> buffer byte = {
  var out = buffer byte
  sys.review.put (ref out) s
  out
}

fn entry c ref std.fs.Session, name str -> std.fs.FileRef = {
  use std.fs
  let f = fs.open c name fs.READ (fs.any ())
  assert f.status == fs.Ok && (fs.close c f.file 0 { }).status == fs.Ok
  fs.FileRef { f.info.filesystem, f.info.file }
}

-- One script per start. G copies a function that waits into each place
-- that calls it, so each has one place here.
-- Install the reviewed files' program. Its hash is all a launch needs.
fn derive state ref sys.gateway.State, set str -> arr 32 byte = {
  var q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = std.gateway.SourceDerive, text = u32 set.len, base = sha256 set }
  assert std.gateway.address (ref q) "" "" "app.main" ""
  var payload = buffer byte
  sys.review.put (ref payload) (encode q)[8..1384]
  sys.review.put (ref payload) set
  var out = sys.gateway.Output { }
  let r = sys.gateway.service.source.call state out payload
  let answer = state.service.answers.ready
  var reply = try answer
  if r.status != 0 then print reply.bytes[8..int r.bytes]
  assert r.status == 0 && r.bytes >= 72
  let hex = copy reply.bytes[8..72]
  state.service.answers.ready = Some reply
  sys.home.look.unhex hex
}

type Step = enum#byte Seed#0 | Forward#1 | Start#2 | Plan#3 | Interrupted#4 | Judge#5 | Answer#6 | Resume#7 | Edit#8 | Moves#9 | Moved#10 | Install#12 | Publish#13 | Parents#14 | Nothing#15 | Same#16 | Installed#17 | Refused#18

-- count is the number of open questions, or the person whose branch it is.
type Do = rec step Step, count int

global allready bool

-- The revision under review, for the first comparison.
global offered buffer 80 byte

fn advance c ref std.fs.Session, root ref std.fs.Root, entry std.fs.FileRef, next str -> bool = {
  let status, now = sys.review.branch.showing root entry.file
  status == std.fs.Ok && sys.review.branch.select_more c entry now next == std.fs.Ok
}

fn good status std.fs.Status = expect status std.fs.Ok

fn expect status std.fs.Status, wanted std.fs.Status = {
  if status != wanted then {
    print "review: status " (int (u32 status)) " at " sys.review.project.stopped "\n"
    panic "a step failed"
  }
}

-- Nothing is planned yet, and no plan is not an empty project.
-- Weather 100 on Main, and each person's work on a branch of their own.
fn seed root ref std.fs.Root, c ref std.fs.Session = {
  var first = buffer byte
  for person in 0..4 {
    use std.fs
    if person > 0 then { good (sys.review.project.saved c (who person) (fs.any ()) first).status }
    let opened_branch, grant = fs.branch root (entry c (who person)).file
    good opened_branch
    var v = try grant
    for i in 0..6 {
      let bytes = work person i
      if bytes.len > 0 then save v (path i) bytes
    }
    if person == 0 then {
      let status, now = fs.revision v
      good status
      sys.review.put (ref first) now
    }
  }
}

fn steps state ref sys.gateway.State, root ref std.fs.Root, c ref std.fs.Session, script view Do = {
  for action in script {
    use sys.review.branch sys.review std.fs sys.review.record sys.review.project
    let step = action.step
    let source = action.count
    print "review: step " (int (byte step)) "\n"
    if step == Seed then {
      seed root c
    } else if step == Forward || step == Moves then {
      let person = entry c "Anna"
      let status, grant = fs.branch root person.file
      good status
      var v = try grant
      if step == Moves then save v "weather.g" (anna "6")
      let read, now = fs.revision v
      let main = entry c "Main"
      assert read == fs.Ok && advance c root main now
      if step == Moves then print "review: kept A3 while Anna went on\n"
    } else if step == Start || step == Nothing || step == Refused then {
      let main = entry c "Main"
      let name = if step == Nothing then "again" else if source == 0 then "two/words" else if source == 1 || source == 2 then "weather" else if source == 3 then "notes" else "none"
      expect (branch.start c name main) (if source == 0 then fs.Invalid else if step == Refused && source == 1 then fs.Occupied else fs.Ok)
      trim offered
      if step == Refused then {
        for b in "GRDNREV2" { push offered b }
      } else {
        let status, now = branch.showing root (entry c (who source)).file
        good status
        for b in now { push offered b }
      }
    } else if step == Plan then {
      let ready = branch.prepare c root offered
      if source > 0 then {
        expect ready (if source == 1 then fs.Missing else if source == 3 then fs.Conflict else fs.End)
        if ready == fs.End then print "review: repeating it finds nothing to do\n"
        continue
      }
      good ready
      let waiting = branch.pending ()
      assert waiting >= 0
      expect (branch.settle c root) fs.Invalid
      good (branch.load root waiting true)
      assert source_review.ask state (source_review.none ()) == 0 && review.outcome == review.Planned
      let made = branch.settle c root
      if made != fs.Ok then print "review: stopped at " project.stopped "\n"
      good made
    } else if step == Interrupted || step == Edit then {
      let status, grant = fs.branch root record.current.candidate.file
      good status
      var v = try grant
      if step == Interrupted then {
        record.rounds[0].planned = false
        review.forget ()
      }
      save v (if step == Edit then "weather.g" else "todo.txt") (if step == Edit then settled () else text "ask Ben\n")
    } else if step == Resume then {
      assert branch.resume c "weather" == fs.Ok && branch.pending () < 0
    } else if step == Judge || step == Answer then {
      good (branch.look c root)
      var opened = 0
      for round in 0..record.rounds.len {
        good (branch.load root round false)
        assert source_review.ask state (source_review.none ()) == 0
        if step == Answer then for item in review.items {
          if review.asks item.kind && !review.settled item then {
            if round > 0 then {
              source_review.has item review.BASE "const SCALE int = 2"
              source_review.has item review.TARGET "const SCALE int = 4"
              source_review.has item review.SOURCE "const SCALE int = 6"
              print "review: compared again after the target moved\n"
            }
            review.decide item (if review.alike item review.TARGET review.CANDIDATE then review.Target else review.Accepted)
          }
        }
        opened = opened + review.open ()
        allready = branch.judged ()
      }
      let theirs = try review.find branch.whole "todo.txt"
      assert theirs.next > 0 && opened == (if step == Answer then 0 else action.count) && allready == (opened == 0)
      good (branch.keep c)
      print "review: " opened " open questions in " record.rounds.len " comparisons\n"
    } else if step == Moved || step == Publish then {
      assert allready
      expect (branch.publish c root) (if step == Moved then fs.Conflict else fs.Ok)
    } else if step == Install then {
      var files = buffer byte
      review.put (ref files) branch.whole
      save c "installed" (derive state files)
    } else if step == Parents then {
      let there, main = branch.showing root (entry c "Main").file
      let here, now = branch.showing root (entry c (who source)).file
      let status, both = fs.common c main now
      assert there == fs.Ok && here == fs.Ok && status == fs.Ok && review.same both now
      print "review: Main follows both sides\n"
    } else if step == Same then {
      let status, grant = fs.branch root (entry c "Main").file
      good status
      var v = try grant
      var set = buffer byte
      good (project.alone v "notes.txt" (ref set))
      let f = try review.file set 0
      assert review.same set[f.bytes.start..f.bytes.end] "Anna\n"
      print "review: kept our own bytes\n"
    } else {
      var set = buffer byte
      good (project.alone c "installed" (ref set))
      let f = try review.file set 0
      assert recordstage 32 == 0 && recordwrite 0 set[f.bytes.start..f.bytes.end] == 0 && recordfinish (sha256 "reviewed") >= 0
      print "review: read the reviewed hash on the first computer\n"
    }
  }
}

fn graph state ref sys.gateway.State, op std.gateway.SourceOp, where str -> sys.gateway.service.SourceReply = {
  var q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = op }
  assert std.gateway.address (ref q) "" where "" ""
  var out = sys.gateway.Output { }
  sys.gateway.service.source.call state out (encode q)[8..1384]
}

-- The Mac gives its compiler to no start that names a program of its own,
-- as the project's filesystem is here. So this start has neither.
-- Four reviews of this project left Source no ref and no session.
fn launch state ref sys.gateway.State = {
  assert (graph state std.gateway.SourceSessions "").bytes == 0
  assert (graph state std.gateway.SourceLog "main").status != 0
  var id = arr 32 byte
  assert recordread (sha256 "reviewed") 0 id == 32 && saved_program.launch state id >= 0
  print "review: launched by the reviewed hash\n"
}

fn plan script ref buffer Do, step Step, count int = push script Do { step, count }

fn check state ref sys.gateway.State = {
  let past = review_files.started ()
  if past == 3 then {
    launch state
    return
  }
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn prog review_files.main rx
  var root = std.fs.Root { tx }
  var c = fs_client.connected (ref root)
  var script = buffer Do
  if past == 0 then {
    plan script Seed 0
    plan script Forward 0
    plan script Start 2
    plan script Plan 0
    plan script Interrupted 0
    plan script Plan 0
    plan script Judge 2
  } else if past == 1 then {
    plan script Resume 0
    plan script Judge 2
    plan script Install 0
    plan script Judge 2
    plan script Edit 0
    plan script Answer 0
    plan script Moves 0
    plan script Judge 0
    plan script Moved 0
    plan script Plan 0
    plan script Judge 1
    plan script Answer 0
    plan script Install 0
    plan script Publish 0
    plan script Publish 0
    plan script Parents 2
    plan script Nothing 2
    plan script Plan 12
    plan script Start 3
    plan script Plan 0
    plan script Judge 1
    plan script Answer 0
    plan script Publish 0
    plan script Same 0
    plan script Parents 3
    plan script Nothing 3
    plan script Plan 12
    plan script Refused 0
    plan script Refused 1
    plan script Refused 4
    plan script Plan 1
  } else {
    plan script Resume 0
    plan script Parents 3
    plan script Same 0
    plan script Installed 0
  }
  steps state (ref root) (ref c) script
}

fn main boots rchan sys.gateway.Boot = {
  var state = sys.gateway.State { boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then state.inspect.instance = b.instance else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
    } else if b.kind == u32 sys.BootInit then {
      let tx, rx = std.mailbox.packets (try portgrant)
      var checked = rx
      assert std.mailbox.valid checked
      state.service.initTx = Some tx
      state.service.initRx = Some checked
    } else if b.kind == u32 sys.BootAgent then {
      check (ref state)
      print "review: passed\n"
      let tx, rx = std.mailbox.split arr byte (try portgrant)
      var port = sys.gateway.Output { channel = Some tx }
      sys.gateway.run state port (Some rx)
      return
    }
  }
}
