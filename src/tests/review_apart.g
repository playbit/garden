-- Reviews with what can go wrong in them: people who save meanwhile, an
-- older copy of the record, lost power between two saves and inputs that
-- cannot be compared. Every line of the story is one act.

-- branch is a number for who, below. other is a second branch, a text, a
-- count of questions or a choice. want is the status to expect. Settle asks
-- for the plan first, with 1 not at all and with 2 only once. Older keeps
-- the record as another window has it, and with 1 saves it. Regret asks for
-- a side that the candidate lacks. Other is a candidate that another
-- computer made. Rename gives the note the name of text 17. Every Start
-- names a new review and Resume opens one by its number. Where is the side
-- that has the file which stopped the last step. Racing settles while
-- somebody renames the note.
type Act = enum#byte Seed#0 | Save#1 | Take#2 | Fork#3 | Start#4 | Prepare#5 | Settle#6 | Judge#7 | Answer#8 | Publish#9 | Resume#10 | Holds#11 | Lacks#12 | Older#13 | Remove#14 | Regret#15 | Hostile#16 | Many#17 | Empty#18 | Other#19 | Choose#20 | Rename#21 | Where#22 | Racing#23

type Line = rec
  act Act,
  branch int,
  other int,
  want int

const CANDIDATE int = 4
const NAMES str = "Side   Middle Other  Apart  Nested Taken  Named  Called Broken Moved  Undone Stale  Rival  Long   Twice  Raced  Crowd  East   West   "

fn who i int -> str = {
  if i <= CANDIDATE then return review_restart.who i
  var end = 7 * (i - 4)
  while NAMES[end - 1] == 32 { end = end - 1 }
  NAMES[7 * (i - 5)..end]
}

fn place c ref std.fs.Session, i int -> std.fs.FileRef = {
  if i == CANDIDATE then return sys.review.record.current.candidate
  review_restart.entry c (who i)
}

-- Texts 2 and 16 are a note, 17 is a note renamed, and 14 and 15 belong
-- inside one. 18 is a new sensor, 19 a caller below it, and 20 is no G.
-- 21 is 5 with another value of extra, and 22 to 24 are 5 without extra,
-- and alone, with more or with first. Every other one is weather.g.
fn path i int -> str = if i == 2 || i == 16 then "notes.txt" else if i == 17 then "kept.txt" else if i == 14 || i == 15 then "notes.txt/more.txt" else if i == 18 then "weather/sensor.g" else if i == 19 then "weather/sensor/deep.g" else "weather.g"

fn words i int -> buffer byte = {
  use sys.review
  if i == 2 then return review_restart.text "later\n"
  if i == 17 then return review_restart.text "kept\n"
  if i == 18 then return review_restart.text "fn read -> int = 10\n\nfn trend -> int = 2\n"
  if i == 19 then return review_restart.text "fn show -> int = trend ()\n"
  if i == 20 then return review_restart.text "fn = (\n"
  if i > 20 then {
    var some = review_restart.anna "5"
    review.put (ref some) (if i == 21 then "\nfn extra -> int = 8\n" else if i == 23 then "\nfn more -> int = 8\n" else if i == 24 then "\nfn first -> int = 9\n" else "")
    return some
  }
  if i > 13 then return review_restart.text (if i == 14 then "more\n" else if i == 15 then "still more\n" else "much later\n")
  var out = if i == 1 then review_restart.settled () else if i >= 6 && i <= 8 then review_restart.ben () else review_restart.anna (if i == 3 then "6" else if i == 4 then "7" else if i == 9 || i == 5 then "5" else "8")
  if i < 6 || i > 8 then review.put (ref out) "\nfn extra -> int = 7\n"
  if i == 5 || i == 10 || i == 11 then review.put (ref out) "\nfn more -> int = 8\n"
  if i == 6 || i == 8 || i == 11 then review.put (ref out) "\nfn first -> int = 9\n"
  if i == 7 then review.put (ref out) "\nfn second -> int = 9\n"
  if i == 8 then review.put (ref out) "\nfn ours -> int = 9\n"
  out
}

fn sought i int -> str = if i == 1 then "fn extra" else if i == 2 then "later" else if i == 5 then "fn more" else if i == 16 then "much later" else if i == 17 then "later" else if i == 19 then "trend" else if i == 21 then "extra -> int = 8" else if i > 13 && i < 24 then "more" else if i == 12 then "SCALE int = 3" else if i == 13 then "SCALE int = 2" else "fn first"

fn contains text str, part str -> bool = {
  for i in 0..text.len - part.len + 1 {
    if sys.review.same text[i..i + part.len] part then return true
  }
  false
}

fn tell state ref sys.gateway.State, root ref std.fs.Root, c ref std.fs.Session, story view Line = {
  var older = buffer byte
  var reviews = 0
  for line in story {
    use sys.review.branch sys.review std.fs sys.review.project sys.review.record
    let act = line.act
    print "review: act " (int (byte act)) " " line.branch " " line.other "\n"
    var got = fs.Ok
    var saving = false
    if act == Seed then review_restart.seed root c else if act == Save || act == Holds || act == Lacks || act == Remove || act == Rename then {
      let status, grant = fs.branch root (place c line.branch).file
      assert status == fs.Ok
      var v = try grant
      let path = path line.other
      if act == Save then review_restart.save v path (words line.other) else if act == Remove then {
        let old = fs.open v path fs.READ (fs.any ())
        assert old.status == fs.Ok
        got = (fs.delete v old.file (project.request ())).status
      } else if act == Rename then {
        let old = fs.open v path fs.READ (fs.any ())
        let folder = fs.lookup v 1
        got = (fs.move v old folder "kept.txt" fs.EXCLUSIVE (project.request ())).status
      } else {
        var set = buffer byte
        got = project.alone v path (ref set)
        if got == fs.Ok then {
          let f = try review.file set 0
          assert contains set[f.bytes.start..f.bytes.end] (sought line.other) == (act == Holds)
        }
      }
    } else if act == Take || act == Fork || act == Start || act == Empty then {
      let status, now = branch.showing root (place c line.other).file
      assert status == fs.Ok
      if act == Fork || act == Empty then got = (project.saved c (who line.branch) (fs.any ()) (if act == Empty then now[0..8] else now[0..now.len])).status else if act == Take then {
        let entry = place c line.branch
        let there, was = branch.showing root entry.file
        assert there == fs.Ok
        got = branch.select_more c entry was (branch.joined was now)
      } else {
        let main = place c line.branch
        got = branch.start c "abcdefghijklmnopqrstuvwxyz"[reviews..reviews + 1] main now
        reviews = reviews + 1
      }
    } else if act == Prepare then got = branch.prepare c root else if act == Settle then {
      let joining = branch.planning == branch.Joining
      while line.other != 1 {
        if !joining then got = branch.retake c root
        if got != fs.Ok || joining && review.outcome == review.Planned then break
        assert source_review.ask state branch.wanted == 0
        if line.other == 2 then break
      }
      if got == fs.Ok || got == fs.End then got = branch.settle c root
    } else if act == Judge || act == Answer || act == Choose then {
      got = branch.look c root
      var opened = 0
      var all = false
      for i in 0..branch.count () {
        if got != fs.Ok then break
        got = branch.load c root i
        if got != fs.Ok then break
        let answered = source_review.ask state (source_review.none ())
        assert answered == 0 || act == Choose && review.outcome == review.Files
        opened = opened + review.open ()
        if act == Answer then for item in review.items {
          if review.asks item && !review.settled item then review.decide item review.Accepted
        }
        all = branch.judged ()
        if act == Choose then {
          for item in review.items {
            let theirs = item.pieces[review.SOURCE]
            let named = review.texts[item.name.start..item.name.end]
            let wanted = if line.branch == 0 then item.kind == review.Conflict && contains review.texts[theirs.start..theirs.end] (sought 12) else item.kind == review.Whole && review.same named (path line.branch)
            if wanted then got = branch.take item (if line.other == 1 then review.Source else review.Target)
          }
          break
        }
      }
      if got == fs.Ok then {
        print "review: " opened " open\n"
        assert act != Judge || opened == line.other
        assert act == Choose || all == (act == Answer || opened == 0)
      }
      saving = got == fs.Ok
    } else if act == Publish then got = branch.publish c root else if act == Resume then {
      got = branch.resume c "abcdefghijklmnopqrstuvwxyz"[line.other..line.other + 1]
    } else if act == Older then {
      if line.other == 0 then older = record.write () else {
        assert record.read older
        saving = true
      }
    } else if act == Regret then {
      for item in review.items { if review.asks item then review.decide item review.Source }
    } else if act == Other then {
      record.current.candidate = place c line.other
    } else if act == Where then {
      assert branch.stopped_in == line.other
    } else if act == Hostile then {
      record.current.source.size = 0
      saving = true
    } else {
      for i in 0..record.DECISIONS + 1 {
        var d = review.Decision { }
        store d.key 0 (i + 1)
        push review.decisions d
      }
      saving = true
    }
    if saving then got = branch.keep c
    if int (u32 got) != line.want then {
      print "review: status " (int (u32 got)) " at " project.stopped " in " branch.stopped_in "\n"
      panic "the story went another way"
    }
  }
}

fn add story ref buffer Line, act Act, branch int, other int, want int = push story Line { act, branch, other, want }

-- Power goes after the candidate was made and before the record names it, and
-- somebody has edited it. Settling without a plan writes nothing: having
-- none is not the same as an empty project.
fn unnamed story ref buffer Line = {
  add story Seed 0 0 0
  add story Take 0 1 0
  add story Start 0 2 0
  add story Prepare 0 0 0
  add story Older 0 0 0
  add story Settle 0 1 2
  add story Settle 0 0 0
  add story Save 4 2 0
  add story Older 0 1 0
  add story Resume 0 0 0
  add story Settle 0 1 2
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 2 0
  add story Judge 0 2 0
}

-- A person writes over what only Ben changed, which is a question too. They
-- give the scale to Ben and then to Main, and their other edits stay. What
-- was judged before a question went to a side is not what they get.
fn chosen story ref buffer Line = {
  add story Save 4 10 0
  add story Judge 0 3 0
  add story Choose 0 1 0
  add story Settle 0 2 2
  add story Settle 0 0 0
  add story Publish 0 0 2
  add story Holds 4 12 0
  add story Holds 4 5 0
  add story Choose 0 0 0
  add story Settle 0 0 0
  add story Holds 4 13 0
  add story Holds 4 5 0
  add story Answer 0 0 0
  add story Choose 0 1 0
  add story Publish 0 0 2
}

-- Only what was judged is published, and an answer can be taken back until
-- then.
fn published story ref buffer Line = {
  add story Answer 0 0 0
  add story Regret 0 0 0
  add story Publish 0 0 2
  add story Answer 0 0 0
  add story Save 4 1 0
  add story Publish 0 0 0
  add story Holds 0 5 0
  add story Answer 0 0 0
  add story Publish 0 0 0
  add story Prepare 0 0 12
}

-- Main moves. Power goes once the candidate follows it and before the plan
-- is written. A person takes a note away, and two save the same file.
fn meanwhile story ref buffer Line = {
  add story Older 0 0 0
  add story Save 0 3 0
  add story Save 4 9 0
  add story Judge 0 0 11
  add story Fork 5 4 0
  add story Save 5 5 0
  add story Prepare 0 0 0
  add story Take 4 0 0
  add story Resume 0 0 0
  add story Remove 4 2 0
  add story Take 4 5 0
  add story Prepare 0 0 0
  add story Settle 0 0 3
  add story Save 4 5 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 5 0
  add story Holds 4 2 1
}

-- Another window saves a record that knows nothing of it. What Main changed
-- is asked about all the same.
fn forgotten story ref buffer Line = {
  add story Older 0 1 0
  add story Resume 0 0 0
  add story Prepare 0 0 12
  add story Judge 0 2 0
  add story Publish 0 0 2
  add story Answer 0 0 0
  add story Publish 0 0 0
  add story Holds 0 5 0
}

-- The record names a candidate that another computer made. It lacks what
-- Main and Ben have, and takes both in.
fn replaced story ref buffer Line = {
  add story Save 2 6 0
  add story Fork 7 1 0
  add story Start 0 2 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 0 0
  add story Other 0 7 0
  add story Judge 0 0 11
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 0 11
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Prepare 0 0 12
  add story Judge 0 0 0
  add story Holds 4 6 0
}

-- Main and Ben each settle the same two versions their own way. What they
-- share cannot be read, so a new review joins nothing and an older one whose
-- candidate settled them too stops as well. Two branches with nothing in
-- common cannot be compared either.
fn ambiguous story ref buffer Line = {
  add story Fork 6 2 0
  add story Save 6 7 0
  add story Save 2 8 0
  add story Take 0 6 0
  add story Prepare 0 0 3
  add story Where 0 0 0
  add story Start 3 0 0
  add story Prepare 0 0 3
  add story Resume 0 2 0
  add story Judge 0 0 11
  add story Save 0 8 0
  add story Resume 0 1 0
  add story Judge 0 0 11
  add story Prepare 0 0 3
  add story Empty 8 0 0
  add story Start 0 8 2
  add story Save 8 2 0
  add story Start 0 8 0
  add story Prepare 0 0 1
  add story Resume 0 0 0
  add story Judge 0 0 12
}

-- Ben removes a note and the one inside it, and Main edits both. A person
-- gives only the outer one to Ben. It cannot go alone, so that stops. Once
-- the person removes the inner one, it goes.
fn nested story ref buffer Line = {
  add story Save 0 2 0
  add story Save 0 14 0
  add story Fork 9 0 0
  add story Remove 9 2 0
  add story Save 0 16 0
  add story Save 0 15 0
  add story Start 0 9 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 2 0
  add story Choose 2 1 0
  add story Settle 0 0 9
  add story Holds 4 15 0
  add story Remove 4 15 0
  add story Judge 0 2 0
  add story Choose 2 1 0
  add story Settle 0 0 0
  add story Holds 4 2 1
}

-- Main takes the reviewed revision itself while someone judges. The candidate
-- has all of it, and still Main is not what they saw.
fn taken story ref buffer Line = {
  add story Fork 10 0 0
  add story Save 10 2 0
  add story Start 0 10 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Save 4 10 0
  add story Answer 0 0 0
  add story Take 0 10 0
  add story Publish 0 0 3
  add story Answer 0 0 0
  add story Publish 0 0 0
}

-- A person renames a note before the plan is written, and saves another one
-- in its place. Both stay.
fn renamed story ref buffer Line = {
  add story Fork 11 0 0
  add story Save 11 16 0
  add story Save 0 1 0
  add story Start 0 11 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Rename 4 2 0
  add story Save 4 2 0
  add story Save 0 10 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 17 0
  add story Holds 4 2 0
}

-- A person takes one note away and gives another one its name. What they
-- put there stays, although both notes came from the join.
fn replacing story ref buffer Line = {
  add story Save 0 17 0
  add story Fork 14 0 0
  add story Save 14 3 0
  add story Start 0 14 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Save 0 9 0
  add story Prepare 0 0 0
  add story Remove 4 17 0
  add story Rename 4 2 0
  add story Settle 0 0 0
  add story Holds 4 17 0
  add story Holds 4 2 1
}

-- Main gains a nearer trend than the one a person called. That is asked
-- when the call came after the plan was read, by both comparisons, and when
-- the record forgot that Main moved.
fn called story ref buffer Line = {
  add story Fork 12 0 0
  add story Save 12 1 0
  add story Start 0 12 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Answer 0 0 0
  add story Older 0 0 0
  add story Save 0 18 0
  add story Prepare 0 0 0
  add story Save 4 19 0
  add story Settle 0 0 0
  add story Judge 0 2 0
  add story Older 0 1 0
  add story Judge 0 1 0
  add story Answer 0 0 0
  add story Judge 0 0 0
}

-- The candidate's file is no G, so nothing in it can go to a side. The rest
-- of the review waits for the person who edits it.
fn unreadable story ref buffer Line = {
  add story Fork 13 0 0
  add story Save 13 3 0
  add story Save 0 4 0
  add story Start 0 13 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Save 4 20 0
  add story Choose 1 1 0
  add story Settle 0 0 2
  add story Publish 0 0 2
  add story Save 4 1 0
  add story Answer 0 0 0
  add story Publish 0 0 0
}

-- Main takes back what it added, which leaves Main and the other branch as
-- they were before either changed it. A person who worked from the old text
-- keeps a definition and a note that Main no longer has. Only the join knows,
-- and it asks no more once Main has the definition again.
fn undone story ref buffer Line = {
  add story Save 0 9 0
  add story Save 0 2 0
  add story Fork 15 0 0
  add story Save 15 19 0
  add story Start 0 15 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 0 0
  add story Save 0 22 0
  add story Remove 0 2 0
  add story Save 4 21 0
  add story Save 4 16 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 2 0
  add story Publish 0 0 2
  add story Save 4 22 0
  add story Judge 0 1 0
  add story Remove 4 2 0
  add story Judge 0 0 0
  add story Save 0 9 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 1 0
  add story Judge 0 0 0
  add story Save 4 22 0
  add story Judge 0 1 0
  add story Answer 0 0 0
  add story Publish 0 0 0
}

-- A person saves the text they had open while a plan takes Main's change in.
-- They never touched what Main took away, and it is back all the same.
fn stale story ref buffer Line = {
  add story Save 0 9 0
  add story Fork 16 0 0
  add story Save 16 2 0
  add story Start 0 16 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Save 0 22 0
  add story Prepare 0 0 0
  add story Save 4 5 0
  add story Settle 0 0 3
  add story Where 0 3 0
  add story Save 4 5 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Judge 0 1 0
  add story Publish 0 0 2
  add story Answer 0 0 0
  add story Publish 0 0 0
}

-- Main and a person each give a definition another name. The candidate has
-- both until the person takes theirs away.
fn rivals story ref buffer Line = {
  add story Save 0 9 0
  add story Fork 17 0 0
  add story Save 17 16 0
  add story Start 0 17 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Save 0 23 0
  add story Save 4 24 0
  add story Prepare 0 0 0
  add story Settle 0 0 0
  add story Holds 4 5 0
  add story Holds 4 24 0
  add story Judge 0 1 0
  add story Save 4 23 0
  add story Judge 0 0 0
}

-- Two computers write the same bytes, which is one text. When they differ,
-- the candidate has the two versions, also while Main moves.
fn twice story ref buffer Line = {
  add story Fork 19 4 0
  add story Save 19 5 0
  add story Save 4 5 0
  add story Take 4 19 0
  add story Judge 0 1 0
  add story Fork 21 4 0
  add story Save 21 23 0
  add story Save 4 9 0
  add story Take 4 21 0
  add story Judge 0 0 3
  add story Where 0 3 0
  add story Save 0 3 0
  add story Prepare 0 0 3
  add story Where 0 3 0
}

-- Main moves until the record has no room for another join. The first one
-- takes no room. Every other one is compared, and none of them asks.
fn long story ref buffer Line = {
  add story Fork 18 0 0
  add story Save 18 2 0
  add story Start 0 18 0
  for i in 0..sys.review.record.JOINS + 1 {
    add story Prepare 0 0 0
    add story Settle 0 0 0
    if i == sys.review.record.JOINS then add story Judge 0 0 0
    add story Save 0 (if i % 2 == 0 then 9 else 5) 0
  }
  add story Prepare 0 0 4
}

-- Too many answers, and a record whose source has no save in it.
fn damaged story ref buffer Line = {
  add story Many 0 0 4
  add story Resume 0 1 0
  add story Hostile 0 0 0
  add story Resume 0 1 7
}

fn check state ref sys.gateway.State = {
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn prog review_files.main rx
  var root = std.fs.Root { tx }
  var c = fs_client.connected (ref root)
  var story = buffer Line
  unnamed (ref story)
  chosen (ref story)
  published (ref story)
  meanwhile (ref story)
  forgotten (ref story)
  replaced (ref story)
  ambiguous (ref story)
  nested (ref story)
  taken (ref story)
  renamed (ref story)
  replacing (ref story)
  called (ref story)
  unreadable (ref story)
  undone (ref story)
  stale (ref story)
  rivals (ref story)
  twice (ref story)
  long (ref story)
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
