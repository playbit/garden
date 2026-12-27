-- Anna starts a review of Ben's branch on her Garden and Ben finishes it on
-- his. Each program stands in Home's place: it mounts the project, links it
-- through the port that init gave, and asks Source through the gateway.
-- tests/review-gardens.py boots them, cuts them and joins the two ports.
type Act = enum#byte Seed#0 | Forward#1 | Start#2 | Plan#3 | Judge#4 | Answer#5 | Resume#6 | Edit#7 | On#8 | Mark#9 | Moved#10 | Refused#11 | Publish#12 | Both#13 | Last#14 | Say#15 | Finished#16

-- count is the number of open questions, or which text to say.
type Do = rec act Act, count int

fn said n int -> str = match n {
  0 => "Anna planned it"
  1 => "Ben starts with nothing"
  2 => "Anna went on alone"
  3 => "Ben answered it"
  4 => "Anna is back"
  5 => "Ben is ready to publish"
  6 => "Ben published it"
  _ => "Anna has what Ben published"
}

fn plan script ref buffer Do, act Act, count int = push script Do { act, count }

-- Losing power after the answers lost none of them.
fn script who int, start int -> buffer Do = {
  var out = buffer Do
  if start == 3 then {
    plan out Resume 0
    plan out Both 0
    plan out Last 0
  } else if who == review_volume.ANNA then {
    if start == 0 then {
      plan out Seed 0
      plan out Forward 0
      plan out Start 0
      plan out Plan 0
      plan out Judge 2
      plan out Say 0
    } else if start == 1 then {
      plan out On 0
      plan out Say 2
    } else {
      plan out Mark 0
      plan out Say 4
      plan out Moved 0
      plan out Finished 0
      plan out Both 0
      plan out Last 0
      plan out Say 7
    }
  } else if start == 0 then plan out Say 1 else if start == 1 then {
    plan out Resume 0
    plan out Judge 2
    plan out Edit 0
    plan out Answer 0
    plan out Say 3
  } else {
    plan out Resume 0
    plan out Judge 0
    plan out Mark 0
    plan out Say 5
    plan out Moved 0
    plan out Refused 0
    plan out Plan 0
    plan out Judge 1
    plan out Answer 0
    plan out Publish 0
    plan out Last 0
    plan out Say 6
  }
  out
}

-- One question to Source, over the Channel that Home has.
fn asks g ref std.gateway.Gateway, body str, out ref buffer byte -> int = {
  use std.gateway
  if !gateway.sourceat g gateway.SourceReview 0 "" "" "" "" body 0 (sha256 body) then return -1
  for message in g.inbox {
    let kind = gateway.kind message
    if kind == u32 gateway.MsgSourceOut then sys.review.put out (gateway.payload message) else if kind == u32 gateway.MsgSourceErr then print (gateway.payload message) else if let e = gateway.fault message then {
      print "review: the gateway refused, reason " (u32 e.reason) "\n"
      return -1
    } else if let end = gateway.done message then return end.result
  }
  -1
}

-- Finished follows Moved. The record that came before Main moved has a join,
-- and the finished one has none.
--
-- G copies a function that waits into each place that calls it, so each has
-- one place here. Every step first reads what Main, Anna's branch and Ben's
-- show on this disk. Last prints what a finished review left there, which
-- must be the same on both, and also after a cut.
fn perform g ref std.gateway.Gateway, root ref std.fs.Root, c ref std.fs.Session, steps view Do = {
  var seen = buffer 80 byte
  for step in steps {
    use sys.review sys.review.branch std.fs sys.review.record
    let act = step.act
    if act == Say then {
      print "review: " (said step.count) "\n"
      continue
    }
    if act == Seed then review_restart.seed root c
    var files = arr 4 fs.FileRef
    var shows = arr 3 fs.Revision
    loop {
      var token = fs.any ()
      for i in 0..(if act == Finished then 4 else 3) {
        let f = fs.open c (if i == 3 then "reviews/weather/record" else review_restart.who i) fs.READ (fs.any ())
        assert f.status == fs.Ok && (fs.close c f.file 0 { }).status == fs.Ok
        files[i] = fs.FileRef { f.info.filesystem, f.info.file }
        if i == 0 || i == 3 then token = f.info.revision
        if i == 3 then continue
        let status, now = branch.showing root f.info.file
        assert status == fs.Ok
        shows[i] = now
      }
      if act == Resume || act == Finished then review_restart.good (branch.resume c "weather")
      let open = record.current.waiting || record.joins.len > 0
      if act == Finished && !open || act != Finished && (act != Moved || !review.same shows[0] seen) then break
      assert fs.wait c files[if act == Finished then 3 else 0] token == fs.Ok
    }
    if act == Mark then {
      trim seen
      for b in shows[0] { push seen b }
    }
    if act == Start then review_restart.good (branch.start c "weather" files[0] shows[2])
    let judging = act == Judge || act == Answer
    let last = act == Last
    var set = buffer byte
    if act == Forward || act == On || act == Edit || last then {
      let shown = if act == Edit then record.current.candidate.file else if last then files[0].file else files[1].file
      let status, grant = fs.branch root shown
      assert status == fs.Ok
      var v = try grant
      if act == On || act == Edit then review_restart.save (ref v) "weather.g" (if act == On then review_restart.anna "6" else review_restart.settled ())
      if last then assert review.project.read (ref v) true (ref set) == fs.Ok else {
        let read, now = fs.revision (ref v)
        assert read == fs.Ok
        if act != Edit then assert review_restart.advance c root files[0] now
      }
    }
    if act == Plan then review_restart.good (branch.prepare c root)
    if judging then review_restart.good (branch.look c root)
    var opened = 0
    var all = false
    let rounds = if judging then branch.count () else if act == Plan then 1 else 0
    for round in 0..rounds {
      if judging then review_restart.good (branch.load c root round)
      if judging then set = review.request (source_review.none ()) else set = review.request branch.wanted
      var out = buffer byte
      assert asks g set (ref out) == 0
      review.begin ()
      review.take review.OUT out
      review.compared (sha256 set) 0
      if !judging then continue
      if act == Answer then for item in review.items {
        if review.asks item && !review.settled item then review.decide item (if review.alike item review.TARGET review.CANDIDATE then review.Target else review.Accepted)
      }
      opened = opened + review.open ()
      all = branch.judged ()
    }
    if act == Plan then {
      assert review.outcome == review.Planned
      review_restart.good (branch.settle c root)
    }
    if judging then {
      print "review: " opened " open questions in " rounds " comparisons\n"
      assert opened == step.count && all == (opened == 0)
      review_restart.good (branch.keep c)
    }
    if act == Refused || act == Publish then {
      review_restart.expect (branch.publish c root) (if act == Refused then fs.Conflict else fs.Ok)
      if act == Refused then print "review: Ben was refused, since Main had moved\n"
    }
    if act == Both then {
      let status, both = fs.common c shows[0] shows[2]
      assert status == fs.Ok && review.same both shows[2]
    }
    if last then {
      assert !record.current.waiting && record.joins.len == 0
      var line = buffer byte
      for i in 0..3 {
        if i > 0 then push line 32
        branch.hex (ref line) (if i == 0 then sha256 shows[0] else if i == 1 then sha256 set else sha256 (record.write ()))
      }
      print "review: this disk has " line "\n"
    }
  }
}

-- After its steps a program stays until the host cuts this Garden, so that
-- the link can go on.
fn home boots rchan std.gateway.Boot, who int = {
  let start = review_files.started ()
  let opened = std.gateway.open boots
  var h = try opened
  let tx, rx = channel std.fs.Attach 1
  let ask, asked = channel arr byte 4
  let answer, answered = channel arr byte 4
  let volume = try spawn prog review_volume.main review_volume.Volume { rx, who, start, asked, answer }
  let wire = if let port = h.peer then spawn prog review_wire.main review_wire.Wire { port, ask, answered } else None
  let gateway = h.gateway
  var g = try gateway
  var root = std.fs.Root { tx }
  var c = fs_client.connected (ref root)
  perform (ref g) (ref root) (ref c) (script who start)
  print "review: done\n"
  let end = monotime () + 3600sec
  select { until end => { } }
  drop wire
  drop volume
}
