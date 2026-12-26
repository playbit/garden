-- One review with what can go wrong in it: people who save meanwhile, an
-- older copy of the record, lost power between two saves and inputs that
-- cannot be compared. Every line of the story is one act.

-- branch is Main, Anna, Ben, Dana, the candidate, Side or Middle. other is
-- a second branch, a text or a count. want is the status to expect.
type Act = enum#byte Seed#0 | Save#1 | Take#2 | Fork#3 | Start#4 | Prepare#5 | Settle#6 | Judge#7 | Answer#8 | Publish#9 | Resume#10 | Holds#11 | Lacks#12 | Older#13 | Lost#14 | Half#15 | Hostile#16 | Many#17

type Line = rec
  act Act,
  branch int,
  other int,
  want int

const CANDIDATE int = 4

fn who i int -> str = if i < CANDIDATE then review_restart.who i else if i == 5 then "Side" else "Middle"

fn place c ref std.fs.Session, i int -> std.fs.FileRef = {
  if i == CANDIDATE then return sys.review.record.current.candidate
  review_restart.entry c (who i)
}

-- Text 2 is a note and every other one is weather.g.
fn words i int -> buffer byte = {
  use sys.review
  if i == 2 then return review_restart.text "later\n"
  var out = if i == 1 then review_restart.settled () else if i >= 6 && i <= 8 then review_restart.ben () else review_restart.anna (if i == 3 then "6" else if i == 4 then "7" else if i == 9 || i == 5 then "5" else "8")
  if i < 6 || i > 8 then review.put (ref out) "\nfn extra -> int = 7\n"
  if i == 5 || i == 10 || i == 11 then review.put (ref out) "\nfn more -> int = 8\n"
  if i == 6 || i == 8 || i == 11 then review.put (ref out) "\nfn first -> int = 9\n"
  if i == 7 then review.put (ref out) "\nfn second -> int = 9\n"
  if i == 8 then review.put (ref out) "\nfn ours -> int = 9\n"
  out
}

fn sought i int -> str = if i == 1 then "fn extra" else if i == 2 then "later" else if i == 5 then "fn more" else "fn first"

fn contains text str, part str -> bool = {
  for i in 0..text.len - part.len + 1 {
    if sys.review.same text[i..i + part.len] part then return true
  }
  false
}

-- Another window still has the record as it was.
-- The candidate exists and power went before the record named it.
-- The comparison is saved and power went before the candidate grew.
-- A revision with no save in it.
fn tell state ref sys.gateway.State, root ref std.fs.Root, c ref std.fs.Session, story view Line = {
  var older = buffer byte
  var offered = buffer 80 byte
  for line in story {
    use sys.review.branch sys.review sys.review.record std.fs sys.review.project
    let act = line.act
    print "review: act " (int (byte act)) " " line.branch " " line.other "\n"
    var got = fs.Ok
    if act == Seed then review_restart.seed root c else if act == Save || act == Holds || act == Lacks then {
      let status, grant = fs.branch root (place c line.branch).file
      assert status == fs.Ok
      var v = try grant
      let path = if line.other == 2 then "notes.txt" else "weather.g"
      if act == Save then review_restart.save v path (words line.other) else {
        var set = buffer byte
        got = project.alone v path (ref set)
        if got == fs.Ok then {
          let f = try review.file set 0
          assert contains set[f.bytes.start..f.bytes.end] (sought line.other) == (act == Holds)
        }
      }
    } else if act == Take || act == Fork || act == Start then {
      let status, now = branch.showing root (place c line.other).file
      assert status == fs.Ok
      if act == Fork then got = (project.saved c (who line.branch) (fs.any ()) now).status else if act == Take then {
        let entry = place c line.branch
        let there, was = branch.showing root entry.file
        assert there == fs.Ok
        got = branch.select_more c entry was (branch.joined was now)
      } else {
        let main = place c line.branch
        got = branch.start c (if line.branch == 3 then "none" else if line.other == 2 && record.rounds.len > 0 then "second" else "first") main
        trim offered
        for b in now { push offered b }
      }
    } else if act == Prepare then {
      let before = record.rounds.len
      got = branch.prepare c root offered
      assert record.rounds.len == before + line.other
    } else if act == Settle then {
      got = branch.load root (branch.pending ()) true
      assert got == fs.Ok && source_review.ask state (source_review.none ()) == 0
      got = branch.settle c root
    } else if act == Judge || act == Answer then {
      good (branch.look c root)
      var opened = 0
      var all = false
      for i in 0..record.rounds.len {
        good (branch.load root i false)
        assert source_review.ask state (source_review.none ()) == 0
        opened = opened + review.open ()
        if act == Answer then for item in review.items {
          if review.asks item.kind && !review.settled item then review.decide item review.Accepted
        }
        all = branch.judged ()
      }
      print "review: " opened " open\n"
      assert opened > 0 == (line.other > 0) && all == (act == Answer || opened == 0)
      good (branch.keep c)
    } else if act == Publish then got = branch.publish c root else if act == Resume then {
      got = branch.resume c (if line.branch == 0 then "first" else "second")
      assert got != fs.Ok || record.rounds.len == line.other
    } else if act == Older then {
      if line.other == 0 then older = record.write () else got = (branch.store c "/record" older).status
    } else if act == Lost then {
      record.rounds[0].planned = false
      record.current.candidate = fs.FileRef { }
    } else if act == Half then {
      let here, mine = branch.showing root (place c CANDIDATE).file
      let there, main = branch.showing root (place c 0).file
      assert here == fs.Ok && there == fs.Ok
      got = branch.compare c root (-1) mine main
    } else if act == Hostile then {
      var bytes = record.comparison record.rounds[0]
      store bytes 24 0
      got = (branch.store c "/comparisons/hostile" bytes).status
    } else {
      for i in 0..record.DECISIONS + 1 {
        var d = review.Decision { }
        store d.key 0 (i + 1)
        push review.decisions d
      }
      got = branch.keep c
    }
    if int (u32 got) != line.want then {
      print "review: status " (int (u32 got)) " at " project.stopped "\n"
      panic "the story went another way"
    }
  }
}

fn good status std.fs.Status = review_restart.good status
fn add story ref buffer Line, act Act, branch int, other int, want int = push story Line { act, branch, other, want }

-- Somebody edits a candidate that the record does not name yet.
-- Only what was judged is published.
-- A published review goes on with the next edit.
-- Main moves, and a second person saves while the plan is made.
-- An older record cannot take the third comparison away.
-- Power goes after the comparison is saved, and then somebody edits.
-- Main took Ben's first save and a resolution of its own.
-- A file in the source has two versions. No comparison is made.
-- What both share has two versions. Earlier work goes on.
-- Neither side of a saved file goes past its bounds.
fn check state ref sys.gateway.State = {
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn prog review_files.main rx
  var root = std.fs.Root { tx }
  var c = fs_client.connected (ref root)
  var story = buffer Line
  add story Seed 0 0 0
  add story Take 0 1 0
  add story Start 0 2 0
  add story Prepare 0 1 0
  add story Save 4 2 0
  add story Lost 0 0 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 2 0
  add story Answer 0 1 0
  add story Save 4 1 0
  add story Publish 0 0 0
  add story Lacks 0 1 0
  add story Answer 0 1 0
  add story Publish 0 0 3
  add story Prepare 0 1 0
  add story Settle 0 0 0
  add story Answer 0 0 0
  add story Publish 0 0 0
  add story Holds 0 1 0
  add story Older 0 0 0
  add story Save 0 3 0
  add story Save 4 9 0
  add story Fork 5 4 0
  add story Save 5 5 0
  add story Prepare 0 1 0
  add story Take 4 5 0
  add story Settle 0 0 3
  add story Save 4 5 0
  add story Settle 0 0 0
  add story Holds 4 5 0
  add story Older 0 1 0
  add story Resume 0 3 0
  add story Judge 0 1 0
  add story Publish 0 0 2
  add story Answer 0 1 0
  add story Publish 0 0 0
  add story Holds 0 5 0
  add story Save 0 4 0
  add story Save 4 10 0
  add story Half 0 0 0
  add story Save 4 11 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 6 0
  add story Answer 0 1 0
  add story Publish 0 0 0
  add story Save 2 6 0
  add story Fork 6 2 0
  add story Save 2 7 0
  add story Start 0 2 0
  add story Prepare 0 1 0
  add story Settle 0 0 0
  add story Answer 0 0 0
  add story Take 0 6 0
  add story Start 3 0 0
  add story Prepare 0 0 3
  add story Resume 1 1 0
  add story Save 0 8 0
  add story Judge 0 0 0
  add story Publish 0 0 3
  add story Prepare 0 0 3
  add story Judge 0 0 0
  add story Many 0 0 4
  add story Hostile 0 0 0
  add story Resume 1 0 7
  tell state (ref root) (ref c) story
}

fn main boots rchan sys.gateway.Boot = {
  var state = sys.gateway.State { boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then state.inspect.instance = b.instance else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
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
