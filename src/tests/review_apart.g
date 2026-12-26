-- One review with what can go wrong in it: people who save meanwhile, an
-- older copy of the record, lost power between two saves and inputs that
-- cannot be compared. Every line of the story is one act.

-- branch is a number for who, below. other is a second branch, a text, a
-- count or a choice. want is the status to expect. Older keeps the record
-- as another window has it, and with 1 saves it. Lost and Half are power
-- going before the record names the candidate, and before the candidate
-- follows a saved comparison. Twice and Other are another computer's work.
type Act = enum#byte Seed#0 | Save#1 | Take#2 | Fork#3 | Start#4 | Prepare#5 | Settle#6 | Judge#7 | Answer#8 | Publish#9 | Resume#10 | Holds#11 | Lacks#12 | Older#13 | Lost#14 | Half#15 | Hostile#16 | Many#17 | Twice#18 | Other#19

type Line = rec
  act Act,
  branch int,
  other int,
  want int

const CANDIDATE int = 4

fn who i int -> str = if i < CANDIDATE then review_restart.who i else if i == 5 then "Side" else if i == 6 then "Middle" else "Other"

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
        got = branch.start c (if line.branch == 3 then "none" else if line.other == 1 then "third" else if line.other == 2 && record.rounds.len > 0 then "second" else "first") main
        trim offered
        for b in now { push offered b }
      }
    } else if act == Prepare then {
      let before = record.rounds.len
      got = branch.prepare c root offered
      assert record.rounds.len == before + line.other
    } else if act == Settle then {
      if line.other == 0 then {
        got = branch.load root (branch.pending ()) true
        assert got == fs.Ok && source_review.ask state (source_review.none ()) == 0
      }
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
      got = branch.resume c (if line.branch == 0 then "first" else if line.branch == 1 then "second" else "third")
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
    } else if act == Twice then {
      var theirs = record.rounds[0]
      theirs.planned = false
      got = (branch.store c "/comparisons/copy [conflict: Ben]" (record.comparison theirs)).status
    } else if act == Other then {
      record.current.candidate = place c line.other
      got = branch.look c root
    } else if act == Hostile then {
      var empty = record.rounds[0]
      empty.sides[review.BASE].size = 0
      let bytes = record.comparison empty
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

-- The record does not name the candidate yet when power goes, and somebody
-- has edited it. Settling without a plan writes nothing: having none is not
-- the same as an empty project.
fn unnamed story ref buffer Line = {
  add story Seed 0 0 0
  add story Take 0 1 0
  add story Start 0 2 0
  add story Prepare 0 1 0
  add story Save 4 2 0
  add story Lost 0 0 0
  add story Prepare 0 0 0
  add story Settle 0 1 2
  add story Settle 0 0 0
  add story Holds 4 2 0
  add story Answer 0 1 0
}

-- Only what was judged is published. The next edit starts another
-- comparison of the same review.
fn published story ref buffer Line = {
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
}

-- Main moves, and two people save on the candidate while its plan is made.
-- An older copy of the record cannot take that comparison away.
fn meanwhile story ref buffer Line = {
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
}

-- The comparison is saved and power goes before the candidate follows both.
-- Then somebody edits, and the comparison is made again with that.
fn half story ref buffer Line = {
  add story Save 0 4 0
  add story Save 4 10 0
  add story Half 0 0 0
  add story Save 4 11 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 6 0
  add story Answer 0 1 0
  add story Publish 0 0 0
  add story Resume 0 4 0
}

-- Main takes exactly the revision under review some other way. Comparing
-- with it again leaves the first comparison in place.
fn forward story ref buffer Line = {
  add story Take 1 0 0
  add story Save 1 2 0
  add story Start 0 1 0
  add story Prepare 0 1 0
  add story Settle 0 0 0
  add story Save 4 1 0
  add story Judge 0 0 0
  add story Take 0 1 0
  add story Publish 0 0 3
  add story Prepare 0 1 0
  add story Resume 2 2 0
}

-- Another computer made the same comparison and a candidate of its own.
-- What both made adds up.
fn twice story ref buffer Line = {
  add story Save 2 6 0
  add story Fork 6 2 0
  add story Save 2 7 0
  add story Start 0 2 0
  add story Prepare 0 1 0
  add story Settle 0 0 0
  add story Answer 0 0 0
  add story Twice 0 0 0
  add story Resume 1 1 0
  add story Judge 0 0 0
  add story Fork 7 0 0
  add story Other 0 7 11
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 0 0
}

-- Main and Ben each settle the same two versions their own way. What they
-- share cannot be read, so no comparison is made and earlier work goes on.
fn ambiguous story ref buffer Line = {
  add story Take 0 6 0
  add story Start 3 0 0
  add story Prepare 0 0 3
  add story Resume 1 1 0
  add story Save 0 8 0
  add story Judge 0 0 0
  add story Publish 0 0 3
  add story Prepare 0 0 3
  add story Judge 0 0 0
}

-- Too many answers, and a comparison whose revision has no save in it.
fn damaged story ref buffer Line = {
  add story Many 0 0 4
  add story Hostile 0 0 0
  add story Resume 1 0 7
}

fn check state ref sys.gateway.State = {
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn prog review_files.main rx
  var root = std.fs.Root { tx }
  var c = fs_client.connected (ref root)
  var story = buffer Line
  unnamed (ref story)
  published (ref story)
  meanwhile (ref story)
  half (ref story)
  forward (ref story)
  twice (ref story)
  ambiguous (ref story)
  damaged (ref story)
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
